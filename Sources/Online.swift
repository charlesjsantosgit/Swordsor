import Foundation
import Darwin

/// Internet play with no server of our own.
///
/// 1. One UDP socket asks public STUN servers "what address do you see me as?" (the router's public IP:port).
/// 2. That address (+ my LAN address, for friends behind the same router) is packed into a short code.
/// 3. Players swap codes (iMessage, Discord…). Both sides then fire "punch" packets at each other's
///    address from that same socket; each router sees outgoing traffic first, so it lets the replies in.
/// 4. First packet that arrives carrying the right code locks the peer. Game traffic then flows as usual.
///
/// Works on most home and office routers. Fails only when *both* sides are behind strict ("symmetric") NAT,
/// which `natWarning` detects up front by comparing what two different STUN servers saw.
final class OnlineLink: Link {
    var onMessage: ((Msg) -> Void)?
    var onConnected: ((String) -> Void)?
    var log: ((String) -> Void)?

    static let stunServers: [(String, UInt16)] = [("stun.l.google.com", 19302), ("stun.cloudflare.com", 3478), ("stun1.l.google.com", 19302)]

    private(set) var localPort: UInt16 = 0
    private(set) var publicIP: String?
    private(set) var publicPort: UInt16 = 0
    private(set) var lanIP: String?
    private(set) var myCode: String?
    private(set) var natWarning: String?
    private(set) var via = ""          // "internet" or "same network"
    private(set) var lastHeard: Double = -100
    var sent = 0, received = 0
    var useLANCandidate = true
    private(set) var peerSharesRouter = false

    private var fd: Int32 = -1
    private var mapped: [String: (String, UInt16)] = [:]   // stun server ip -> what it saw
    private var stunTx: [Data: sockaddr_in] = [:]
    private var stunAddrs: [sockaddr_in] = []
    private var peerCode: String?
    private var candidates: [sockaddr_in] = []
    private var peer: sockaddr_in?
    private var heardGameFromPeer = false
    private var punchTimer: Timer?
    private var keepTimer: Timer?
    private var punchStarted: Double = 0
    private var closed = false

    var connected: Bool { peer != nil && now() - lastHeard < 3 }
    var punching: Bool { punchTimer != nil }
    var peerDescription: String { peer.map(Self.describe) ?? "-" }
    private func now() -> Double { CFAbsoluteTimeGetCurrent() }

    // MARK: setup

    /// Opens the socket, asks STUN where we are, and hands back my code (or an error message).
    func start(lanIP: String?, completion: @escaping (Result<String, OnlineError>) -> Void) {
        self.lanIP = lanIP
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { completion(.failure(.socket("socket() failed: \(errno)"))); return }
        var addr = sockaddr_in(); addr.sin_family = sa_family_t(AF_INET); addr.sin_addr.s_addr = INADDR_ANY; addr.sin_port = 0
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        let b = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard b == 0 else { completion(.failure(.socket("bind failed: \(errno)"))); return }
        var got = sockaddr_in(); var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &got) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        localPort = UInt16(bigEndian: got.sin_port)
        log?("online socket on udp/\(localPort)")
        startReceiver()

        DispatchQueue.global().async {
            let addrs = Self.stunServers.compactMap { Self.resolve($0.0, $0.1) }
            DispatchQueue.main.async {
                self.stunAddrs = addrs
                guard !addrs.isEmpty else { completion(.failure(.noInternet)); return }
                var tries = 0
                func ask() {
                    for a in addrs where self.mapped[Self.ipString(a)] == nil { self.sendStun(to: a) }
                    tries += 1
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        if self.mapped.count >= min(2, addrs.count) || (tries >= 7 && !self.mapped.isEmpty) { finish() }
                        else if tries >= 7 { completion(.failure(.noInternet)) }
                        else { ask() }
                    }
                }
                func finish() {
                    let seen = Array(self.mapped.values)
                    let first = seen[0]
                    self.publicIP = first.0; self.publicPort = first.1
                    if Set(seen.map { $0.1 }).count > 1 || Set(seen.map { $0.0 }).count > 1 {
                        self.natWarning = "Your router gives each destination a different port (strict NAT). This works only if your friend's router is relaxed. If it fails, try a phone hotspot."
                    }
                    self.log?("public address \(first.0):\(first.1) (seen by \(seen.count) STUN servers\(self.natWarning == nil ? "" : ", STRICT NAT"))")
                    let code = Self.encode(ip: first.0, port: first.1, lan: self.lanIP)
                    self.myCode = code
                    self.startKeepalive()
                    completion(.success(code))
                }
                ask()
            }
        }
    }

    /// Starts knocking on the friend's router. Keep going for a couple of minutes so they have time to paste mine.
    func connect(code: String) -> OnlineError? {
        guard let info = Self.decode(code) else { return .badCode }
        if Self.normalize(code) == Self.normalize(myCode ?? "") { return .ownCode }
        peerCode = Self.normalize(code)
        peerSharesRouter = info.ip == publicIP
        candidates = []
        if let a = Self.makeAddr(ip: info.ip, port: info.port) { candidates.append(a) }
        // Same public IP = same router: the LAN address is the reliable path (many routers can't "hairpin").
        if useLANCandidate, let lan = info.lan, let a = Self.makeAddr(ip: lan, port: info.port), info.ip == publicIP {
            candidates.append(a)
        }
        log?("punching toward " + candidates.map(Self.describe).joined(separator: ", "))
        punchStarted = now()
        punchTimer?.invalidate()
        punchTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            if self.heardGameFromPeer || self.now() - self.punchStarted > 150 { t.invalidate(); self.punchTimer = nil; return }
            let pkt = Data("SWP".utf8) + Data((self.myCode ?? "").utf8)
            if let p = self.peer { self.sendRaw(pkt, to: p) } else { for c in self.candidates { self.sendRaw(pkt, to: c) } }
        }
        return nil
    }

    var gaveUp: Bool { peer == nil && punchTimer == nil && peerCode != nil }

    func send(_ m: Msg) {
        guard let p = peer, let d = try? JSONEncoder().encode(m) else { return }
        sent += 1
        sendRaw(Data("SWM".utf8) + d, to: p)
    }

    func close() {
        if peer != nil { send(Msg(bye: true)) }
        closed = true
        punchTimer?.invalidate(); keepTimer?.invalidate()
        if fd >= 0 { Darwin.close(fd); fd = -1 }
    }

    // MARK: receive

    private func startReceiver() {
        let sock = fd
        Thread.detachNewThread { [weak self] in
            var buf = [UInt8](repeating: 0, count: 65536)
            while true {
                var from = sockaddr_in(); var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &from) { p in
                    p.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(sock, &buf, buf.count, 0, $0, &len) }
                }
                if n <= 0 { if self == nil || self?.closed == true || errno == EBADF { return }; continue }
                let data = Data(buf[0..<n])
                DispatchQueue.main.async { self?.handle(data, from: from) }
            }
        }
    }

    private func handle(_ d: Data, from: sockaddr_in) {
        if d.count >= 20, d[4] == 0x21, d[5] == 0x12, d[6] == 0xA4, d[7] == 0x42 { handleStun(d, from: from); return }
        guard d.count >= 3 else { return }
        let tag = String(decoding: d.prefix(3), as: UTF8.self)
        let body = d.dropFirst(3)
        switch tag {
        case "SWP":
            guard let pc = peerCode, Self.normalize(String(decoding: body, as: UTF8.self)) == pc else { return }
            lock(from)
            if Self.same(from, peer) { lastHeard = now() }
            // answer straight away so their side locks too, even if their punch timer is between ticks
            sendRaw(Data("SWP".utf8) + Data((myCode ?? "").utf8), to: from)
        case "SWM":
            guard peer != nil ? Self.same(from, peer) : candidates.contains(where: { Self.same($0, from) }) else { return }
            lock(from)
            lastHeard = now(); received += 1
            heardGameFromPeer = true
            if let m = try? JSONDecoder().decode(Msg.self, from: Data(body)) { onMessage?(m) }
        case "SWK":
            if Self.same(from, peer) { lastHeard = now() }
        default: break
        }
    }

    private func lock(_ from: sockaddr_in) {
        guard peer == nil else { return }
        peer = from
        lastHeard = now()
        let lan = candidates.count > 1 && Self.same(from, candidates[1])
        via = lan ? "same network" : "internet"
        log?("online link up via \(Self.describe(from)) (\(via)) after \(String(format: "%.1f", now() - punchStarted))s")
        onConnected?(via)
    }

    // MARK: STUN (RFC 5389 binding request, just the bits we need)

    private func sendStun(to a: sockaddr_in) {
        var tx = Data(count: 12)
        for i in 0..<12 { tx[i] = UInt8.random(in: 0...255) }
        stunTx[tx] = a
        var req = Data([0x00, 0x01, 0x00, 0x00, 0x21, 0x12, 0xA4, 0x42])
        req.append(tx)
        sendRaw(req, to: a)
    }

    private func handleStun(_ d: Data, from: sockaddr_in) {
        let b = [UInt8](d)
        guard b[0] == 0x01, b[1] == 0x01 else { return }
        let tx = Data(b[8..<20])
        guard stunTx.removeValue(forKey: tx) != nil else { return }
        var i = 20
        var found: (String, UInt16)?
        while i + 4 <= b.count {
            let type = Int(b[i]) << 8 | Int(b[i + 1]); let len = Int(b[i + 2]) << 8 | Int(b[i + 3])
            let v = i + 4
            guard v + len <= b.count else { break }
            if (type == 0x0020 || type == 0x0001) && len >= 8 && b[v + 1] == 0x01 {
                var port = UInt16(b[v + 2]) << 8 | UInt16(b[v + 3])
                var ip = [b[v + 4], b[v + 5], b[v + 6], b[v + 7]]
                if type == 0x0020 {
                    port ^= 0x2112
                    ip = [ip[0] ^ 0x21, ip[1] ^ 0x12, ip[2] ^ 0xA4, ip[3] ^ 0x42]
                }
                found = (ip.map(String.init).joined(separator: "."), port)
                if type == 0x0020 { break }
            }
            i = v + ((len + 3) & ~3)
        }
        guard let f = found else { return }
        let key = Self.ipString(from)
        if mapped[key] == nil { mapped[key] = f }
        if publicIP != nil, f.1 != publicPort || f.0 != publicIP {
            log?("router changed our public address to \(f.0):\(f.1)")
        }
    }

    /// Routers forget idle UDP mappings after ~30s. While we wait for the friend's code, keep ours warm.
    private func startKeepalive() {
        keepTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if let p = self.peer { self.sendRaw(Data("SWK".utf8), to: p) }
            else if Int(self.now()) % 12 == 0, let a = self.stunAddrs.first { self.sendStun(to: a) }
        }
    }

    // MARK: sockets

    private func sendRaw(_ d: Data, to a: sockaddr_in) {
        guard fd >= 0 else { return }
        var a = a
        _ = d.withUnsafeBytes { buf in
            withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, buf.baseAddress, d.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            } }
        }
    }

    static func resolve(_ host: String, _ port: UInt16) -> sockaddr_in? {
        var hints = addrinfo(); hints.ai_family = AF_INET; hints.ai_socktype = SOCK_DGRAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let r = res else { return nil }
        defer { freeaddrinfo(res) }
        return r.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
    }

    static func makeAddr(ip: String, port: UInt16) -> sockaddr_in? {
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        guard inet_pton(AF_INET, ip, &a.sin_addr) == 1 else { return nil }
        return a
    }

    static func ipString(_ a: sockaddr_in) -> String {
        var addr = a.sin_addr
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &addr, &buf, socklen_t(buf.count))
        return String(cString: buf)
    }
    static func describe(_ a: sockaddr_in) -> String { "\(ipString(a)):\(UInt16(bigEndian: a.sin_port))" }
    static func same(_ a: sockaddr_in, _ b: sockaddr_in?) -> Bool {
        guard let b else { return false }
        return a.sin_addr.s_addr == b.sin_addr.s_addr && a.sin_port == b.sin_port
    }

    // MARK: codes — 11 bytes (public ip, port, lan ip, check) as 18 Crockford base-32 chars: "4F7K2M-9QXA0D-PZ3H8R"

    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func encode(ip: String, port: UInt16, lan: String?) -> String {
        func quad(_ s: String?) -> [UInt8] {
            let p = (s ?? "0.0.0.0").split(separator: ".").compactMap { UInt8($0) }
            return p.count == 4 ? p : [0, 0, 0, 0]
        }
        var bytes = quad(ip) + [UInt8(port >> 8), UInt8(port & 0xFF)] + quad(lan)
        bytes.append(bytes.reduce(0x5A) { $0 &+ $1 &* 7 })
        var bits = 0, acc = 0, out = ""
        for b in bytes {
            acc = (acc << 8) | Int(b); bits += 8
            while bits >= 5 { bits -= 5; out.append(alphabet[(acc >> bits) & 31]) }
        }
        if bits > 0 { out.append(alphabet[(acc << (5 - bits)) & 31]) }
        let chunks = stride(from: 0, to: out.count, by: 6).map { i -> String in
            let s = out.index(out.startIndex, offsetBy: i); let e = out.index(s, offsetBy: min(6, out.count - i))
            return String(out[s..<e])
        }
        return chunks.joined(separator: "-")
    }

    static func normalize(_ s: String) -> String {
        String(s.uppercased().compactMap { c -> Character? in
            switch c {
            case "O": return "0"
            case "I", "L": return "1"
            case "U": return "V"
            default: return alphabet.contains(c) ? c : nil
            }
        })
    }

    static func decode(_ code: String) -> (ip: String, port: UInt16, lan: String?)? {
        let s = normalize(code)
        guard s.count == 18 else { return nil }
        var bits = 0, acc = 0, bytes: [UInt8] = []
        for c in s {
            guard let v = alphabet.firstIndex(of: c) else { return nil }
            acc = (acc << 5) | v; bits += 5
            if bits >= 8 { bits -= 8; bytes.append(UInt8((acc >> bits) & 0xFF)) }
        }
        guard bytes.count >= 11 else { return nil }
        let check = bytes[0..<10].reduce(UInt8(0x5A)) { $0 &+ $1 &* 7 }
        guard check == bytes[10] else { return nil }
        let ip = bytes[0..<4].map(String.init).joined(separator: ".")
        let port = UInt16(bytes[4]) << 8 | UInt16(bytes[5])
        let lan = bytes[6..<10].map(String.init).joined(separator: ".")
        return (ip, port, lan == "0.0.0.0" ? nil : lan)
    }
}

enum OnlineError: Error, CustomStringConvertible {
    case socket(String), noInternet, badCode, ownCode
    var description: String {
        switch self {
        case .socket(let s): return "Couldn't open a network socket (\(s))."
        case .noInternet: return "Couldn't reach the internet to find your address. Are you online?"
        case .badCode: return "That code doesn't look right. It should be 18 letters/numbers like 4F7K2M-9QXA0D-PZ3H8R. Check for a typo."
        case .ownCode: return "That's YOUR code. Paste your friend's code instead."
        }
    }
}
