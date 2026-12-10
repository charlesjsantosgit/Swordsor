import Foundation
import CryptoKit

/// One-tap join links:  swordsor://join/<host code>/<room>?n=<host name>
///
/// The host's code says where to punch. The *joiner's* code has to get back to the host somehow, and there's
/// no Swordsor server, so it travels through a public ntfy.sh topic that only this link knows about:
///   topic = "swordsor-" + sha256("topic" + room)   (doesn't reveal the key)
///   key   = sha256("key" + room)                   (AES-GCM; ntfy only ever sees ciphertext)
struct JoinLink: Equatable {
    var hostCode: String       // normalized 18-char online code
    var room: String           // 16 random Crockford chars (80 bits)
    var hostName: String

    static func make(hostCode: String, hostName: String) -> JoinLink {
        let room = String((0..<16).map { _ in OnlineLink.alphabet[Int.random(in: 0..<32)] })
        return JoinLink(hostCode: OnlineLink.normalize(hostCode), room: room, hostName: hostName)
    }

    var url: String {
        var c = URLComponents()
        c.scheme = "swordsor"; c.host = "join"; c.path = "/\(hostCode)/\(room)"
        c.queryItems = [URLQueryItem(name: "n", value: hostName)]
        return c.string ?? "swordsor://join/\(hostCode)/\(room)"
    }

    static func parse(_ s: String) -> JoinLink? {
        guard let c = URLComponents(string: s.trimmingCharacters(in: .whitespacesAndNewlines)),
              c.scheme?.lowercased() == "swordsor", c.host?.lowercased() == "join" else { return nil }
        let parts = c.path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        let code = OnlineLink.normalize(parts[0]), room = OnlineLink.normalize(parts[1])
        guard OnlineLink.decode(code) != nil, room.count == 16 else { return nil }
        let name = c.queryItems?.first(where: { $0.name == "n" })?.value ?? "your friend"
        return JoinLink(hostCode: code, room: room, hostName: String(name.prefix(40)))
    }

    var topic: String { "swordsor-" + SHA256.hash(data: Data(("topic" + room).utf8)).map { String(format: "%02x", $0) }.joined().prefix(28) }
    var key: SymmetricKey { SymmetricKey(data: SHA256.hash(data: Data(("key" + room).utf8))) }

    struct Answer: Codable { var code: String; var name: String; var app: String }

    func seal(_ a: Answer) -> String? {
        guard let json = try? JSONEncoder().encode(a), let box = try? AES.GCM.seal(json, using: key), let d = box.combined else { return nil }
        return d.base64EncodedString()
    }
    func open(_ s: String) -> Answer? {
        guard let d = Data(base64Encoded: s.trimmingCharacters(in: .whitespacesAndNewlines)),
              let box = try? AES.GCM.SealedBox(combined: d), let json = try? AES.GCM.open(box, using: key) else { return nil }
        return try? JSONDecoder().decode(Answer.self, from: json)
    }

    /// What gets pasted into iMessage.
    /// What gets pasted into a chat. Covers both a Mac friend and a Windows friend.
    func message(includeInstall: Bool) -> String {
        var t = "⚔️ \(hostName) challenges you to a cursor sword fight. Tap to join:\n\(url)"
        if includeInstall {
            t += "\n\nNo Swordsor yet? Install it first, then tap the link.\nMac (Terminal):\n\(Updater.installLine)\nWindows (PowerShell):\n\(Updater.windowsInstallLine)"
        }
        return t
    }
}

/// Tiny ntfy.sh client: publish one message, or stream a topic.
final class Relay: NSObject, URLSessionDataDelegate {
    static var base = URL(string: "https://ntfy.sh")!
    var log: (String) -> Void = { _ in }
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var buffer = Data()
    private var onMessage: ((String) -> Void)?
    private var topic = ""
    private var lastId: String?
    private var stopped = false

    static func publish(topic: String, _ text: String, attempt: Int = 0, done: @escaping (Bool) -> Void) {
        var r = URLRequest(url: base.appendingPathComponent(topic))
        r.httpMethod = "POST"; r.httpBody = Data(text.utf8); r.timeoutInterval = 10
        r.setValue("1h", forHTTPHeaderField: "Cache")          // ntfy keeps it briefly in case the host is reconnecting
        URLSession.shared.dataTask(with: r) { _, resp, err in
            let ok = err == nil && ((resp as? HTTPURLResponse)?.statusCode ?? 0) == 200
            if !ok && attempt < 3 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { publish(topic: topic, text, attempt: attempt + 1, done: done) }
            } else { DispatchQueue.main.async { done(ok) } }
        }.resume()
    }

    /// Streams the topic (`/json`), reconnecting with `since=` so nothing is missed between connections.
    func subscribe(topic: String, onMessage: @escaping (String) -> Void) {
        self.topic = topic; self.onMessage = onMessage; stopped = false
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 90; cfg.timeoutIntervalForResource = 7 * 24 * 3600
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
        connect()
    }

    func stop() { stopped = true; task?.cancel(); session?.invalidateAndCancel(); session = nil }

    private func connect() {
        guard !stopped, let session else { return }
        var c = URLComponents(url: Self.base.appendingPathComponent(topic).appendingPathComponent("json"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "since", value: lastId ?? "10m")]
        buffer = Data()
        task = session.dataTask(with: c.url!)
        task?.resume()
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            if let id = obj["id"] as? String, (obj["event"] as? String) == "message" {
                lastId = id
                if let m = obj["message"] as? String { onMessage?(m) }
            }
        }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !stopped else { return }
        log("relay stream ended (\(error?.localizedDescription ?? "closed")); reconnecting")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.connect() }
    }
}

/// Host side: STUN, mint a link, wait on the relay for a joiner, then punch toward them.
/// Joiner side: STUN, post my code to the relay, punch toward the host.
final class LinkSession {
    let online = OnlineLink()
    let relay = Relay()
    private(set) var link: JoinLink?
    private(set) var isHost = false
    var log: (String) -> Void = { _ in } { didSet { online.log = log; relay.log = log } }
    var onJoinerArrived: ((String) -> Void)?    // joiner's name

    func host(name: String, lanIP: String?, ready: @escaping (Result<JoinLink, OnlineError>) -> Void) {
        isHost = true
        online.start(lanIP: lanIP) { [weak self] r in
            guard let self else { return }
            switch r {
            case .failure(let e): ready(.failure(e))
            case .success(let code):
                let l = JoinLink.make(hostCode: code, hostName: name)
                self.link = l
                self.relay.subscribe(topic: l.topic) { [weak self] text in
                    guard let self, let a = l.open(text) else { return }
                    if self.online.punching || self.online.connected { return }
                    self.log("joiner \(a.name) (Swordsor \(a.app)) answered the link")
                    if let e = self.online.connect(code: a.code) { self.log("bad joiner code: \(e)"); return }
                    self.onJoinerArrived?(a.name)
                }
                ready(.success(l))
            }
        }
    }

    func join(_ l: JoinLink, myName: String, lanIP: String?, done: @escaping (OnlineError?) -> Void) {
        link = l
        online.start(lanIP: lanIP) { [weak self] r in
            guard let self else { return }
            switch r {
            case .failure(let e): done(e)
            case .success(let code):
                if let e = self.online.connect(code: l.hostCode) { done(e); return }
                guard let sealed = l.seal(.init(code: code, name: myName, app: Game.appVersion)) else { done(.badCode); return }
                Relay.publish(topic: l.topic, sealed) { ok in
                    self.log(ok ? "answered \(l.hostName)'s link via relay" : "relay publish failed")
                    done(ok ? nil : .noInternet)
                }
            }
        }
    }

    func close() { relay.stop(); online.close() }
}
