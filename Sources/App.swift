import AppKit
import QuartzCore

// MARK: - Real platform: overlay windows + mouse capture

final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class OverlayView: NSView {
    weak var game: Game?
    var renderer = Renderer()
    var screenFrame: CGRect = .zero
    var wasActive = false
    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard let g = game, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(dirtyRect)
        ctx.clip(to: dirtyRect)
        renderer.draw(ctx, screen: screenFrame, game: g)
    }
    // Swallow everything: clicks on the overlay never reach apps underneath.
    // Clicks land here even if macOS refused to activate us (first-mouse), so attacks always work.
    override func mouseDown(with e: NSEvent) { game?.leftDown() }
    override func rightMouseDown(with e: NSEvent) { game?.rightDown() }
    override func rightMouseUp(with e: NSEvent) { game?.rightUp() }
    override func otherMouseDown(with e: NSEvent) {}
    override func scrollWheel(with e: NSEvent) {}
    override func keyDown(with e: NSEvent) {}
}

typealias CGSConnectionID = UInt32
final class RealPlatform: Platform {
    var windows: [OverlayWindow] = []
    var views: [OverlayView] = []
    private(set) var captured = false
    private var prevApp: NSRunningApplication?
    private var edgePush: CGFloat = 0
    private var lastPushAt: Double = 0
    var screens: [CGRect] { NSScreen.screens.map { $0.frame } }
    var now: Double { CACurrentMediaTime() }

    init() {
        // Lets an accessory app hide the cursor reliably (same trick games use).
        typealias DefConn = @convention(c) () -> CGSConnectionID
        typealias SetProp = @convention(c) (CGSConnectionID, CGSConnectionID, CFString, CFTypeRef) -> Int32
        if let h = dlopen(nil, RTLD_NOW), let d = dlsym(h, "_CGSDefaultConnection"), let s = dlsym(h, "CGSSetConnectionProperty") {
            let def = unsafeBitCast(d, to: DefConn.self), set = unsafeBitCast(s, to: SetProp.self)
            let cid = def()
            _ = set(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        }
    }

    func mouseLocation() -> CGPoint { NSEvent.mouseLocation }

    func noteMouseMove(dx: CGFloat, facingRight: Bool) {
        guard !captured, NSEvent.pressedMouseButtons == 0 else { edgePush = 0; return }
        let p = NSEvent.mouseLocation
        let u = Game.union(screens)
        let atEdge = facingRight ? p.x >= u.maxX - 1.5 : p.x <= u.minX + 0.5
        if atEdge && (facingRight ? dx > 0 : dx < 0) {
            edgePush += abs(dx)
            lastPushAt = now
        } else if !atEdge {
            edgePush = 0
        }
    }

    func takeEdgePush(facingRight: Bool) -> CGFloat {
        if now - lastPushAt > 0.4 { edgePush = 0 }
        let v = edgePush
        if v > 28 { edgePush = 0 }
        return v
    }

    func capture() {
        guard !captured else { return }
        captured = true
        if let front = NSWorkspace.shared.frontmostApplication, front != NSRunningApplication.current { prevApp = front }
        NSApp.activate(ignoringOtherApps: true)
        for w in windows { w.ignoresMouseEvents = false }
        let m = NSEvent.mouseLocation
        (windows.first { $0.frame.contains(m) } ?? windows.first)?.makeKeyAndOrderFront(nil)
        CGAssociateMouseAndMouseCursorPosition(0)
        NSCursor.hide()
    }

    func release(warpTo p: CGPoint) {
        guard captured else { return }
        captured = false
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        if let src = CGEventSource(stateID: .combinedSessionState) { src.localEventsSuppressionInterval = 0 }
        CGWarpMouseCursorPosition(CGPoint(x: p.x, y: primaryH - p.y))
        CGAssociateMouseAndMouseCursorPosition(1)
        NSCursor.unhide()
        for w in windows { w.ignoresMouseEvents = true }
        if let a = prevApp { a.activate() }
        prevApp = nil
    }

    func emergencyRelease() {
        CGAssociateMouseAndMouseCursorPosition(1)
        if captured { NSCursor.unhide(); captured = false }
    }
}

// MARK: - App delegate

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var platform: RealPlatform!
    var game: Game!
    var net: NetLink?
    var combo: ComboLink?
    var online: OnlineLink?
    var linkSession: LinkSession?
    var pendingLink: JoinLink?
    var peerUpdateChecked: Set<String> = []
    var onlineWatch: Timer?
    var audio: Audio?
    var statusItem: NSStatusItem!
    var displayLink: AnyObject?   // CADisplayLink on macOS 14+, nil (timer) on older systems
    var fallbackTimer: Timer?
    var invite: InviteServer?
    var monitors: [Any] = []
    var lastDirty: [Int: Bool] = [:]
    var lastRects: [Int: CGRect?] = [:]
    let defaults = UserDefaults.standard
    var smoke = false
    var smokeFrames = 0
    var logLines: [String] = []

    func applicationWillFinishLaunching(_ n: Notification) {
        // swordsor://join/… links (must be registered before launch finishes to catch the URL that launched us)
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        smoke = CommandLine.arguments.contains("--smoke")
        platform = RealPlatform()
        let id = String(format: "%08x", UInt32.random(in: 0...UInt32.max))
        let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? "Player"
        let name = defaults.string(forKey: "name") ?? first
        var color = defaults.object(forKey: "color") as? Int ?? -1
        if color < 0 { color = Int.random(in: 0..<Palette.colors.count); defaults.set(color, forKey: "color") }
        let right = defaults.object(forKey: "friendOnRight") as? Bool ?? true
        game = Game(platform: platform, id: id, name: name, color: color, friendOnMyRight: right)
        game.showIdleSword = defaults.object(forKey: "idleSword") as? Bool ?? true
        game.announcer = defaults.object(forKey: "announcer") as? Bool ?? true
        game.log = { [weak self] s in self?.log(s) }
        if smoke && !CommandLine.arguments.contains("--smoke-sword") { game.showIdleSword = false }

        if !smoke || CommandLine.arguments.contains("--smoke-audio") {
            audio = Audio()
            audio?.enabled = defaults.object(forKey: "sound") as? Bool ?? true
            game.sound = audio
        }
        if !smoke && !CommandLine.arguments.contains("--livetest") {
            let n = NetLink(id: id)
            n.log = { [weak self] s in self?.log("net: " + s) }
            net = n
            let c = ComboLink(lan: n)
            c.log = { [weak self] m in self?.log(m) }
            c.onMessage = { [weak self] m in self?.game.receive(m) }
            combo = c
            game.net = c
        }

        // Installed through someone's invite? Dial them directly in case Bonjour is shy.
        if let n = net, let h = defaults.string(forKey: "inviteHost"), !h.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                if self?.net?.connected != true { self?.log("dialing inviter \(h)"); n.connect(host: h) }
            }
        }

        log("Swordsor \(Updater.currentVersion) started as \(name) on \(localIPs().joined(separator: ", "))")
        buildWindows()
        setupStatusItem()
        setupMonitors()
        startLoop()
        setupUpdater()
        if let l = pendingLink { pendingLink = nil; DispatchQueue.main.async { self.joinFromLink(l) } }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.buildWindows()
            self?.game.sendHello()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.platform.captured else { return }
            self.game.flee()
        }
        signal(SIGTERM) { _ in CGAssociateMouseAndMouseCursorPosition(1); exit(0) }
        signal(SIGINT) { _ in CGAssociateMouseAndMouseCursorPosition(1); exit(0) }

        if CommandLine.arguments.contains("--livetest") {
            runLiveTest()
        } else if smoke {
            DispatchQueue.main.asyncAfter(deadline: .now() + (CommandLine.arguments.contains("--smoke-long") ? 8 : 3)) { [weak self] in self?.finishSmoke() }
        } else if !defaults.bool(forKey: "seenIntro") {
            defaults.set(true, forKey: "seenIntro")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.showHelp() }
        }
    }

    func applicationWillTerminate(_ n: Notification) {
        net?.close(); online?.close()
        platform.emergencyRelease()
    }

    static let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Swordsor/Swordsor.log")
    private var logFile: FileHandle?

    func log(_ s: String) {
        let line = String(format: "[%.2f] ", CACurrentMediaTime()) + s
        logLines.append(line)
        if logLines.count > 300 { logLines.removeFirst() }
        if CommandLine.arguments.contains("--verbose") { print(line); fflush(stdout) }
        guard !smoke else { return }
        if logFile == nil {
            let u = Self.logURL
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let size = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int, size > 2_000_000 {
                let old = u.deletingPathExtension().appendingPathExtension("old.log")
                try? FileManager.default.removeItem(at: old); try? FileManager.default.moveItem(at: u, to: old)
            }
            if !FileManager.default.fileExists(atPath: u.path) { FileManager.default.createFile(atPath: u.path, contents: nil) }
            logFile = try? FileHandle(forWritingTo: u)
            logFile?.seekToEndOfFile()
        }
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withInternetDateTime])
        logFile?.write(Data("\(stamp) \(s)\n".utf8))
    }

    func diagnostics() -> String {
        var r = ["Swordsor \(Updater.currentVersion) on macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(game.name)"]
        r.append("IPs: \(localIPs().joined(separator: ", "))")
        r.append("nearby link: connected=\(net?.connected ?? false) path=\(net?.pathDescription ?? "-") sent=\(net?.sent ?? 0) recv=\(net?.received ?? 0)")
        if let o = online {
            r.append("internet link: public=\(o.publicIP ?? "?"):\(o.publicPort) connected=\(o.connected) punching=\(o.punching) via=\(o.via) peer=\(o.peerDescription) sharesRouter=\(o.peerSharesRouter) sent=\(o.sent) recv=\(o.received) \(o.natWarning ?? "")")
        } else { r.append("internet link: off") }
        r.append("game: mode=\(game.mode.rawValue) peer=\(game.peer?.name ?? "-") using=\(combo?.active?.rawValue ?? "none") score=\(game.myKills)-\(game.enemyKills)")
        r.append("--- last log lines")
        r.append(contentsOf: logLines.suffix(120))
        return r.joined(separator: "\n")
    }

    @objc func copyDiagnostics() {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(diagnostics(), forType: .string)
        screenBanner("DIAGNOSTICS COPIED", "Paste them to whoever is fixing this")
    }

    // MARK: windows

    func buildWindows() {
        for w in platform.windows { w.orderOut(nil) }
        platform.windows.removeAll(); platform.views.removeAll()
        for scr in NSScreen.screens {
            let w = OverlayWindow(contentRect: scr.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.setFrame(scr.frame, display: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            w.ignoresMouseEvents = !platform.captured
            w.acceptsMouseMovedEvents = true
            w.isReleasedWhenClosed = false
            let v = OverlayView(frame: CGRect(origin: .zero, size: scr.frame.size))
            v.wantsLayer = true
            v.layer?.isOpaque = false
            v.game = game
            v.screenFrame = scr.frame
            w.contentView = v
            w.orderFrontRegardless()
            platform.windows.append(w)
            platform.views.append(v)
        }
    }

    // MARK: input

    func setupMonitors() {
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        // Global monitor: sees moves while another app is frontmost. That covers edge-pushing in free mode
        // AND keeps the duel playable if macOS declines to activate us when we capture the mouse.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] e in
            guard let self else { return }
            if self.platform.captured { self.game.mouseDelta(dx: e.deltaX, dy: e.deltaY) }
            else { self.platform.noteMouseMove(dx: e.deltaX, facingRight: self.game.friendOnMyRight) }
        }) { monitors.append(m) }
        let local: NSEvent.EventTypeMask = moves.union([.keyDown])
        if let m = NSEvent.addLocalMonitorForEvents(matching: local, handler: { [weak self] e in
            guard let self else { return e }
            let g = self.game!
            if !self.platform.captured {
                if moves.contains(NSEvent.EventTypeMask(rawValue: 1 << e.type.rawValue)) {
                    self.platform.noteMouseMove(dx: e.deltaX, facingRight: g.friendOnMyRight)
                }
                return e
            }
            switch e.type {
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
                g.mouseDelta(dx: e.deltaX, dy: e.deltaY)
                return nil
            case .keyDown:
                if e.keyCode == 53 {                                                 // Esc
                    if g.bot != nil { self.togglePractice() } else { g.flee() }      // in practice: leave practice
                    return nil
                }
                if e.charactersIgnoringModifiers?.lowercased() == "t" || e.keyCode == 49 { g.taunt(); return nil }
                if e.modifierFlags.contains(.command) && e.charactersIgnoringModifiers == "q" { NSApp.terminate(nil) }
                return nil
            default: return e
            }
        }) { monitors.append(m) }
    }

    // MARK: loop

    func startLoop() {
        if #available(macOS 14.0, *), let scr = NSScreen.main ?? NSScreen.screens.first {
            let link = scr.displayLink(target: self, selector: #selector(frame(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        // Watchdog: if the display link never ticks (it can stall for overlay-only apps), drive frames with a timer.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.smokeFrames < 5, self.fallbackTimer == nil else { return }
            self.log("display link idle; using 120 Hz timer")
            if #available(macOS 14.0, *) { (self.displayLink as? CADisplayLink)?.invalidate() }; self.displayLink = nil
            let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.frame(nil) }
            RunLoop.main.add(t, forMode: .common)
            self.fallbackTimer = t
        }
    }

    @objc func frame(_ link: AnyObject?) {
        game.tick()
        smokeFrames += 1
        for (i, v) in platform.views.enumerated() {
            let full = game.needsFullRedraw(on: v.screenFrame)
            if full {
                v.needsDisplay = true
                lastDirty[i] = true
                lastRects[i] = nil
                continue
            }
            if lastDirty[i] == true { v.needsDisplay = true; lastDirty[i] = false }   // wipe leftovers once
            // Idle: repaint only the little box around my cursor + weapon, and only when it moved.
            let r = game.fighterBounds(on: v.screenFrame)
            let prev = lastRects[i] ?? nil
            if r != prev {
                for box in [r, prev].compactMap({ $0 }) {
                    v.setNeedsDisplay(box.offsetBy(dx: -v.screenFrame.minX, dy: -v.screenFrame.minY).integral)
                }
            }
            lastRects[i] = r
        }
    }

    // MARK: menu bar

    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "⚔️"
        statusItem.button?.toolTip = "Swordsor"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let g = game!
        let status: String
        if g.bot != nil { status = "🤺 Practicing vs Sir Pointsalot" }
        else if combo?.active == .lan, let p = g.peer { status = "🟢 Connected: \(p.name) over \(net?.pathDescription ?? "Wi-Fi") (on your \(g.friendOnMyRight ? "RIGHT" : "LEFT"))" }
        else if let o = online, linkSession?.isHost == true, !o.connected, !o.punching { status = "🔗 Waiting for your friend to tap your link…" }
        else if let o = online { status = o.connected ? "🌍 Online vs \(g.peerName) (\(o.via)), on your \(g.friendOnMyRight ? "RIGHT" : "LEFT")" : "🌍 Knocking on your friend's router…" }
        else if let p = g.peer, net?.connected == true { status = "🟢 Connected: \(p.name) (on your \(g.friendOnMyRight ? "RIGHT" : "LEFT"))" }
        else { status = "🔎 Looking for a worthy opponent nearby…" }
        let s = NSMenuItem(title: status, action: nil, keyEquivalent: ""); s.isEnabled = false
        menu.addItem(s)
        if g.peer != nil || g.bot != nil {
            let sc = NSMenuItem(title: "Score: \(g.name) \(g.myKills) – \(g.enemyKills) \(g.remote.state?.name ?? g.peerName)", action: nil, keyEquivalent: "")
            sc.isEnabled = false; menu.addItem(sc)
        }
        menu.addItem(.separator())
        let side = NSMenuItem(title: "My friend sits on my…", action: nil, keyEquivalent: ""); side.isEnabled = false
        menu.addItem(side)
        let l = NSMenuItem(title: "    ⬅ Left", action: #selector(sideLeft), keyEquivalent: ""); l.target = self; l.state = g.friendOnMyRight ? .off : .on
        let r = NSMenuItem(title: "    Right ➡", action: #selector(sideRight), keyEquivalent: ""); r.target = self; r.state = g.friendOnMyRight ? .on : .off
        menu.addItem(l); menu.addItem(r)
        menu.addItem(.separator())
        let prac = NSMenuItem(title: g.bot == nil ? "Practice vs Sir Pointsalot (bot)" : "Stop practice", action: #selector(togglePractice), keyEquivalent: "p")
        prac.target = self; menu.addItem(prac)
        let lnk = NSMenuItem(title: "🔗 Send Join Link (iMessage)…", action: #selector(sendJoinLink), keyEquivalent: "l"); lnk.target = self; menu.addItem(lnk)
        let onl = NSMenuItem(title: online == nil ? "🌍 Play Online with Codes…" : "🌍 Online Match…", action: #selector(playOnline), keyEquivalent: ""); onl.target = self; menu.addItem(onl)
        let ip = NSMenuItem(title: "Connect to IP address…", action: #selector(connectIP), keyEquivalent: ""); ip.target = self; menu.addItem(ip)
        let nm = NSMenuItem(title: "Change my name (\(g.name))…", action: #selector(rename), keyEquivalent: ""); nm.target = self; menu.addItem(nm)
        let col = NSMenuItem(title: "Change my color", action: #selector(recolor), keyEquivalent: ""); col.target = self; menu.addItem(col)
        menu.addItem(.separator())
        let snd = NSMenuItem(title: "Sound effects", action: #selector(toggleSound), keyEquivalent: ""); snd.target = self; snd.state = (audio?.enabled ?? false) ? .on : .off
        let ann = NSMenuItem(title: "Announcer & taunt voices", action: #selector(toggleAnnouncer), keyEquivalent: ""); ann.target = self; ann.state = g.announcer ? .on : .off
        let idle = NSMenuItem(title: "Carry sword while working", action: #selector(toggleIdle), keyEquivalent: ""); idle.target = self; idle.state = g.showIdleSword ? .on : .off
        menu.addItem(snd); menu.addItem(ann); menu.addItem(idle)
        menu.addItem(.separator())
        let ip4 = localIPs().joined(separator: ", ")
        let me = NSMenuItem(title: "My IP: \(ip4.isEmpty ? "?" : ip4)", action: nil, keyEquivalent: ""); me.isEnabled = false; menu.addItem(me)
        let inv = NSMenuItem(title: "📦 Invite a Friend (installs it on their Mac)…", action: #selector(inviteFriend), keyEquivalent: ""); inv.target = self; menu.addItem(inv)
        let win = NSMenuItem(title: "🪟 Friend on Windows? Copy the PowerShell install line", action: #selector(copyWindowsInstall), keyEquivalent: ""); win.target = self; menu.addItem(win)
        let help = NSMenuItem(title: "How to play…", action: #selector(showHelp), keyEquivalent: ""); help.target = self; menu.addItem(help)
        let upd = NSMenuItem(title: "Check for Updates… (you have \(Updater.currentVersion))", action: #selector(checkForUpdates), keyEquivalent: ""); upd.target = self; menu.addItem(upd)
        let dg = NSMenuItem(title: "Copy Diagnostics", action: #selector(copyDiagnostics), keyEquivalent: ""); dg.target = self; menu.addItem(dg)
        let q = NSMenuItem(title: "Quit Swordsor", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"); menu.addItem(q)
    }

    @objc func sideLeft() { game.setFriendSide(right: false); defaults.set(false, forKey: "friendOnRight") }
    @objc func sideRight() { game.setFriendSide(right: true); defaults.set(true, forKey: "friendOnRight") }

    @objc func togglePractice() {
        if game.bot != nil { game.stopPractice(); return }
        if game.mode == .away { game.comeHome(reason: "practice") }
        let b = BotLink(ownerId: game.id, fromRight: game.friendOnMyRight, screens: { [weak self] in self?.platform.screens ?? [] })
        b.onMessage = { [weak self] m in self?.game.receive(m, fromBot: true) }
        game.remote.state = nil
        game.myKills = 0; game.enemyKills = 0
        game.bot = b
        game.graceUntil = 0
    }

    @objc func connectIP() {
        let a = NSAlert()
        a.messageText = "Connect to your friend's computer"
        a.informativeText = "Type the IP shown in THEIR ⚔️ menu (\"My IP\"). Only needed if automatic discovery doesn't find them."
        let tf = NSTextField(frame: CGRect(x: 0, y: 0, width: 220, height: 24)); tf.placeholderString = "192.168.1.42"
        a.accessoryView = tf
        a.addButton(withTitle: "Connect"); a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn, !tf.stringValue.isEmpty {
            let parts = tf.stringValue.split(separator: ":")
            net?.connect(host: String(parts[0]), port: parts.count > 1 ? UInt16(parts[1]) ?? NetLink.defaultPort : NetLink.defaultPort)
        }
    }

    @objc func rename() {
        let a = NSAlert()
        a.messageText = "What shall your cursor be called?"
        let tf = NSTextField(frame: CGRect(x: 0, y: 0, width: 220, height: 24)); tf.stringValue = game.name
        a.accessoryView = tf
        a.addButton(withTitle: "Knight me"); a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn {
            let n = String(tf.stringValue.trimmingCharacters(in: .whitespaces).prefix(18))
            if !n.isEmpty { game.name = n; defaults.set(n, forKey: "name"); game.sendHello() }
        }
    }

    @objc func recolor() { game.color = (game.color + 1) % Palette.colors.count; defaults.set(game.color, forKey: "color"); game.sendHello() }
    @objc func toggleSound() { audio?.enabled.toggle(); defaults.set(audio?.enabled ?? false, forKey: "sound") }
    @objc func toggleAnnouncer() { game.announcer.toggle(); defaults.set(game.announcer, forKey: "announcer") }
    @objc func toggleIdle() { game.showIdleSword.toggle(); defaults.set(game.showIdleSword, forKey: "idleSword") }

    func startInviteServer() -> InviteServer {
        if let invite { invite.start(); return invite }
        let s = InviteServer(bundlePath: Bundle.main.bundlePath, hostName: game.name)
        s.friendOnMyRight = { [weak self] in self?.game.friendOnMyRight ?? true }
        s.log = { [weak self] m in self?.log(m) }
        s.onInstallStarted = { [weak self] who in
            guard let self, let scr = NSScreen.main else { return }
            self.game.fx.banner("A SWORD IS BEING DELIVERED", "Your friend is installing Swordsor (\(who))", color: .cyan,
                                at: CGPoint(x: scr.frame.midX, y: scr.frame.midY + 120), life: 3.5)
            self.game.sound?.play(.portal, volume: 0.6, pan: 0)
        }
        s.start()
        invite = s
        return s
    }

    @objc func copyWindowsInstall() {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Updater.windowsInstallLine, forType: .string)
        screenBanner("POWERSHELL LINE COPIED", "On their PC: Start → type PowerShell → paste → Enter")
    }

    @objc func inviteFriend() {
        _ = startInviteServer()
        let cmds = InviteServer.commands(ips: localIPs())
        let a = NSAlert()
        a.messageText = "📦 Put Swordsor on your friend's Mac"
        a.informativeText = """
        On THEIR Mac (same Wi-Fi as you): open Terminal (⌘-Space, type “Terminal”, Return), paste this one line and press Return.

        It downloads Swordsor straight from your Mac, installs it in Applications, opens it and aims it at you. No App Store, no “unidentified developer” warning.

        Keep Swordsor running here while they install. If macOS asks whether Swordsor may accept incoming network connections, click Allow, or their download can't reach you.
        """
        let main = cmds.first ?? "(no network — connect to Wi-Fi first)"
        let big = NSTextField(labelWithString: main)
        big.font = .monospacedSystemFont(ofSize: 17, weight: .bold)
        big.isSelectable = true
        let alt = NSTextField(wrappingLabelWithString: cmds.count > 1 ? "If that one doesn't connect, try:\n" + cmds.dropFirst().joined(separator: "\n") : "")
        alt.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        alt.isSelectable = true
        let stack = NSStackView(views: [big, alt]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        stack.frame = CGRect(x: 0, y: 0, width: 380, height: cmds.count > 1 ? 34 + 15 * CGFloat(cmds.count) : 28)
        a.accessoryView = stack
        a.addButton(withTitle: "Copy Command"); a.addButton(withTitle: "Done")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(main, forType: .string)
        }
    }

    // MARK: online (different networks)

    func simpleAlert(_ title: String, _ text: String) {
        let a = NSAlert(); a.messageText = title; a.informativeText = text
        NSApp.activate(ignoringOtherApps: true); a.runModal()
    }

    func screenBanner(_ t: String, _ sub: String, color: RGB = .cyan) {
        guard let scr = NSScreen.main else { return }
        game.fx.banner(t, sub, color: color, at: CGPoint(x: scr.frame.midX, y: scr.frame.midY + 120), life: 3.5)
    }

    @objc func playOnline() {
        if let o = online {
            let a = NSAlert()
            a.messageText = o.connected ? "🌍 You're fighting \(game.peerName) over the internet" : "🌍 Still knocking on your friend's router…"
            a.informativeText = o.connected ? "Connected \(o.via == "internet" ? "across the internet" : "on the same network") (\(o.peerDescription))." : "Make sure they pasted YOUR code and pressed Connect too."
            a.addButton(withTitle: "Leave Online Match"); a.addButton(withTitle: "Keep Going")
            NSApp.activate(ignoringOtherApps: true)
            if a.runModal() == .alertFirstButtonReturn { leaveOnline() }
            return
        }
        let o = OnlineLink()
        o.log = { [weak self] m in self?.log("online: " + m) }
        online = o
        o.start(lanIP: localIPs().first) { [weak self] r in
            guard let self else { return }
            switch r {
            case .failure(let e): self.leaveOnline(); self.simpleAlert("Can't go online", "\(e)")
            case .success(let code): self.showOnlineDialog(o, code: code)
            }
        }
    }

    func showOnlineDialog(_ o: OnlineLink, code: String) {
        var typed = ""
        while true {
            let a = NSAlert()
            a.messageText = "🌍 Sword fight someone on another network"
            var info = """
            1. Send your friend YOUR code (iMessage, Discord, carrier pigeon).
            2. Paste THEIR code below and press Connect. They do the same with yours.

            Press Connect within a couple of minutes of each other. Their screen goes “next to” yours on the side set in the ⚔️ menu.
            """
            if let w = o.natWarning { info += "\n\n⚠️ " + w }
            a.informativeText = info
            let mineLabel = NSTextField(labelWithString: "Your code:")
            let mine = NSTextField(labelWithString: code)
            mine.font = .monospacedSystemFont(ofSize: 20, weight: .bold); mine.isSelectable = true
            let theirsLabel = NSTextField(labelWithString: "Friend's code:")
            let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 300, height: 28))
            field.placeholderString = "XXXXXX-XXXXXX-XXXXXX"; field.stringValue = typed
            field.font = .monospacedSystemFont(ofSize: 16, weight: .regular)
            let stack = NSStackView(views: [mineLabel, mine, theirsLabel, field])
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 6
            stack.frame = CGRect(x: 0, y: 0, width: 320, height: 110)
            a.accessoryView = stack
            a.addButton(withTitle: "Connect"); a.addButton(withTitle: "Copy My Code"); a.addButton(withTitle: "Cancel")
            a.window.initialFirstResponder = field
            NSApp.activate(ignoringOtherApps: true)
            let r = a.runModal()
            typed = field.stringValue
            if r == .alertSecondButtonReturn {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(code, forType: .string)
                continue
            }
            if r != .alertFirstButtonReturn { leaveOnline(); return }
            if let e = o.connect(code: typed) { simpleAlert("Hmm.", "\(e)"); continue }
            break
        }
        activateOnline(o, waiting: "Waiting for your friend to paste your code")
    }

    /// Points the game at an internet link (the Wi-Fi link stays up but goes quiet) and watches it.
    func activateOnline(_ o: OnlineLink, waiting: String?) {
        if game.bot != nil { togglePractice() }
        combo?.online = o
        o.onConnected = { [weak self] via in
            self?.screenBanner("CONNECTED \(via == "internet" ? "ACROSS THE INTERNET" : "(SAME NETWORK)")", "Distance is no excuse. Shove your cursor off the \(self?.game.friendOnMyRight == true ? "right" : "left") edge.")
            self?.game.sound?.play(.fanfare, volume: 0.6, pan: 0)
        }
        if let waiting { screenBanner("KNOCKING ON THEIR ROUTER…", waiting) }
        onlineWatch?.invalidate()
        onlineWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            guard let self, let o = self.online else { t.invalidate(); return }
            if o.gaveUp {
                t.invalidate()
                let fromLink = self.linkSession != nil
                self.log("internet link gave up (peer shares our router: \(o.peerSharesRouter))")
                self.leaveOnline()
                if self.net?.connected == true {   // the nearby link got there instead
                    self.screenBanner("CONNECTED NEARBY", "Over \(self.net?.pathDescription ?? "Wi-Fi") instead of the internet")
                    return
                }
                if o.peerSharesRouter {
                    self.simpleAlert("This Wi-Fi won't let your Macs talk",
                        "You're both on the same network, and it blocks devices from reaching each other (normal at school, work and cafés).\n\nSwordsor 1.2 and newer connect side-by-side Macs directly over peer-to-peer Wi-Fi instead (like AirDrop):\n• Both Macs: Wi-Fi ON (you don't have to join anything)\n• Both Macs: Swordsor 1.2 or newer (⚔️ → Check for Updates)\n• Sit close together. They find each other within a few seconds; no link needed.")
                    return
                }
                self.simpleAlert("Couldn't reach your friend's computer",
                    "Nothing came back after 2½ minutes.\n\n" + (fromLink ? "• Links only work while Swordsor stays open on their computer. Ask for a fresh one.\n" : "• Did they paste YOUR code and press Connect?\n") +
                    "• Is Swordsor allowed through the firewall on both Macs (System Settings → Network → Firewall)?\n• Some networks (school, office, some phone carriers) block this. A phone hotspot on one side usually fixes it.")
            }
        }
    }

    // MARK: join links (iMessage)

    @objc func sendJoinLink() {
        leaveOnline()
        let s = LinkSession()
        s.log = { [weak self] m in self?.log("link: " + m) }
        s.onJoinerArrived = { [weak self] who in self?.screenBanner("\(who.uppercased()) TAPPED YOUR LINK", "Connecting…") }
        linkSession = s; online = s.online
        activateOnline(s.online, waiting: nil)
        s.host(name: game.name, lanIP: localIPs().first) { [weak self] r in
            guard let self else { return }
            switch r {
            case .failure(let e): self.leaveOnline(); self.simpleAlert("Can't make a link", "\(e)")
            case .success(let l): self.composeMessage(l)
            }
        }
    }

    func composeMessage(_ l: JoinLink) {
        installLineIsLive { [weak self] live in
            guard let self else { return }
            let text = l.message(includeInstall: live)
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
            self.screenBanner("CHALLENGE LINK READY", "Send it in Messages. It works as long as Swordsor stays open.")
            NSApp.activate(ignoringOtherApps: true)
            if let svc = NSSharingService(named: .composeMessage), svc.canPerform(withItems: [text]) {
                svc.perform(withItems: [text])
            } else {
                self.simpleAlert("Link copied", "Paste it into Messages (⌘V) and send it to your friend:\n\n\(l.url)")
            }
        }
    }

    /// Only advertise the internet installer once the GitHub release actually exists.
    func installLineIsLive(_ done: @escaping (Bool) -> Void) {
        var r = URLRequest(url: URL(string: "https://github.com/\(Updater.repo)/releases/latest/download/install.ps1")!)
        r.httpMethod = "HEAD"; r.timeoutInterval = 4
        URLSession.shared.dataTask(with: r) { _, resp, _ in
            let ok = ((resp as? HTTPURLResponse)?.statusCode ?? 0) == 200
            DispatchQueue.main.async { done(ok) }
        }.resume()
    }

    @objc func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue else { return }
        log("opened URL \(s.prefix(40))…")
        if URL(string: s)?.host == "ping" {   // silent health check: proves links reach the running app
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/dev.charles.swordsor")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? "pong \(Updater.currentVersion) pid \(getpid()) \(Date())\n".write(to: dir.appendingPathComponent("pong.txt"), atomically: true, encoding: .utf8)
            return
        }
        guard let l = JoinLink.parse(s) else {
            if game != nil { simpleAlert("That link is broken", "It might have been cut off when it was copied. Ask for a fresh one.") }
            return
        }
        if game == nil { pendingLink = l } else { joinFromLink(l) }
    }

    func joinFromLink(_ l: JoinLink) {
        if linkSession?.isHost == true, linkSession?.link?.room == l.room {
            simpleAlert("That's your own link", "Send it to your friend. When THEY tap it, you'll fight."); return
        }
        leaveOnline()
        let s = LinkSession()
        s.log = { [weak self] m in self?.log("link: " + m) }
        linkSession = s; online = s.online
        activateOnline(s.online, waiting: "Joining \(l.hostName)…")
        s.join(l, myName: game.name, lanIP: localIPs().first) { [weak self] err in
            guard let self, let err else { return }
            self.leaveOnline(); self.simpleAlert("Couldn't join \(l.hostName)", "\(err)")
        }
    }

    // MARK: updates

    @objc func checkForUpdates() { Updater.shared.check(userInitiated: true) }

    func setupUpdater() {
        let u = Updater.shared
        u.canInterrupt = { [weak self] in (self?.game.mode ?? .free) == .free }
        u.willRelaunch = { [weak self] in self?.online?.close(); self?.net?.close(); self?.platform.emergencyRelease() }
        game.onPeerApp = { [weak self] theirs, who in
            guard let self, Updater.isNewer(theirs, than: Updater.currentVersion), !self.peerUpdateChecked.contains(theirs) else { return }
            self.peerUpdateChecked.insert(theirs)
            self.log("\(who) has Swordsor \(theirs); checking for an update")
            Updater.shared.check(userInitiated: false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { Updater.shared.checkAutomaticallyIfDue() }
    }

    func leaveOnline() {
        onlineWatch?.invalidate(); onlineWatch = nil
        linkSession?.close(); linkSession = nil
        online?.close(); online = nil
        combo?.online = nil
    }

    @objc func showHelp() {
        let a = NSAlert()
        a.messageText = "⚔️ Swordsor — cursor sword fighting"
        a.informativeText = """
        Your cursor now carries a weapon. Your friend's does too.

        1. Both of you run Swordsor on the same Wi-Fi. It finds them automatically (or use “Connect to IP”). Friend doesn't have it? ⚔️ → Invite a Friend.
        2. In the ⚔️ menu, tell it which side your friend sits on.
        3. Shove your cursor off that edge of your screen. It flies onto THEIR computer (Mac or Windows PC).

        When an enemy cursor is on your screen, nobody can click anything — your mouse becomes a sword until the intruder leaves or dies. The invader can never click your stuff. Only fight.

        • Whip the mouse to swing — speed = damage
        • Click: lunge/stab
        • Hold right-click: block (tap it right before a hit to PARRY)
        • T or Space: taunt (out loud)
        • Esc: flee like a coward (in practice: stop practicing)

        Die and your cursor crashes. First to 5 is Champion of the Desktop.
        Friend far away? “Play Online” and swap codes.
        No friend handy? “Practice vs Sir Pointsalot” in the menu.
        """
        a.addButton(withTitle: "En garde!")
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    func localIPs() -> [String] {
        var out: [String] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let flags = Int32(cur.pointee.ifa_flags)
            if let sa = cur.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET), (flags & IFF_LOOPBACK) == 0, (flags & IFF_UP) != 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                let s = String(cString: host)
                let name = String(cString: cur.pointee.ifa_name)
                if !s.hasPrefix("169.254") && (name.hasPrefix("en")) { out.append(s) }
            }
            p = cur.pointee.ifa_next
        }
        return out
    }

    // MARK: live test (real windows, real capture; synthetic input injected after the NSEvent layer)

    var liveEvents = 0
    func runLiveTest() {
        var report: [String] = []
        let frontBefore = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        report.append("front app before: \(frontBefore)")
        // count real NSEvents that reach our local monitor
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown], handler: { [weak self] e in self?.liveEvents += 1; return e }) { monitors.append(m) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            self.togglePractice()
        }
        var t: CGFloat = 0
        let driver = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            guard let self, self.game.mode != .free else { return }
            t += 1.0 / 120
            let g = self.game!
            let d = (g.remote.hand + CGPoint(x: -95, y: -10) - g.virtualHand) * 0.1 + CGPoint(x: sin(t * 13) * 9, y: cos(t * 26) * 13)
            g.mouseDelta(dx: d.x, dy: -d.y)
            if Int(t * 120) % 100 == 0 { g.leftDown() }
        }
        RunLoop.main.add(driver, forMode: .common)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self else { return }
            report.append("during duel: mode=\(self.game.mode.rawValue) captured=\(self.platform.captured) appActive=\(NSApp.isActive) keyWindow=\(NSApp.keyWindow != nil) windowsCatchClicks=\(self.platform.windows.allSatisfy { !$0.ignoresMouseEvents })")
            // try a real synthetic mouse move through the HID tap (only arrives if this app is trusted)
            let ev = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: 300, y: 300), mouseButton: .left)
            ev?.post(tap: .cghidEventTap)
            print("SCREENSHOT_NOW"); fflush(stdout)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.5) { [weak self] in
            guard let self else { return }
            report.append("stats: \(self.game.stats) score \(self.game.myKills)-\(self.game.enemyKills)")
            report.append("real NSEvents seen by monitor: \(self.liveEvents) (AXTrusted=\(AXIsProcessTrusted()))")
            self.game.bot = nil
            self.game.remote.state = nil
            self.game.flee()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                report.append("after flee: mode=\(self.game.mode.rawValue) captured=\(self.platform.captured) windowsPassClicks=\(self.platform.windows.allSatisfy { $0.ignoresMouseEvents }) front app=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
                report.append("log: " + self.logLines.suffix(6).joined(separator: " | "))
                print(report.joined(separator: "\n")); fflush(stdout)
                NSApp.terminate(nil)
            }
        }
    }

    // MARK: smoke test

    func finishSmoke() {
        var r: [String] = []
        r.append("windows=\(platform.windows.count) screens=\(platform.screens.map { "\(Int($0.width))x\(Int($0.height))" })")
        r.append("frames=\(smokeFrames) in 3s (\(smokeFrames / 3) fps)")
        r.append("displayLink=\(displayLink != nil) timerFallback=\(fallbackTimer != nil) statusItem=\(statusItem.button?.title ?? "nil")")
        r.append("audio=\(audio.map { $0.running ? "running" : "stopped" } ?? "skipped")")
        r.append("windowsIgnoreMouse=\(platform.windows.allSatisfy { $0.ignoresMouseEvents }) level=\(platform.windows.first?.level.rawValue ?? -1)")
        let out = r.joined(separator: "\n")
        print(out)
        try? out.write(toFile: NSTemporaryDirectory() + "swordsor-smoke.txt", atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }
}
