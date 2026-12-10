import AppKit

// MARK: - Headless harness

final class FakePlatform: Platform {
    var screens: [CGRect]
    var now: Double = 1000
    var mouse: CGPoint
    var captured = false
    var captures = 0
    var releases: [CGPoint] = []
    var push: CGFloat = 0
    var realTime = false
    let t0 = CACurrentMediaTime()

    init(screens: [CGRect], mouse: CGPoint) { self.screens = screens; self.mouse = mouse }
    func mouseLocation() -> CGPoint { mouse }
    func capture() { if !captured { captured = true; captures += 1 } }
    func release(warpTo p: CGPoint) { if captured { captured = false; releases.append(p); mouse = p } }
    func takeEdgePush(facingRight: Bool) -> CGFloat { let p = push; push = 0; return p }
}

/// Two in-memory links wired together.
final class PipeLink: Link {
    var onMessage: ((Msg) -> Void)?
    weak var other: PipeLink?
    var connected = true
    var inbox: [Msg] = []
    let coder = (JSONEncoder(), JSONDecoder())
    func send(_ m: Msg) {
        // round-trip through JSON so the wire format is exercised too
        guard let d = try? coder.0.encode(m), let back = try? coder.1.decode(Msg.self, from: d) else { fatalError("codec") }
        other?.inbox.append(back)
    }
    func deliver() { let msgs = inbox; inbox.removeAll(); for m in msgs { onMessage?(m) } }
    static func pair() -> (PipeLink, PipeLink) { let a = PipeLink(), b = PipeLink(); a.other = b; b.other = a; return (a, b) }
}

enum Harness {
    static var failures = 0
    static var linkKeeper: AnyObject?
    static func check(_ cond: Bool, _ msg: String) {
        print((cond ? "  ✅ " : "  ❌ ") + msg)
        if !cond { failures += 1 }
    }

    // MARK: selftest

    static func selftest() -> Int32 {
        print("— physics")
        do {
            let f = Fighter(at: CGPoint(x: 500, y: 500), weapon: .longsword)
            for _ in 0..<480 { f.step(dt: 1.0 / 240, newHand: CGPoint(x: 500, y: 500), enemy: nil, now: 0) }
            let restDir = (f.tip - f.hand).norm
            check(abs((f.tip - f.hand).len - f.spec.length) < 0.5, "blade keeps its length (\(Int((f.tip - f.hand).len)) px)")
            check(restDir.y > 0.55 && restDir.x > 0.6, "sword settles into en-garde pose (dir \(String(format: "%.2f,%.2f", restDir.x, restDir.y)))")
            var maxTip: CGFloat = 0
            for i in 0..<60 {
                let x = 500 + CGFloat(i) * 25    // 6000 px/s whip
                f.step(dt: 1.0 / 240, newHand: CGPoint(x: x, y: 500), enemy: nil, now: 0)
                maxTip = max(maxTip, f.tipVel.len)
            }
            for _ in 0..<60 { f.step(dt: 1.0 / 240, newHand: f.hand, enemy: nil, now: 0); maxTip = max(maxTip, f.tipVel.len) }
            let after = (f.tip - f.hand).norm
            check(maxTip > 2000, "whipping the mouse swings the blade fast (peak tip \(Int(maxTip)) px/s)")
            check(after.x < 0.5, "blade trails behind a fast move (dir.x \(String(format: "%.2f", after.x)))")
            for w in WeaponKind.allCases {
                let g = Fighter(at: .zero, weapon: w)
                var ok = true
                for i in 0..<2400 {
                    let h = CGPoint(x: sin(CGFloat(i) * 0.05) * 300, y: cos(CGFloat(i) * 0.031) * 200)
                    g.step(dt: 1.0 / 240, newHand: h, enemy: CGPoint(x: 400, y: 0), now: Double(i) / 240)
                    if !g.tip.x.isFinite || (g.tip - g.hand).len > g.spec.length * 1.6 { ok = false }
                }
                check(ok, "\(g.spec.name) stays numerically stable under 10s of thrashing")
            }
        }

        print("— combat math")
        do {
            let a = Fighter(at: CGPoint(x: 0, y: 0), weapon: .longsword)
            a.tip = CGPoint(x: 118, y: 0); a.hilt = .zero
            a.tipVel = CGPoint(x: 0, y: 3000); a.handVel = .zero
            let h = Combat.testHit(a, victimHand: CGPoint(x: 92, y: 18), victimVel: .zero, now: 0)
            check(h != nil, "fast blade through a cursor = hit")
            if let h { check(h.dmg > 10 && h.dmg < 60, "damage is sane (\(h.dmg))"); check(h.knock.len > 300, "knockback applied (\(Int(h.knock.len)))") }
            a.tipVel = CGPoint(x: 0, y: 100)
            check(Combat.testHit(a, victimHand: CGPoint(x: 100, y: 8), victimVel: .zero, now: 0) == nil, "resting the blade on someone does nothing")
            a.tipVel = CGPoint(x: 0, y: 3000)
            check(Combat.testHit(a, victimHand: CGPoint(x: 100, y: 200), victimVel: .zero, now: 0) == nil, "missing is a miss")
            let c = Combat.testClash(a, otherHilt: CGPoint(x: 60, y: -60), otherTip: CGPoint(x: 60, y: 60), otherTipVel: .zero, now: 0)
            check(c != nil, "crossing blades clash")
        }

        print("— two Macs side by side (in-memory link)")
        do {
            let pa = FakePlatform(screens: [CGRect(x: 0, y: 0, width: 1512, height: 982)], mouse: CGPoint(x: 1400, y: 500))
            let pb = FakePlatform(screens: [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 1440, y: 0, width: 1920, height: 1080)], mouse: CGPoint(x: 1000, y: 400))
            let (la, lb) = PipeLink.pair()
            let A = Game(platform: pa, id: "aaaa", name: "Alice", color: 0, friendOnMyRight: true, weapon: .longsword)
            let B = Game(platform: pb, id: "bbbb", name: "Bob", color: 0, friendOnMyRight: true, weapon: .longsword)   // wrong on purpose: negotiation must fix it
            A.net = la; B.net = lb
            la.onMessage = { A.receive($0) }; lb.onMessage = { B.receive($0) }
            var aLog: [String] = [], bLog: [String] = []
            A.log = { aLog.append($0) }; B.log = { bLog.append($0) }
            func step(_ n: Int, _ body: (Int) -> Void = { _ in }) {
                for i in 0..<n {
                    pa.now += 1.0 / 120; pb.now += 1.0 / 120
                    body(i)
                    A.tick(); B.tick(); la.deliver(); lb.deliver()
                }
            }
            step(240)
            check(A.peer?.name == "Bob" && B.peer?.name == "Alice", "hello exchange: both know each other")
            check(A.friendOnMyRight != B.friendOnMyRight, "side negotiation resolved (A: friend on \(A.friendOnMyRight ? "right" : "left"), B: \(B.friendOnMyRight ? "right" : "left"))")
            check(B.enemyColor != B.color, "same color picks get auto-separated")

            // A shoves cursor off the right edge
            pa.mouse = CGPoint(x: 1511, y: 491)
            step(2)
            pa.push = 60
            step(2)
            check(A.mode == .away && pa.captured, "A's cursor crossed onto Bob's Mac and A's mouse is captured")
            let landed = A.me.hand
            check(landed.x < 60 && abs(landed.y - 450) < 30, "lands on Bob's left edge screen at matching height (\(Int(landed.x)),\(Int(landed.y)))")
            step(30)
            check(B.mode == .duelHome && pb.captured, "Bob is now in a duel; his clicks are confiscated")
            check(B.fx.banners.contains { !$0.text.isEmpty }, "Bob sees an invasion banner")

            // A walks toward Bob's hand and swings through it repeatedly
            var t: CGFloat = 0
            step(1500) { i in
                t += 1.0 / 120
                let goal = A.remote.hand + CGPoint(x: -95, y: -10)
                let d = goal - A.virtualHand
                var delta = d * 0.12
                // big fast figure-8 swings
                delta += CGPoint(x: sin(t * 13) * 9, y: cos(t * 26) * 13)
                A.mouseDelta(dx: delta.x, dy: -delta.y)
                if i % 90 == 0 { A.leftDown() }
            }
            print("     A stats: \(A.stats)\n     B stats: \(B.stats)")
            check(A.stats.hitsDealt > 0 && B.stats.hitsTaken > 0, "A lands hits on Bob (\(B.stats.hitsTaken))")
            check(B.stats.deaths > 0 && A.myKills + A.stats.kills > 0, "Bob's cursor died at least once (deaths \(B.stats.deaths))")
            check(A.myKills == B.enemyKills, "scoreboards agree (\(A.myKills) vs \(B.enemyKills))")

            // walk back home
            let before = pa.releases.count
            step(400) { _ in A.mouseDelta(dx: -40, dy: 0) }
            check(A.mode == .free && !pa.captured && pa.releases.count > before, "A walked back home and got the real mouse back")
            if let w = pa.releases.last { check(w.x > 1300, "real cursor warped to A's right edge (\(Int(w.x)))") }
            step(120)
            check(B.mode == .free && !pb.captured, "Bob is released once the intruder leaves")

            // invade again, then Esc
            pa.mouse = CGPoint(x: 1511, y: 300); step(2); pa.push = 60; step(30)
            check(A.mode == .away, "re-invade")
            A.flee(); step(80)
            check(A.mode == .free && B.mode == .free, "Esc = flee home, both released")

            // Bob counter-invades onto Alice's Mac (to his left) and dies there; must respawn at home
            pb.mouse = CGPoint(x: 0, y: 450); step(2); pb.push = 60; step(30)
            check(B.mode == .away && A.mode == .duelHome, "Bob counter-invades through his LEFT edge")
            B.me.hp = 1
            step(900) { _ in
                let d = (A.remote.hand + CGPoint(x: -95, y: -10) - A.virtualHand) * 0.15 + CGPoint(x: sin(pa.now * 13) * 9, y: cos(pa.now * 26) * 13)
                A.mouseDelta(dx: d.x, dy: -d.y)
            }
            check(B.stats.deaths >= 2, "Bob died abroad (deaths \(B.stats.deaths))")
            check(B.mode != .away && B.myOwner == "bbbb", "Bob respawned on his own Mac after dying abroad (mode \(B.mode))")
            step(120)
            check(A.mode == .free && !pa.captured, "Alice gets her mouse back after the invader is gone")
            print("     A log tail: " + aLog.suffix(4).joined(separator: " | "))
            print("     B log tail: " + bLog.suffix(4).joined(separator: " | "))

            // knock someone across the border
            pa.mouse = CGPoint(x: 1511, y: 500); step(2); pa.push = 60; step(10)
            if A.mode == .away {
                A.me.hand = CGPoint(x: 30, y: 450); A.virtualHand = A.me.hand
                A.takeHit(HitEvent(dmg: 1, crit: false, stab: false, x: 40, y: 450, kx: -2400, ky: 0, weapon: 3, owner: "bbbb"))
                step(60)
                check(A.mode != .away, "a big noodle knockback can YEET you back to your own Mac")
            }

            // disconnect safety
            pa.mouse = CGPoint(x: 1511, y: 500); step(2); pa.push = 60; step(10)
            la.connected = false
            la.other = nil; lb.other = nil
            step(400)
            print("     after disconnect: A.mode=\(A.mode) captured=\(pa.captured) peer=\(A.peer?.name ?? "nil") remoteFresh=\(A.remote.fresh(pa.now)) owner=\(A.remote.state?.owner ?? "-") log: " + aLog.suffix(3).joined(separator: " | "))
            check(!pa.captured && A.mode == .free, "if the friend's Mac vanishes while you're over there, you get your mouse back")
        }

        print("— practice bot")
        do {
            let p = FakePlatform(screens: [CGRect(x: 0, y: 0, width: 1512, height: 982)], mouse: CGPoint(x: 700, y: 500))
            let G = Game(platform: p, id: "me", name: "Charles", color: 0, friendOnMyRight: true)
            let bot = BotLink(ownerId: "me", fromRight: true, screens: { p.screens })
            bot.onMessage = { G.receive($0, fromBot: true) }
            G.bot = bot
            let snd = SoundLog()
            G.sound = snd
            var t: CGFloat = 0
            for _ in 0..<(120 * 40) {
                p.now += 1.0 / 120; t += 1.0 / 120
                if G.mode != .free {
                    let d = (G.remote.hand + CGPoint(x: -95, y: -10) - G.virtualHand) * 0.1 + CGPoint(x: sin(t * 13) * 9, y: cos(t * 26) * 13)
                    G.mouseDelta(dx: d.x, dy: -d.y)
                }
                G.tick()
            }
            print("     stats: \(G.stats) score \(G.myKills)-\(G.enemyKills)")
            check(p.captures >= 1, "bot invasion captures the mouse")
            check(G.stats.hitsTaken > 0, "Sir Pointsalot fights back (\(G.stats.hitsTaken) hits taken)")
            check(G.stats.hitsDealt > 0, "you can hit the bot (\(G.stats.hitsDealt))")
            check(G.stats.kills + G.stats.deaths > 0, "somebody died in 40s of practice")
            check(G.fx.feed.allSatisfy { !$0.line.isEmpty && !$0.killer.isEmpty }, "deaths show up as chat messages (\(G.fx.feed.map { $0.line }))")
            let legacy: Set<Sfx> = [.zap, .boing, .slash, .slap, .clang]
            check(snd.played.contains(.death) && !snd.played.contains(.trombone), "deaths play the new death sounds, not the trombone")
            check(snd.played.isDisjoint(with: legacy), "weapons use their own sounds now (played: \(snd.played.map { $0.rawValue }.sorted()))")
            check(!snd.played.isDisjoint(with: [.swordHit, .saberHit, .squeak, .meatSlap, .bread, .spatula]), "weapon hit sounds play")
            check(G.clashSound(.plasma, .longsword) == .saberClash && G.clashSound(.noodle, .plasma) == .squeak
                  && G.clashSound(.trout, .longsword) == .meatSlap && G.clashSound(.longsword, .spatula) == .swordClash, "clash sound picks the silliest weapon")
            // Esc in practice: run until the bot has us captured, then quit practice
            if G.mode == .free {
                for _ in 0..<(120 * 10) where G.mode == .free { p.now += 1.0 / 120; G.tick() }
            }
            for _ in 0..<(120 * 6) where G.me.dead || G.mode == .free { p.now += 1.0 / 120; G.tick() }
            G.me.weapon = .plasma; snd.hums = [:]
            for _ in 0..<30 { p.now += 1.0 / 120; G.tick() }
            check((snd.hums[0] ?? 0) > 0.1, "light saber hums while it's out (level \(snd.hums[0] ?? 0), mode \(G.mode), dead \(G.me.dead))")
            let wasCaptured = p.captured
            G.stopPractice()
            let banner = G.fx.banners.contains { $0.text == "PRACTICE OVER" }
            for _ in 0..<(120 * 3) { p.now += 1.0 / 120; G.tick() }
            check(wasCaptured && G.bot == nil && G.mode == .free && !p.captured, "Esc during practice ends it and hands the mouse back (was captured: \(wasCaptured))")
            check(banner, "PRACTICE OVER banner shows")
        }

        print("— combos")
        do {
            let p = FakePlatform(screens: [CGRect(x: 0, y: 0, width: 1512, height: 982)], mouse: CGPoint(x: 700, y: 500))
            let G = Game(platform: p, id: "me", name: "Charles", color: 0, friendOnMyRight: true)
            let snd = SoundLog(); G.sound = snd
            var order: [Sfx] = []
            snd.onPlay = { if $0.rawValue.hasPrefix("combo") { order.append($0) } }
            func landHit(blocked: Bool = false) { p.now += 0.6; G.handleFx(FxEvent(kind: .hit, x: 900, y: 500, dmg: 8, blocked: blocked, weapon: 0, owner: "me"), fromMe: false) }
            func takeHit() { p.now += 0.6; G.handleFx(FxEvent(kind: .hit, x: 700, y: 500, dmg: 8, weapon: 0, owner: "me"), fromMe: true) }
            for _ in 0..<6 { landHit() }
            check(order == [.combo1, .combo2, .combo3, .combo4, .combo5, .combo6], "hits 1-6 climb the combo sound (\(order.map { $0.rawValue }))")
            check(G.fullComboReady, "7th hit is primed for double damage")
            landHit()
            check(order.last == .comboFull && G.myCombo == 0 && G.fullCombos == 1, "7th hit is a FULL COMBO, then it starts over")
            check(G.fx.banners.contains { $0.text == "FULL COMBO!" }, "FULL COMBO banner")
            order = []
            landHit(); landHit(); takeHit(); landHit()
            check(order == [.combo1, .combo2, .combo1, .combo1], "getting hit breaks your combo (\(order.map { $0.rawValue }))")
            order = []
            landHit(); landHit(blocked: true); landHit()
            check(order == [.combo2, .combo1], "a blocked hit breaks it too (\(order.map { $0.rawValue }))")
            order = []
            landHit(); p.now += Game.comboWindow + 0.1; landHit()
            check(order == [.combo2, .combo1], "waiting too long breaks it (\(order.map { $0.rawValue }))")
            let a = Audio(start: false)
            let combos: [Sfx] = [.combo1, .combo2, .combo3, .combo4, .combo5, .combo6, .comboFull]
            if Audio.soundsDir != nil {
                check(combos.allSatisfy { a.fromFile.contains($0) }, "combo clips load from Sounds/")
                check(a.fromFile.contains(.death) && a.buffers[.death]?.count == 3, "3 death sounds load from Sounds/")
                check([Sfx.squeak, .saberClash, .saberHit, .saberSwing, .swordClash, .swordSwing].allSatisfy { a.fromFile.contains($0) }, "recorded weapon clips load (\(a.fromFile.count) from files)")
            } else { print("     (no Sounds folder next to this binary — set SWORDSOR_SOUNDS to check the clips)") }
        }

        print("— online codes")
        do {
            let code = OnlineLink.encode(ip: "203.0.113.7", port: 49753, lan: "192.168.1.20")
            let d = OnlineLink.decode(code)
            check(code.count == 20 && d?.ip == "203.0.113.7" && d?.port == 49753 && d?.lan == "192.168.1.20", "code round-trips (\(code))")
            check(OnlineLink.decode(code.lowercased().replacingOccurrences(of: "-", with: " ")) != nil, "lowercase/spaces accepted")
            var typo = Array(code); typo[3] = typo[3] == "7" ? "8" : "7"
            check(OnlineLink.decode(String(typo)) == nil, "single-character typo rejected")
            check(OnlineLink.decode("hello") == nil, "garbage rejected")
            check(OnlineLink.decode(OnlineLink.encode(ip: "1.2.3.4", port: 1, lan: nil))?.lan == nil, "code without LAN address")
        }

        print("— join links")
        do {
            let code = OnlineLink.encode(ip: "203.0.113.7", port: 49753, lan: "192.168.1.20")
            let l = JoinLink.make(hostCode: code, hostName: "Charles & Co")
            let back = JoinLink.parse(l.url)
            check(back == l, "link round-trips (\(l.url))")
            check(JoinLink.parse(l.url.uppercased().replacingOccurrences(of: "SWORDSOR://JOIN", with: "swordsor://join")) != nil, "case-mangled link still parses")
            check(JoinLink.parse("swordsor://join/\(OnlineLink.normalize(code).dropLast(2))/\(l.room)") == nil, "truncated link rejected")
            let answer = JoinLink.Answer(code: "SC0721-Y2B70A-G08MAW", name: "Bob", app: "1.1.0")
            let sealed = l.seal(answer)
            check(sealed.flatMap { l.open($0) }?.name == "Bob", "joiner's answer decrypts with the link's key")
            let other = JoinLink.make(hostCode: code, hostName: "Eve")
            check(sealed.flatMap { other.open($0) } == nil, "a different link can't read it")
            check(!(sealed ?? "").contains("SC0721") && !l.topic.contains(l.room), "relay sees neither the code nor the room")
            check(l.message(includeInstall: false).contains(l.url), "iMessage text carries the link")
        }

        print("— nearby + internet links together")
        do {
            let (lanMine, lanTheirs) = PipeLink.pair()
            let (netMine, netTheirs) = PipeLink.pair()
            lanMine.connected = false; netMine.connected = false
            let c = ComboLink(lan: lanMine)
            var got: [String] = []
            c.onMessage = { got.append($0.fx?.text ?? "?") }
            c.send(Msg(fx: FxEvent(kind: .taunt, owner: "me", text: "knock")))
            check(lanTheirs.inbox.count == 1, "before anything connects, messages go out the nearby link")
            c.online = netMine
            lanMine.connected = true                       // peer-to-peer Wi-Fi found them
            func from(_ p: PipeLink, _ t: String) { p.inbox.append(Msg(fx: FxEvent(kind: .taunt, owner: "them", text: t))); p.deliver() }
            from(lanMine, "a"); from(netMine, "dup")
            check(got == ["a"], "only the working link is heard (got \(got))")
            netMine.connected = true                      // the internet link comes up too: the link you chose wins
            from(netMine, "b"); from(lanMine, "dup2")
            check(got == ["a", "b"], "a friend reachable both ways never lands hits twice (got \(got))")
            netMine.connected = false
            from(lanMine, "c")
            check(got.last == "c", "falls back to nearby when the internet link drops")
            _ = netTheirs
        }

        print(failures == 0 ? "\nALL GOOD ⚔️" : "\n\(failures) FAILURE(S)")
        return failures == 0 ? 0 : 1
    }

    // MARK: snapshot

    static func snapshot(dir: String) {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let p = FakePlatform(screens: [screen], mouse: CGPoint(x: 600, y: 450))
        let G = Game(platform: p, id: "me", name: "Charles", color: 0, friendOnMyRight: true)
        let R = Renderer(snapshot: true)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        func render(_ name: String, at: CGRect = screen) {
            let scale: CGFloat = 1
            let w = Int(at.width * scale), h = Int(at.height * scale)
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                       isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let nctx = NSGraphicsContext(bitmapImageRep: rep)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nctx
            let ctx = nctx.cgContext
            drawFakeDesktop(ctx, at)
            let saved = G.fx.shake; G.fx.shake = 0
            R.draw(ctx, screen: at, game: G)
            G.fx.shake = saved
            NSGraphicsContext.restoreGraphicsState()
            let png = rep.representation(using: .png, properties: [:])!
            try? png.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
            print("wrote \(dir)/\(name).png")
        }

        // Run a real practice fight, steering "my" mouse into the bot, and grab frames at good moments.
        let bot = BotLink(ownerId: "me", fromRight: true, screens: { p.screens })
        bot.onMessage = { G.receive($0, fromBot: true) }
        G.bot = bot
        G.me.weapon = .longsword
        bot.f.weapon = .baguette
        var t: CGFloat = 0
        var gotHit = false, gotDeath = false, gotClash = false, gotInvade = false
        var lastClashes = 0
        for frame in 0..<(120 * 90) {
            p.now += 1.0 / 120; t += 1.0 / 120
            if G.mode != .free && !G.me.dead {
                let d = (G.remote.hand + CGPoint(x: -95, y: -10) - G.virtualHand) * 0.1 + CGPoint(x: sin(t * 13) * 9, y: cos(t * 26) * 13)
                G.mouseDelta(dx: d.x, dy: -d.y)
                if frame % 150 == 0 { G.leftDown() }
            }
            if frame % 900 == 600 { G.taunt() }
            if frame % 900 == 300 { bot.taunt() }
            G.tick()
            if !gotInvade && G.mode == .duelHome && G.remote.hand.x < screen.maxX - 150 && frame > 50 {
                gotInvade = true; render("1-invasion")
            }
            if !gotClash && G.stats.clashes > lastClashes && G.fx.particles.count > 15 && !G.fx.banners.contains(where: { $0.life > 0.5 }) {
                gotClash = true; render("2-clash")
            }
            lastClashes = G.stats.clashes
            if !gotHit && G.fx.texts.count >= 2 && G.fx.particles.count > 30 && (G.tauntText != nil || bot.tauntText != nil) && G.fx.feed.isEmpty {
                gotHit = true; render("3-hit-and-taunt")
            }
            if !gotDeath, let d = G.fx.feed.first, p.now - d.time > 0.45 {
                gotDeath = true; render("4-death-chat")
            }
            if gotHit && gotDeath && gotClash && gotInvade { break }
        }
        print("stats: \(G.stats) kills \(G.myKills)-\(G.enemyKills)")
        // combo: five quick hits, then the 7th
        G.fx.banners.removeAll(); G.fx.texts.removeAll(); G.myCombo = 0
        for i in 0..<5 { p.now += 0.35; G.handleFx(FxEvent(kind: .hit, x: 980 + Double(i) * 30, y: 430 + Double(i) * 12, dmg: 9, weapon: 4, owner: "me"), fromMe: false); for _ in 0..<12 { p.now += 1.0 / 120; G.fx.update(dt: 1.0 / 120, now: p.now) } }
        render("7-combo-5")
        p.now += 0.35; G.handleFx(FxEvent(kind: .hit, x: 1100, y: 480, dmg: 9, weapon: 4, owner: "me"), fromMe: false)
        p.now += 0.35; G.handleFx(FxEvent(kind: .hit, x: 1120, y: 470, dmg: 18, crit: true, weapon: 4, owner: "me"), fromMe: false)
        for _ in 0..<30 { p.now += 1.0 / 120; G.fx.update(dt: 1.0 / 120, now: p.now) }
        render("8-full-combo")

        // weapon lineup
        G.bot = nil; G.remote.state = nil; G.fx.banners.removeAll(); G.fx.particles.removeAll(); G.fx.texts.removeAll()
        G.fx.feed.removeAll(); G.mode = .free
        G.showIdleSword = false
        let lineup = CGRect(x: 0, y: 0, width: 1512, height: 420)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(lineup.width), pixelsHigh: Int(lineup.height), bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let nctx = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = nctx
        let ctx = nctx.cgContext
        drawFakeDesktop(ctx, lineup)
        for (i, w) in WeaponKind.allCases.enumerated() {
            let h = CGPoint(x: 150 + CGFloat(i) * 245, y: 110)
            let spec = WeaponSpec.of(w)
            let dir = CGPoint(x: 0.45, y: 0.89).norm
            let cos = Cosmetics()
            cos.pupils = [CGPoint(x: CGFloat(i % 3) - 1, y: -2), CGPoint(x: 1, y: -2)]
            R.drawFighter(ctx, hand: h, hilt: h, tip: h + dir * spec.length, weapon: w, color: i, name: String(spec.name.dropFirst(2)),
                          hp: CGFloat(100 - i * 15), dead: false, blocking: false, stunned: i == 5, lunging: false, invuln: false,
                          taunt: nil, cos: cos, drawArrow: true, showHUD: true, now: 1.0)
        }
        R.drawBeachball(ctx, at: CGPoint(x: 1440, y: 360), spin: 0.4)
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir + "/5-armory.png"))
        print("wrote \(dir)/5-armory.png")

        // "away" view: my screen while my cursor is off fighting on a friend's Mac
        G.peer = PeerInfo(id: "bob", name: "Bob", screens: [CGRect(x: 0, y: 0, width: 1440, height: 900)], color: 3, isBot: false)
        G.mode = .away
        G.homeAnchor = CGPoint(x: 1500, y: 520)
        render("6-away")
    }

    static func drawFakeDesktop(_ ctx: CGContext, _ r: CGRect) {
        let g = CGGradient(colorsSpace: nil, colors: [CGColor(red: 0.13, green: 0.2, blue: 0.42, alpha: 1), CGColor(red: 0.55, green: 0.3, blue: 0.55, alpha: 1),
                                                      CGColor(red: 0.95, green: 0.55, blue: 0.4, alpha: 1)] as CFArray, locations: [0, 0.6, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: r.minX, y: r.maxY), end: CGPoint(x: r.maxX, y: r.minY), options: [])
        func window(_ f: CGRect, _ title: String) {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: CGColor(gray: 0, alpha: 0.4))
            ctx.setFillColor(CGColor(gray: 0.97, alpha: 1))
            ctx.addPath(CGPath(roundedRect: f, cornerWidth: 12, cornerHeight: 12, transform: nil)); ctx.fillPath()
            ctx.restoreGState()
            ctx.setFillColor(CGColor(gray: 0.9, alpha: 1)); ctx.fill(CGRect(x: f.minX, y: f.maxY - 34, width: f.width, height: 22))
            for (i, c) in [(1.0, 0.37, 0.34), (1.0, 0.75, 0.2), (0.25, 0.8, 0.3)].enumerated() {
                ctx.setFillColor(CGColor(red: c.0, green: c.1, blue: c.2, alpha: 1))
                ctx.fillEllipse(in: CGRect(x: f.minX + 14 + CGFloat(i) * 20, y: f.maxY - 22, width: 12, height: 12))
            }
            NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.darkGray])
                .draw(at: CGPoint(x: f.midX - 60, y: f.maxY - 25))
            ctx.setFillColor(CGColor(gray: 0.85, alpha: 1))
            for i in 0..<Int((f.height - 70) / 26) { ctx.fill(CGRect(x: f.minX + 24, y: f.maxY - 70 - CGFloat(i) * 26, width: f.width * CGFloat([0.8, 0.6, 0.7, 0.4][i % 4]), height: 9)) }
        }
        if r.height > 600 {
            window(CGRect(x: r.minX + 80, y: r.minY + 140, width: 640, height: 560), "Homework (final) (FINAL2).docx")
            window(CGRect(x: r.minX + 780, y: r.minY + 260, width: 620, height: 520), "47 tabs — Safari")
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.55)); ctx.fill(CGRect(x: r.minX, y: r.maxY - 30, width: r.width, height: 30))
            NSAttributedString(string: "  Finder   File   Edit   View   Go   Window   Help", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.black])
                .draw(at: CGPoint(x: r.minX + 30, y: r.maxY - 23))
        }
    }

    // MARK: nettest (two real processes over loopback UDP)

    static func nettest(role: String, port: UInt16, onlineDir: String? = nil, viaLink: Bool = false) {
        let isServer = role == "server"
        let p = FakePlatform(screens: [CGRect(x: 0, y: 0, width: isServer ? 1440 : 1512, height: isServer ? 900 : 982)],
                             mouse: isServer ? CGPoint(x: 700, y: 450) : CGPoint(x: 1400, y: 500))
        p.now = CACurrentMediaTime()
        let id = isServer ? "s0000001" : "c0000001"
        let G = Game(platform: p, id: id, name: isServer ? "Server" : "Client", color: isServer ? 1 : 0, friendOnMyRight: isServer ? false : true)
        G.log = { print("[\(role)] \($0)") }
        var counts: () -> String
        if let dir = onlineDir, viaLink {
            // One-tap link path: server mints a link, client "taps" it; the joiner's code comes back via ntfy.sh.
            let ls = LinkSession()
            ls.log = { print("[\(role)] link: \($0)") }
            let o = ls.online
            o.onMessage = { G.receive($0) }
            G.net = o
            counts = { "sent=\(o.sent) recv=\(o.received) via=\(o.via)" }
            let file = URL(fileURLWithPath: dir).appendingPathComponent("link")
            let lan = ProcessInfo.processInfo.environment["SWORDSOR_LAN_IP"]
            if isServer {
                ls.host(name: "Server", lanIP: lan) { r in
                    switch r {
                    case .failure(let e): print("[server] FAILED: \(e)"); exit(2)
                    case .success(let l): print("[server] link \(l.url)  topic \(l.topic)"); try? l.url.write(to: file, atomically: true, encoding: .utf8)
                    }
                }
            } else {
                Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { t in
                    guard let u = try? String(contentsOf: file, encoding: .utf8), let l = JoinLink.parse(u) else { return }
                    t.invalidate()
                    print("[client] tapping link from \(l.hostName)")
                    ls.join(l, myName: "Client", lanIP: lan) { e in if let e { print("[client] join error \(e)"); exit(3) } }
                }
            }
            linkKeeper = ls
        } else if let dir = onlineDir {
            // Internet path: real STUN, codes swapped through files, real hole punching through the router.
            let o = OnlineLink()
            o.useLANCandidate = ProcessInfo.processInfo.environment["SWORDSOR_NO_LAN"] == nil
            o.log = { print("[\(role)] online: \($0)") }
            o.onMessage = { G.receive($0) }
            G.net = o
            counts = { "sent=\(o.sent) recv=\(o.received) via=\(o.via)" }
            let mine = URL(fileURLWithPath: dir).appendingPathComponent(role + ".code")
            let theirs = URL(fileURLWithPath: dir).appendingPathComponent((isServer ? "client" : "server") + ".code")
            o.start(lanIP: ProcessInfo.processInfo.environment["SWORDSOR_LAN_IP"]) { r in
                switch r {
                case .failure(let e): print("[\(role)] STUN FAILED: \(e)"); exit(2)
                case .success(let code):
                    print("[\(role)] my code \(code) public=\(o.publicIP ?? "?"):\(o.publicPort) \(o.natWarning ?? "nat ok")")
                    try? code.write(to: mine, atomically: true, encoding: .utf8)
                    Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { t in
                        if let c = try? String(contentsOf: theirs, encoding: .utf8), !c.isEmpty {
                            t.invalidate()
                            if let e = o.connect(code: c) { print("[\(role)] connect error \(e)"); exit(3) }
                        }
                    }
                }
            }
        } else {
            let n = NetLink(id: id, port: isServer ? port : port + 1, bonjour: false)
            n.log = { print("[\(role)] net: \($0)") }
            n.onMessage = { G.receive($0) }
            G.net = n
            counts = { "sent=\(n.sent) recv=\(n.received)" }
            if !isServer { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { n.connect(host: "127.0.0.1", port: port) } }
        }

        let start = CACurrentMediaTime()
        var phase = 0
        var t: CGFloat = 0
        var connectedAt: Double?
        // SWORDSOR_TEST_SECS: wait that long for a far-away peer (Mac ↔ Windows CI across the internet), then fight ~15 s.
        let custom = Double(ProcessInfo.processInfo.environment["SWORDSOR_TEST_SECS"] ?? "") ?? 0
        let total = custom > 0 ? custom : (onlineDir == nil ? 12 : 16)
        Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { timer in
            p.now = CACurrentMediaTime()
            let el = p.now - start
            t += 1.0 / 120
            if connectedAt == nil && G.peer != nil { connectedAt = el; print("[\(role)] peer visible after \(String(format: "%.2f", el))s (\(G.peerName))") }
            if !isServer {
                if phase == 0, connectedAt != nil, el > (connectedAt ?? 0) + 0.5 {
                    p.mouse = CGPoint(x: 1511, y: 500); p.push = 80; phase = 1
                } else if phase == 1 && G.mode == .away {
                    phase = 2
                } else if phase == 2 {
                    if let rs = G.remote.state, rs.owner == G.myOwner {
                        let goal = CGPoint(x: rs.hx - 95, y: rs.hy - 10)
                        let d = (goal - G.virtualHand) * 0.12 + CGPoint(x: sin(t * 13) * 9, y: cos(t * 26) * 13)
                        G.mouseDelta(dx: d.x, dy: -d.y)
                    }
                    if el > max(onlineDir == nil ? 9 : 13, (connectedAt ?? 0) + 10) { phase = 3 }
                } else if phase == 3 {
                    G.mouseDelta(dx: -50, dy: 0)
                }
            }
            G.tick()
            if el > total || (custom > 0 && connectedAt != nil && el > connectedAt! + 15) {
                timer.invalidate()
                print("[\(role)] RESULT mode=\(G.mode.rawValue) captured=\(p.captured) captures=\(p.captures) releases=\(p.releases.count) stats=\(G.stats) score=\(G.myKills)-\(G.enemyKills) \(counts())")
                exit(0)
            }
        }
        RunLoop.main.run()
    }
}

extension Harness {
    static func icon(path: String) {
        let S = 1024
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: S, pixelsHigh: S, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let nctx = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = nctx
        let ctx = nctx.cgContext
        let R = Renderer()
        let bg = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)
        ctx.saveGState(); ctx.addPath(bg); ctx.clip()
        let g = CGGradient(colorsSpace: nil, colors: [CGColor(red: 0.98, green: 0.35, blue: 0.3, alpha: 1), CGColor(red: 0.45, green: 0.2, blue: 0.75, alpha: 1)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: 100, y: 924), end: CGPoint(x: 924, y: 100), options: [])
        ctx.restoreGState()
        ctx.scaleBy(x: 4.2, y: 4.2)
        let c1 = Cosmetics(); c1.pupils = [CGPoint(x: 2.5, y: 1), CGPoint(x: 2.5, y: 1)]
        let c2 = Cosmetics(); c2.pupils = [CGPoint(x: -2.5, y: 1), CGPoint(x: -2.5, y: 1)]
        // two cursors crossing blades
        R.drawFighter(ctx, hand: CGPoint(x: 70, y: 90), hilt: CGPoint(x: 70, y: 90), tip: CGPoint(x: 70, y: 90) + CGPoint(x: 0.62, y: 0.78) * 118,
                      weapon: .longsword, color: 0, name: "", hp: 100, dead: false, blocking: false, stunned: false, lunging: false, invuln: false,
                      taunt: nil, cos: c1, drawArrow: true, showHUD: false, now: 0)
        R.drawFighter(ctx, hand: CGPoint(x: 170, y: 90), hilt: CGPoint(x: 170, y: 90), tip: CGPoint(x: 170, y: 90) + CGPoint(x: -0.62, y: 0.78) * 128,
                      weapon: .baguette, color: 3, name: "", hp: 100, dead: false, blocking: false, stunned: false, lunging: false, invuln: false,
                      taunt: nil, cos: c2, drawArrow: true, showHUD: false, now: 0)
        R.drawStar(ctx, center: CGPoint(x: 120, y: 155), r: 16, color: .yellow, rot: 0.2)
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }
}

extension Harness {
    /// Asks the public STUN servers where we are and round-trips the code format.
    static func stun() {
        let o = OnlineLink()
        o.log = { print("online: \($0)") }
        o.start(lanIP: nil) { r in
            switch r {
            case .failure(let e): print("FAILED: \(e)"); exit(1)
            case .success(let code):
                let d = OnlineLink.decode(code)
                print("code: \(code)")
                print("decodes to: \(d.map { "\($0.ip):\($0.port)" } ?? "nil")  (public \(o.publicIP ?? "?"):\(o.publicPort), local port \(o.localPort))")
                print("typo caught: \(OnlineLink.decode(String(code.dropLast()) + (code.hasSuffix("0") ? "1" : "0")) == nil)")
                print("lowercase/O-for-0 ok: \(OnlineLink.decode(code.lowercased().replacingOccurrences(of: "0", with: "o")) != nil)")
                print(o.natWarning ?? "NAT: friendly (same port seen by every STUN server)")
                exit(0)
            }
        }
        RunLoop.main.run()
    }
}

final class SoundLog: SoundSink {
    var played: Set<Sfx> = []
    var onPlay: ((Sfx) -> Void)?
    var hums: [Int: Float] = [:]
    func play(_ s: Sfx, volume: Float, pan: Float) { played.insert(s); onPlay?(s) }
    func say(_ text: String, voice: String, rate: Float) {}
    func hum(_ slot: Int, level: Float, pitch: Float) { hums[slot] = max(hums[slot] ?? 0, level) }
}
