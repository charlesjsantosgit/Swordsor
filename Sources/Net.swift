import Foundation
import Network

/// UDP peer link with Bonjour discovery. Both Macs advertise `_swordsor._udp`;
/// the one with the smaller id dials, the other answers on whatever connection
/// says hello first. Manual "connect to IP" also works when mDNS is blocked.
final class NetLink: Link {
    static let serviceType = "_swordsor._udp"
    static let defaultPort: UInt16 = 47474

    var onMessage: ((Msg) -> Void)?
    var onStatus: ((String) -> Void)?
    var log: ((String) -> Void)?

    let myId: String
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var active: NWConnection?
    private var pending: [NWConnection] = []
    private(set) var lastHeard: Double = -100
    private(set) var listenPort: UInt16 = 0
    private var seenPeers: [String: (NWEndpoint, Date)] = [:]
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let queue = DispatchQueue.main
    var sent = 0, received = 0

    var connected: Bool { active != nil && CFAbsoluteTimeGetCurrent() - lastHeard < 3 }
    var peerEndpoint: String { active.map { "\($0.endpoint)" } ?? "-" }

    init(id: String, port: UInt16 = NetLink.defaultPort, bonjour: Bool = true) {
        myId = id
        startListener(port: port, bonjour: bonjour)
        if bonjour { startBrowser() }
    }

    private func startListener(port: UInt16, bonjour: Bool) {
        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true
        var l: NWListener?
        if let p = NWEndpoint.Port(rawValue: port), let made = try? NWListener(using: params, on: p) {
            l = made
        } else {
            l = try? NWListener(using: params)
        }
        guard let listener = l else { log?("listener failed"); return }
        if bonjour {
            listener.service = NWListener.Service(name: "Swordsor-\(myId)", type: NetLink.serviceType)
        }
        listener.stateUpdateHandler = { [weak self, weak listener] st in
            guard let self else { return }
            switch st {
            case .ready:
                self.listenPort = listener?.port?.rawValue ?? 0
                self.log?("listening on udp/\(self.listenPort)")
            case .failed(let e):
                self.log?("listener failed: \(e)")
                if port != 0 { // port busy: fall back to an ephemeral one
                    listener?.cancel()
                    self.startListener(port: 0, bonjour: bonjour)
                }
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] c in self?.adopt(c, outgoing: false) }
        listener.start(queue: queue)
        self.listener = listener
    }

    private func startBrowser() {
        let b = NWBrowser(for: .bonjour(type: NetLink.serviceType, domain: nil), using: .udp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            for r in results {
                if case let .service(name, _, _, _) = r.endpoint, name.hasPrefix("Swordsor-") {
                    let pid = String(name.dropFirst("Swordsor-".count))
                    if pid == self.myId { continue }
                    if self.seenPeers[pid] == nil { self.log?("found peer \(pid) via Bonjour") }
                    self.seenPeers[pid] = (r.endpoint, self.seenPeers[pid]?.1 ?? Date())
                }
            }
            self.maybeDial()
        }
        b.stateUpdateHandler = { [weak self] st in
            if case .failed(let e) = st { self?.log?("browser failed: \(e)") }
            if case .waiting(let e) = st { self?.log?("browser waiting: \(e)") }
        }
        b.start(queue: queue)
        browser = b
        // re-evaluate periodically so the bigger id eventually dials too
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.maybeDial() }
    }

    private func maybeDial() {
        guard !connected else { return }
        for (pid, (ep, firstSeen)) in seenPeers {
            let iShouldDial = myId < pid || Date().timeIntervalSince(firstSeen) > 4
            if iShouldDial && !pending.contains(where: { $0.endpoint == ep }) {
                log?("dialing \(pid)")
                let c = NWConnection(to: ep, using: .udp)
                adopt(c, outgoing: true)
            }
        }
    }

    func connect(host: String, port: UInt16 = NetLink.defaultPort) {
        guard let p = NWEndpoint.Port(rawValue: port) else { return }
        log?("manual connect to \(host):\(port)")
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .udp)
        adopt(c, outgoing: true)
    }

    private func adopt(_ c: NWConnection, outgoing: Bool) {
        pending.append(c)
        if pending.count > 8 { pending.removeFirst().cancel() }
        c.stateUpdateHandler = { [weak self, weak c] st in
            guard let self, let c else { return }
            switch st {
            case .ready:
                if outgoing {
                    // knock so the other side learns about us
                    self.raw(c, Msg(fx: FxEvent(kind: .hello, owner: self.myId, text: "knock")))
                }
            case .failed, .cancelled:
                self.pending.removeAll { $0 === c }
                if self.active === c { self.active = nil }
            default: break
            }
        }
        c.start(queue: queue)
        receiveLoop(c)
    }

    private func receiveLoop(_ c: NWConnection) {
        c.receiveMessage { [weak self, weak c] data, _, _, err in
            guard let self, let c else { return }
            if let data, !data.isEmpty, let m = try? self.decoder.decode(Msg.self, from: data) {
                self.received += 1
                self.lastHeard = CFAbsoluteTimeGetCurrent()
                if self.active !== c {
                    if self.active == nil || !self.connectedRecently(excluding: c) {
                        self.active = c
                        self.log?("peer link up via \(c.endpoint)")
                        self.onStatus?("connected")
                    }
                }
                if self.active === c {
                    if !(m.fx?.kind == .hello && m.fx?.text == "knock") { self.onMessage?(m) }
                }
            }
            if err == nil { self.receiveLoop(c) }
        }
    }

    private func connectedRecently(excluding c: NWConnection) -> Bool {
        active != nil && active !== c && CFAbsoluteTimeGetCurrent() - lastHeard < 0.5
    }

    func send(_ m: Msg) {
        guard let c = active else {
            // before the link is chosen, broadcast hellos on every candidate
            if m.hello != nil { for c in pending { raw(c, m) } }
            return
        }
        raw(c, m)
    }

    private func raw(_ c: NWConnection, _ m: Msg) {
        guard let d = try? encoder.encode(m) else { return }
        sent += 1
        c.send(content: d, completion: .idempotent)
    }

    func close() {
        if let c = active { raw(c, Msg(bye: true)) }
        browser?.cancel()
        listener?.cancel()
        for c in pending { c.cancel() }
    }
}
