import Foundation
import Network
import SystemConfiguration

/// "Invite a Friend": Swordsor serves *itself* over the local network.
/// The friend pastes one line into Terminal:   curl -s 192.168.1.20:47475|sh
/// curl downloads never get the quarantine flag, so Gatekeeper never blocks the
/// un-notarized app — no "unidentified developer" dance, no System Settings trip.
final class InviteServer {
    static let port: UInt16 = 47475

    let bundlePath: String
    let hostName: String          // who's inviting, shown in the script/page
    var friendOnMyRight: () -> Bool = { true }
    var log: (String) -> Void = { _ in }
    var onInstallStarted: (String) -> Void = { _ in }   // called with the friend's address
    var onListening: () -> Void = {}

    private var listener: NWListener?
    private var zip: Data?
    private let q = DispatchQueue(label: "swordsor.invite")
    private(set) var running = false

    init(bundlePath: String, hostName: String) {
        self.bundlePath = bundlePath
        self.hostName = hostName
    }

    func start() {
        guard listener == nil else { return }
        do {
            let p = NWParameters.tcp
            p.allowLocalEndpointReuse = true
            let l = try NWListener(using: p, on: NWEndpoint.Port(rawValue: Self.port)!)
            l.newConnectionHandler = { [weak self] c in self?.handle(c) }
            l.stateUpdateHandler = { [weak self] st in
                guard let self else { return }
                switch st {
                case .ready: self.running = true; self.log("invite server on :\(Self.port)"); DispatchQueue.main.async { self.onListening() }
                case .failed(let e): self.running = false; self.log("invite server failed: \(e)"); self.listener?.cancel(); self.listener = nil
                default: break
                }
            }
            l.start(queue: q)
            listener = l
            q.async { _ = self.zipData() }   // build the zip now so the first download is instant
        } catch { log("invite server error: \(error)") }
    }

    func stop() { listener?.cancel(); listener = nil; running = false }

    // MARK: what the friend types

    /// Short commands, easiest-to-type first.
    static func commands(ips: [String]) -> [String] {
        var out = ips.map { "curl -s \($0):\(port)|sh" }
        if let h = localHostName() { out.append("curl -s \(h).local:\(port)|sh") }
        return out
    }

    static func localHostName() -> String? {
        SCDynamicStoreCopyLocalHostName(nil) as String?
    }

    // MARK: HTTP (just enough of it)

    private func handle(_ c: NWConnection) {
        c.start(queue: q)
        var buf = Data()
        func read() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, err in
                guard let self else { c.cancel(); return }
                if let data { buf.append(data) }
                if let end = buf.range(of: Data("\r\n\r\n".utf8)) {
                    let head = String(decoding: buf[..<end.lowerBound], as: UTF8.self)
                    self.respond(c, head: head)
                } else if done || err != nil || buf.count > 65536 {
                    c.cancel()
                } else { read() }
            }
        }
        read()
    }

    private func respond(_ c: NWConnection, head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        let method = parts.count > 0 ? String(parts[0]) : "GET"
        var path = parts.count > 1 ? String(parts[1]) : "/"
        if let qm = path.firstIndex(of: "?") { path = String(path[..<qm]) }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            if let i = l.firstIndex(of: ":") {
                headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let host = headers["host"] ?? "\(Self.localHostName() ?? "localhost").local:\(Self.port)"
        let ua = (headers["user-agent"] ?? "").lowercased()
        let peer: String = {
            if case .hostPort(let h, _) = c.endpoint { return "\(h)" }
            return "?"
        }()

        var status = "200 OK", type = "text/plain; charset=utf-8", body = Data()
        switch path {
        case "/", "/install", "/install.sh":
            if path == "/" && !(ua.contains("curl") || ua.contains("wget")) {
                type = "text/html; charset=utf-8"; body = Data(page(host: host).utf8)
            } else {
                body = Data(script(host: host).utf8)
                log("invite: install script -> \(peer)")
                DispatchQueue.main.async { self.onInstallStarted(peer) }
            }
        case "/Swordsor.zip":
            if let z = zipData() { type = "application/zip"; body = z; log("invite: zip (\(z.count / 1024) KB) -> \(peer)") }
            else { status = "500 Internal Server Error"; body = Data("could not package Swordsor\n".utf8) }
        case "/ping":
            body = Data("swordsor\n".utf8)
        default:
            status = "404 Not Found"; body = Data("Nothing here but swords.\n".utf8)
        }
        var resp = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        if method == "HEAD" { body = Data() }
        var out = Data(resp.utf8); out.append(body)
        resp = ""
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }

    /// Zips this very app bundle (once) so the friend gets exactly what I'm running.
    func zipData() -> Data? {
        if let zip { return zip }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swordsor-invite-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent("Swordsor.zip")
        try? FileManager.default.removeItem(at: out)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--noacl", "--keepParent", bundlePath, out.path]
        do { try p.run(); p.waitUntilExit() } catch { log("ditto failed: \(error)"); return nil }
        guard p.terminationStatus == 0, let d = try? Data(contentsOf: out) else { return nil }
        zip = d
        return d
    }

    // MARK: payloads

    func script(host: String) -> String {
        let bare = host.split(separator: ":").first.map(String.init) ?? host
        // The friend sits on the other side: if they're on my RIGHT, I'm on their LEFT.
        let theirFriendOnRight = friendOnMyRight() ? "false" : "true"
        let who = hostName.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "$", with: "").replacingOccurrences(of: "`", with: "")
        return """
        #!/bin/sh
        # Swordsor installer, served by \(who)'s Mac. Installs Swordsor.app and opens it.
        set -e
        say_() { printf '%s\\n' "$1"; }
        [ "$(uname)" = Darwin ] || { say_ "Swordsor is Mac-only. Sorry, brave warrior."; exit 1; }
        OSV=$(sw_vers -productVersion | cut -d. -f1)
        if [ "$(uname -m)" = x86_64 ] && [ "$OSV" -lt 13 ] && ! sysctl -n sysctl.proc_translated >/dev/null 2>&1; then
          say_ "Swordsor needs macOS 13 (Ventura) or newer on Intel Macs. This one runs macOS $(sw_vers -productVersion)."; exit 1; fi
        if [ "$OSV" -lt 11 ]; then say_ "Swordsor needs macOS 11 or newer."; exit 1; fi
        say_ ""
        say_ "  ⚔️  Installing Swordsor (invited by \(who))"
        say_ ""
        DEST="${SWORDSOR_DEST:-/Applications}"
        if [ ! -w "$DEST" ]; then DEST="$HOME/Applications"; mkdir -p "$DEST"; fi
        TMP=$(mktemp -d "${TMPDIR:-/tmp}/swordsor.XXXXXX")
        trap 'rm -rf "$TMP"' EXIT
        say_ "  • Downloading from \(who)'s Mac…"
        curl -fsS "http://\(host)/Swordsor.zip" -o "$TMP/Swordsor.zip" || { say_ "  ✗ Couldn't download. Is Swordsor still running on \(who)'s Mac?"; exit 1; }
        [ -n "$SWORDSOR_TEST" ] || { pkill -x Swordsor 2>/dev/null && sleep 1 || true; }
        rm -rf "$DEST/Swordsor.app"
        ditto -x -k "$TMP/Swordsor.zip" "$DEST"
        xattr -dr com.apple.quarantine "$DEST/Swordsor.app" 2>/dev/null || true
        say_ "  • Installed to $DEST/Swordsor.app"
        # Pre-aim it: you sit on \(who)'s \(friendOnMyRight() ? "right" : "left"), so \(who) is on your \(friendOnMyRight() ? "left" : "right").
        if [ -z "$SWORDSOR_TEST" ]; then
          defaults read dev.charles.swordsor friendOnRight >/dev/null 2>&1 || defaults write dev.charles.swordsor friendOnRight -bool \(theirFriendOnRight)
          defaults write dev.charles.swordsor inviteHost "\(bare)"
          open "$DEST/Swordsor.app"
        fi
        say_ ""
        say_ "  ✅ Done! Look for ⚔️ in your menu bar."
        say_ "     When macOS asks about your local network or incoming connections, click Allow."
        say_ "     Then shove your cursor off the \(friendOnMyRight() ? "LEFT" : "RIGHT") edge of your screen. En garde."
        say_ ""

        """
    }

    func page(host: String) -> String {
        let cmd = "curl -s \(host)|sh"
        return """
        <!doctype html><html><head><meta charset="utf-8"><title>Swordsor invite</title>
        <style>body{font:17px -apple-system,sans-serif;max-width:620px;margin:60px auto;padding:0 20px;color:#222}
        h1{font-size:44px;margin:0}code{display:block;background:#111;color:#7CFC00;padding:18px;border-radius:10px;font-size:20px;margin:16px 0;user-select:all}
        small{color:#777}</style></head><body>
        <h1>⚔️ Swordsor</h1>
        <p><b>\(hostName)</b> has challenged you to a cursor sword fight.</p>
        <p>Open <b>Terminal</b> (⌘-Space, type “Terminal”, Return), paste this, press Return:</p>
        <code>\(cmd)</code>
        <p>It installs Swordsor into Applications and opens it. Look for ⚔️ in your menu bar.</p>
        <p><small>Why Terminal? Swordsor isn't from the App Store, so a browser download gets blocked by macOS. Installing over the local network with curl doesn't.</small></p>
        </body></html>
        """
    }
}
