import Foundation
import CoreGraphics

// MARK: - Abstractions so the game runs headless in tests

protocol Platform: AnyObject {
    var screens: [CGRect] { get }
    var now: Double { get }
    func mouseLocation() -> CGPoint
    /// Take over the mouse: hide + freeze the real cursor, eat all clicks.
    func capture()
    /// Give the mouse back, warping the real cursor to `warpTo`.
    func release(warpTo: CGPoint)
    /// Outward push (px) accumulated against the facing edge since last call.
    func takeEdgePush(facingRight: Bool) -> CGFloat
}

protocol Link: AnyObject {
    var onMessage: ((Msg) -> Void)? { get set }
    var connected: Bool { get }
    func send(_ m: Msg)
}

enum Sfx: String, CaseIterable {
    case whoosh, clang, slash, bread, slap, boing, zap, spatula, trombone, respawn, alarm, portal, parry, fanfare, block, lunge, honk
    case swordSwing, swordHit, swordClash, swordDraw
    case saberSwing, saberHit, saberClash, saberIgnite, saberOff
    case squeak, squeakSmall
    case meatSlap, fishFlap
    case combo1, combo2, combo3, combo4, combo5, combo6, comboFull
    case death
}

protocol SoundSink: AnyObject {
    func play(_ s: Sfx, volume: Float, pan: Float)
    func say(_ text: String, voice: String, rate: Float)
    /// Continuous light-saber hum: slot 0 = my blade, 1 = theirs. level 0 = silent.
    func hum(_ slot: Int, level: Float, pitch: Float)
}
extension SoundSink { func hum(_ slot: Int, level: Float, pitch: Float) {} }

enum Mode: String { case free, duelHome, away }

struct PeerInfo {
    var id: String
    var name: String
    var screens: [CGRect]
    var color: Int
    var isBot: Bool
}

// MARK: - Remote fighter view

final class RemoteView {
    var state: FighterState?
    var lastHeard: Double = -100
    var hand = CGPoint.zero, hilt = CGPoint.zero, tip = CGPoint.zero
    var vel = CGPoint.zero, tipVel = CGPoint.zero
    var initialized = false
    var lastOwner = ""
    let cosmetics = Cosmetics()

    func receive(_ s: FighterState, now: Double) {
        let teleport = !initialized || s.owner != lastOwner || s.dead != (state?.dead ?? false)
        state = s
        lastHeard = now
        lastOwner = s.owner
        vel = CGPoint(x: s.vx, y: s.vy)
        tipVel = CGPoint(x: s.tvx, y: s.tvy)
        if teleport {
            hand = CGPoint(x: s.hx, y: s.hy); hilt = CGPoint(x: s.ix, y: s.iy); tip = CGPoint(x: s.tx, y: s.ty)
            cosmetics.trail.removeAll()
            cosmetics.lastHand = nil
            cosmetics.lastTip = nil
            cosmetics.lastAngle = nil
            initialized = true
        }
    }

    func smooth(dt: CGFloat) {
        guard let s = state else { return }
        let k = 1 - exp(-dt * 40)
        // light extrapolation keeps remote swings snappy
        let tH = CGPoint(x: s.hx, y: s.hy), tI = CGPoint(x: s.ix, y: s.iy), tT = CGPoint(x: s.tx, y: s.ty)
        hand = hand.lerp(tH, k)
        hilt = hilt.lerp(tI, k)
        tip = tip.lerp(tT, k)
        // keep blade length sane during interpolation
        let L = (tT - tI).len
        if L > 1 { tip = hilt + (tip - hilt).norm * L }
    }

    func fresh(_ now: Double) -> Bool { state != nil && now - lastHeard < 1.2 }
}

// MARK: - Game

final class Game {
    let platform: Platform
    var sound: SoundSink?
    var net: Link?
    static var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
    var onPeerApp: ((String, String) -> Void)?   // (their version, their name)
    var bot: BotLink?
    var link: Link? { bot ?? net }

    let id: String
    var name: String
    var color: Int
    var friendOnMyRight: Bool
    var sideStamp: Double = 0
    var showIdleSword = true
    var announcer = true
    var verbose = false
    var log: ((String) -> Void)?

    var mode: Mode = .free
    var peer: PeerInfo?
    let me: Fighter
    let myCos = Cosmetics()
    let remote = RemoteView()
    var readyWeapon: WeaponKind?
    let fx = Effects()

    var virtualHand = CGPoint.zero
    var pendingDelta = CGPoint.zero
    var knockVel = CGPoint.zero
    var lastKnockAt: Double = -10
    var graceUntil: Double = 0
    var enemyGoneSince: Double?
    var hitCooldownUntil: Double = 0
    var clashCooldownUntil: Double = 0
    var lastSend: Double = 0
    var lastHello: Double = -10
    var helloReceivedAt: Double = -100
    var tauntText: String?
    var tauntUntil: Double = 0
    var myKills = 0
    var enemyKills = 0
    var lastKillAt: Double = -100
    var streak = 0
    var firstBloodDone = false
    var championUntil: Double = 0
    var homeAnchor = CGPoint.zero
    var lastFrameNow: Double = 0
    var stats = (hitsDealt: 0, hitsTaken: 0, clashes: 0, crossings: 0, deaths: 0, kills: 0, parries: 0)

    init(platform: Platform, id: String, name: String, color: Int, friendOnMyRight: Bool, weapon: WeaponKind? = nil) {
        self.platform = platform
        self.id = id
        self.name = name
        self.color = color
        self.friendOnMyRight = friendOnMyRight
        let p = platform.mouseLocation()
        me = Fighter(at: p, weapon: weapon ?? WeaponKind.allCases.randomElement()!)
        me.facing = friendOnMyRight ? 1 : -1
        virtualHand = p
        homeAnchor = p
        me.floorAt = { [weak self] p in self?.floor(at: p) ?? 0 }
        lastFrameNow = platform.now
    }

    // MARK: geometry

    var myScreens: [CGRect] { platform.screens }
    static func union(_ rs: [CGRect]) -> CGRect { rs.dropFirst().reduce(rs.first ?? .zero) { $0.union($1) } }
    var myUnion: CGRect { Game.union(myScreens) }
    var peerUnion: CGRect { Game.union(peer?.screens ?? []) }
    var myOwner: String { mode == .away ? (peer?.id ?? "?") : id }
    var ownerScreens: [CGRect] { mode == .away ? (peer?.screens ?? []) : myScreens }
    var canCross: Bool { (peer.map { !$0.isBot && !$0.screens.isEmpty } ?? false) && (net?.connected ?? false) && bot == nil }

    func screens(for owner: String) -> [CGRect] { owner == id ? myScreens : (owner == peer?.id ? peer?.screens ?? [] : []) }

    func floor(at p: CGPoint) -> CGFloat {
        let scr = screens(for: myOwner)
        if let s = scr.first(where: { p.x >= $0.minX && p.x <= $0.maxX }) { return s.minY }
        return Game.union(scr).minY
    }

    static func clampToScreens(_ p: CGPoint, _ screens: [CGRect]) -> CGPoint {
        if screens.isEmpty { return p }
        var best = p, bestD = CGFloat.greatestFiniteMagnitude
        for s in screens {
            let q = CGPoint(x: clamp(p.x, s.minX, s.maxX - 1), y: clamp(p.y, s.minY + 1, s.maxY))
            let d = q.dist(p)
            if d < bestD { bestD = d; best = q }
        }
        return best
    }

    /// Vertical extent of the screens that touch the union's left/right edge.
    static func edgeSpan(_ screens: [CGRect], right: Bool) -> (lo: CGFloat, hi: CGFloat) {
        let u = union(screens)
        let edge = screens.filter { right ? abs($0.maxX - u.maxX) < 1 : abs($0.minX - u.minX) < 1 }
        let e = union(edge.isEmpty ? screens : edge)
        return (e.minY, max(e.maxY, e.minY + 1))
    }

    /// Map a point just past my facing edge into the peer's coordinate space.
    func toPeer(_ p: CGPoint) -> CGPoint {
        let m = myUnion, o = peerUnion
        let ms = Game.edgeSpan(myScreens, right: friendOnMyRight), ps = Game.edgeSpan(peer?.screens ?? [], right: !friendOnMyRight)
        let fy = clamp((p.y - ms.lo) / (ms.hi - ms.lo), 0, 1)
        let y = ps.lo + fy * (ps.hi - ps.lo)
        return friendOnMyRight ? CGPoint(x: o.minX + (p.x - m.maxX), y: y) : CGPoint(x: o.maxX - (m.minX - p.x), y: y)
    }

    func fromPeer(_ p: CGPoint) -> CGPoint {
        let m = myUnion, o = peerUnion
        let ms = Game.edgeSpan(myScreens, right: friendOnMyRight), ps = Game.edgeSpan(peer?.screens ?? [], right: !friendOnMyRight)
        let fy = clamp((p.y - ps.lo) / (ps.hi - ps.lo), 0, 1)
        let y = ms.lo + fy * (ms.hi - ms.lo)
        return friendOnMyRight ? CGPoint(x: m.maxX - (o.minX - p.x), y: y) : CGPoint(x: m.minX + (p.x - o.maxX), y: y)
    }

    func screenCenter(containing p: CGPoint, owner: String) -> CGPoint {
        let scr = screens(for: owner)
        let s = scr.first(where: { $0.insetBy(dx: -2, dy: -2).contains(p) }) ?? scr.first ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CGPoint(x: s.midX, y: s.midY)
    }

    var enemyOnMyScreen: Bool {
        guard let s = remote.state, remote.fresh(platform.now) else { return false }
        return s.owner == id
    }

    var enemySameSpace: Bool {
        guard let s = remote.state, remote.fresh(platform.now) else { return false }
        return s.owner == myOwner
    }

    var peerName: String { peer?.name ?? "Your friend" }
    var enemyColor: Int { let c = remote.state?.color ?? peer?.color ?? 1; return c == color ? (c + 1) % Palette.colors.count : c }

    // MARK: input (only used while captured)

    func mouseDelta(dx: CGFloat, dy: CGFloat) {
        guard mode != .free else { return }
        pendingDelta.x += dx
        pendingDelta.y -= dy   // NSEvent deltaY is y-down
    }

    func leftDown() {
        guard mode != .free else { return }
        let now = platform.now
        let target: CGPoint? = enemySameSpace ? remote.hand : nil
        if me.startLunge(now: now, toward: target) {
            sfx(.lunge, owner: myOwner, at: me.hand, vol: 0.7)
        }
    }

    func rightDown() {
        guard mode != .free, !me.dead else { return }
        me.blocking = true
        me.blockStart = platform.now
        sfx(.block, owner: myOwner, at: me.hand, vol: 0.35)
    }

    func rightUp() { me.blocking = false }

    func taunt() {
        guard !me.dead else { return }
        let t = Jokes.taunts.randomElement()!
        tauntText = t
        tauntUntil = platform.now + 3.2
        handleFx(FxEvent(kind: .taunt, x: me.hand.x, y: me.hand.y, owner: myOwner, text: t), fromMe: true)
        link?.send(Msg(fx: FxEvent(kind: .taunt, x: me.hand.x, y: me.hand.y, owner: myOwner, text: t)))
    }

    /// Esc / Cmd-Tab: run away.
    func flee() {
        let now = platform.now
        switch mode {
        case .free: return
        case .away:
            link?.send(Msg(fx: FxEvent(kind: .fled, owner: peer?.id ?? "", text: name)))
            comeHome(reason: "fled")
        case .duelHome:
            link?.send(Msg(fx: FxEvent(kind: .fled, owner: id, text: name)))
            graceUntil = now + 5
            releaseToFree()
            fx.text("COWARD MODE: 5s", at: me.hand + CGPoint(x: 0, y: 40), size: 26, color: .orange, life: 1.6)
        }
    }

    // MARK: transitions

    func enterDuelHome() {
        mode = .duelHome
        platform.capture()
        virtualHand = platform.mouseLocation()
        homeAnchor = virtualHand
        let c = screenCenter(containing: remote.hand, owner: id)
        fx.banner(Jokes.invasion.randomElement()!, Jokes.invasionSub.randomElement()!, color: .red, at: c, life: 2.8)
        sfx(.alarm, owner: id, at: remote.hand, vol: 0.8)
        speak("En garde!", voice: "Ralph", owner: id)
        logEvent("duel started (invaded by \(peerName))")
    }

    /// Leave practice: bot gone, mouse handed back, no "coward" penalty.
    func stopPractice() {
        guard bot != nil else { return }
        let at = screenCenter(containing: me.hand, owner: id)
        bot = nil
        remote.state = nil
        peer = nil
        myKills = 0; enemyKills = 0
        graceUntil = 0
        if mode != .free { releaseToFree() }
        fx.banner("PRACTICE OVER", ["Sir Pointsalot will remember this.", "The dummy lives to poke another day.", "Training complete. Probably."].randomElement()!,
                  color: .cyan, at: at, life: 1.6)
        logEvent("practice ended")
    }

    func releaseToFree() {
        mode = .free
        me.blocking = false
        let p = Game.clampToScreens(me.hand, myScreens)
        platform.release(warpTo: p)
        knockVel = .zero
        logEvent("released mouse at \(Int(p.x)),\(Int(p.y))")
    }

    func crossToPeer(from p: CGPoint) {
        let wasFree = mode == .free
        let q = toPeer(p)
        if wasFree {
            platform.capture()
            homeAnchor = p
        }
        let delta = q - me.hand
        me.hand += delta; me.hilt += delta; me.tip += delta
        myCos.trail.removeAll()
        myCos.lastHand = nil; myCos.lastTip = nil
        virtualHand = q
        mode = .away
        stats.crossings += 1
        sfx(.portal, owner: id, at: p, vol: 0.6)
        if platform.now - lastKnockAt < 0.6 {
            link?.send(Msg(fx: FxEvent(kind: .kicked, x: q.x, y: q.y, owner: peer?.id ?? "", text: name)))
        } else {
            link?.send(Msg(fx: FxEvent(kind: .crossed, x: q.x, y: q.y, owner: peer?.id ?? "", text: name)))
        }
        logEvent("crossed to \(peerName)'s screen at \(Int(q.x)),\(Int(q.y))")
    }

    func comeHome(reason: String) {
        let q = Game.clampToScreens(fromPeer(me.hand), myScreens)
        let delta = q - me.hand
        me.hand += delta; me.hilt += delta; me.tip += delta
        myCos.trail.removeAll()
        myCos.lastHand = nil; myCos.lastTip = nil
        virtualHand = q
        knockVel = knockVel * 0.5
        sfx(.portal, owner: id, at: q, vol: 0.6)
        if reason == "knocked" {
            fx.text("YEETED HOME", at: q + CGPoint(x: friendOnMyRight ? -120 : 120, y: 0), size: 34, color: .orange, life: 1.6)
        }
        if enemyOnMyScreen {
            mode = .duelHome
        } else {
            releaseToFree()
        }
        logEvent("came home (\(reason))")
    }

    // MARK: networking

    func sendHello() {
        let h = Hello(id: id, name: name, screens: myScreens.map { $0.asArray }, friendOnMyRight: friendOnMyRight, color: color, version: 1, app: Game.appVersion)
        var m = Msg(hello: h)
        m.swapSides = nil
        net?.send(m)
        // encode side stamp in a tiny side-channel fx so old builds ignore it
        net?.send(Msg(fx: FxEvent(kind: .hello, dmg: sideStamp, owner: id, text: friendOnMyRight ? "R" : "L")))
    }

    func setFriendSide(right: Bool, stamp: Double? = nil) {
        if friendOnMyRight != right { logEvent("friend side -> \(right ? "RIGHT" : "LEFT")") }
        friendOnMyRight = right
        sideStamp = stamp ?? Date().timeIntervalSince1970
        me.facing = right ? 1 : -1
        if mode == .away && !(peer?.isBot ?? true) { comeHome(reason: "side change") }
        sendHello()
    }

    func receive(_ m: Msg, fromBot: Bool = false) {
        if !fromBot && bot != nil { return }   // ignore network while practicing
        let now = platform.now
        if let h = m.hello {
            let isNew = peer?.id != h.id
            peer = PeerInfo(id: h.id, name: h.name, screens: h.screens.map { CGRect(array: $0) }, color: h.color, isBot: fromBot)
            helloReceivedAt = now
            if isNew {
                logEvent("peer hello: \(h.name) [\(h.id)] screens=\(h.screens.count)")
                if !fromBot { onPeerApp?(h.app ?? "1.0", h.name) }
                if !fromBot {
                    let c = screenCenter(containing: platform.mouseLocation(), owner: id)
                    fx.banner("\(h.name.uppercased()) HAS JOINED", "Push your cursor off the \(friendOnMyRight ? "right" : "left") edge to invade", color: .cyan, at: c, life: 3.2)
                    sfx(.fanfare, owner: id, at: c, vol: 0.4)
                    sendHello()
                }
            }
        }
        if let s = m.s {
            remote.receive(s, now: now)
        }
        if let h = m.hit {
            takeHit(h)
        }
        if let e = m.fx {
            if e.kind == .hello {
                // side negotiation: both machines must disagree about where the other is
                let theirRight = e.text == "R"
                if theirRight == friendOnMyRight {
                    let theirStamp = e.dmg
                    if theirStamp > sideStamp || (theirStamp == sideStamp && e.owner < id) {
                        setFriendSide(right: !theirRight, stamp: theirStamp)
                    }
                }
            } else {
                handleFx(e, fromMe: false)
            }
        }
        if m.bye == true {
            logEvent("peer said bye")
            remote.state = nil
            peer = nil
            if mode == .away { comeHome(reason: "peer quit") }
        }
    }

    // MARK: combat

    func takeHit(_ h: HitEvent) {
        let now = platform.now
        if me.dead || now < me.invulnUntil { return }
        let blocked = me.blocking
        let dmg = CGFloat(h.dmg) * (blocked ? 0.3 : 1)
        me.hp = max(0, me.hp - dmg)
        knockVel += CGPoint(x: h.kx, y: h.ky) * (blocked ? 0.45 : 1)
        lastKnockAt = now
        myCos.hurtFlash = 1
        stats.hitsTaken += 1
        var e = FxEvent(kind: .hit, x: h.x, y: h.y, dmg: Double(dmg), crit: h.crit, stab: h.stab, blocked: blocked, weapon: h.weapon, owner: h.owner)
        e.text = name
        link?.send(Msg(fx: e))
        handleFx(e, fromMe: true)
        if me.hp <= 0 { die(killerWeapon: h.weapon, at: CGPoint(x: h.x, y: h.y)) }
    }

    func die(killerWeapon: Int, at p: CGPoint) {
        let now = platform.now
        me.die(now: now)
        me.blocking = false
        enemyKills += 1
        stats.deaths += 1
        streak = 0
        let e = FxEvent(kind: .died, x: me.hand.x, y: me.hand.y, weapon: killerWeapon, owner: myOwner, text: name)
        link?.send(Msg(fx: e))
        handleFx(e, fromMe: true)
    }

    func respawn() {
        let now = platform.now
        var choices = WeaponKind.allCases.filter { $0 != me.weapon }
        choices.shuffle()
        me.weapon = choices[0]
        if mode == .away {
            // dying abroad sends you home
            let spawn = Game.clampToScreens(homeAnchor, myScreens)
            me.respawn(at: spawn, now: now)
            virtualHand = spawn
            if enemyOnMyScreen { mode = .duelHome } else { releaseToFree() }
        } else {
            let scr = myScreens.first(where: { $0.insetBy(dx: -2, dy: -2).contains(me.hand) }) ?? myScreens.first ?? .zero
            let spawn = CGPoint(x: clamp(me.hand.x, scr.minX + 80, scr.maxX - 80), y: scr.midY)
            me.respawn(at: spawn, now: now)
            virtualHand = spawn
            if mode == .free { platform.release(warpTo: spawn) }
        }
        knockVel = .zero
        sfx(.respawn, owner: myOwner, at: me.hand, vol: 0.6)
        fx.text("NOW WIELDING \(me.spec.name.uppercased())", at: me.hand + CGPoint(x: 0, y: 60), size: 22, color: .cyan, life: 1.8, up: 60)
        logEvent("respawned with \(me.spec.name)")
    }

    // MARK: fx dispatch (visuals only on the machine that owns that screen)

    func handleFx(_ e: FxEvent, fromMe: Bool) {
        let now = platform.now
        let local = e.owner == id
        let p = CGPoint(x: e.x, y: e.y)
        let vol: Float = local ? 1 : 0.3
        switch e.kind {
        case .hit:
            if !fromMe { stats.hitsDealt += 1 }
            let wk = WeaponKind(rawValue: e.weapon) ?? .longsword
            if e.blocked {
                sfx(clashSound(wk, fromMe ? me.weapon : remoteWeapon), owner: e.owner, at: p, vol: vol)
            } else {
                sfx(hitSound(wk), owner: e.owner, at: p, vol: vol)
            }
            if fromMe && !e.blocked && e.dmg >= 12 { speakOuch() }
            countCombo(e, fromMe: fromMe, at: p, now: now)
            guard local else { break }
            let dir = CGPoint(x: rnd(-1, 1), y: 1).norm
            if e.blocked {
                fx.sparks(at: p, count: 22, speed: 700, color: .white)
                fx.text("BLOCKED", at: p + CGPoint(x: 0, y: 30), size: 26, color: .cyan, life: 0.9)
                fx.ring(at: p, r0: 10, r1: 60, color: .cyan, life: 0.3)
                break
            }
            let big = e.crit || e.dmg >= 18
            fx.pixels(at: p, dir: dir, count: big ? 46 : 22, base: RGB.palette(fromMe ? color : enemyColor))
            fx.sparks(at: p, count: big ? 26 : 12, speed: 800, color: .yellow)
            switch wk {
            case .baguette: fx.crumbs(at: p, count: 26)
            case .trout: fx.bubbles(at: p, count: 18)
            case .plasma: fx.sparks(at: p, count: 30, speed: 1200, color: .cyan)
            case .noodle: fx.ring(at: p, r0: 20, r1: 110, color: .yellow, life: 0.45, width: 7)
            case .spatula: fx.stars(at: p, count: 8)
            default: break
            }
            fx.ring(at: p, r0: 8, r1: big ? 90 : 55, color: .white, life: 0.28)
            fx.text("-\(Int(e.dmg.rounded()))", at: p + CGPoint(x: rnd(-20, 20), y: 22), size: big ? 46 : 32, color: big ? .red : .white, life: 1.0)
            let spec = WeaponSpec.of(wk)
            let word: String
            if e.crit { word = Jokes.critWords.randomElement()! }
            else if e.stab { word = Jokes.stabWords.randomElement()! }
            else if Bool.random() { word = spec.verbs.randomElement()! }
            else { word = Jokes.hitWords.randomElement()! }
            let crowd = fx.texts.filter { $0.p.dist(p) < 160 }.count
            if crowd < 2 || e.crit { fx.text(word, at: p + CGPoint(x: rnd(-40, 40), y: 70), size: e.crit ? 40 : 28, color: e.crit ? .orange : .yellow, life: 1.3, up: 160) }
            fx.shake = max(fx.shake, big ? 16 : 7)
            fx.flash = big ? 0.5 : 0.25
            fx.flashAt = p
        case .parried:
            stats.parries += 1
            sfx(.parry, owner: e.owner, at: p, vol: vol)
            guard local else { break }
            fx.sparks(at: p, count: 40, speed: 1000, color: .white)
            fx.ring(at: p, r0: 10, r1: 130, color: .cyan, life: 0.4, width: 6)
            fx.text(Jokes.parryWords.randomElement()!, at: p + CGPoint(x: 0, y: 50), size: 40, color: .cyan, life: 1.3)
            fx.shake = max(fx.shake, 10)
            speak("Denied!", voice: "Ralph", owner: e.owner)
        case .died:
            let wk = WeaponKind(rawValue: e.weapon) ?? .longsword
            let spec = WeaponSpec.of(wk)
            let victim = fromMe ? name : (e.text.isEmpty ? peerName : e.text)
            let killer = fromMe ? peerName : name
            let deathLine: String = { let l = "\(victim) \(spec.killLines.randomElement()!)"; return ".!?".contains(l.last!) ? l : l + "." }()
            fx.addFeed(KillFeedEntry(killer: killer, killerColor: fromMe ? enemyColor : color, weapon: spec.name.lowercased(),
                                     line: deathLine, iDied: fromMe, time: now))
            if !fromMe {
                myKills += 1
                stats.kills += 1
                streak = (now - lastKillAt < 12) ? streak + 1 : 1
                lastKillAt = now
            }
            sfx(.death, owner: e.owner, at: p, vol: local ? 0.9 : 0.5)   // ack / chicken scream / hee-hee (Sounds/death-*.wav)
            if local {
                fx.confetti(at: p, count: 70)
                fx.pixels(at: p, dir: CGPoint(x: 0, y: 1), count: 60, base: .white)
                fx.shake = 24
                fx.flash = 0.7
                fx.flashAt = p
            }
            // announcer lines go to whoever's screen it happened on
            if !firstBloodDone {
                firstBloodDone = true
                announce("First blood!", owner: e.owner, at: p)
            } else if !fromMe && streak >= 3 {
                announce(["Cursor-cide!", "Unstoppable!", "Somebody stop them!"].randomElement()!, owner: e.owner, at: p)
            } else if !fromMe && streak == 2 {
                announce("Double click!", owner: e.owner, at: p)
            } else {
                speak(fromMe ? "Your cursor has died." : "\(victim) has been uninstalled.", voice: "Bad News", owner: e.owner)
            }
            checkChampion(at: p, owner: e.owner)
        case .taunt:
            if !fromMe {
                // their taunt shows via state; speak it if it's happening here
                speak(e.text, voice: tauntVoice(for: enemyColor), owner: e.owner, rate: 0.52)
            } else {
                speak(e.text, voice: tauntVoice(for: color), owner: e.owner, rate: 0.52)
            }
            sfx(.honk, owner: e.owner, at: p, vol: vol * 0.5)
        case .fled:
            guard !fromMe else { break }
            let c = screenCenter(containing: platform.mouseLocation(), owner: id)
            fx.banner("\(e.text.uppercased()) \(Jokes.fleeLines.randomElement()!.uppercased())", "+0 points for bravery", color: .orange, at: c, life: 2.6)
            speak("Coward!", voice: "Ralph", owner: id)
        case .crossed:
            sfx(.portal, owner: id, at: p, vol: 0.6)
        case .kicked:
            guard !fromMe else { break }
            let c = screenCenter(containing: p, owner: id)
            fx.banner("\(e.text.uppercased()) GOT KNOCKED ONTO YOUR MAC", "they did not consent to this", color: .orange, at: c, life: 2.2)
        case .hello:
            break
        }
    }

    func checkChampion(at p: CGPoint, owner: String) {
        let winTo = 5
        guard myKills >= winTo || enemyKills >= winTo else { return }
        let iWon = myKills >= winTo
        let winner = iWon ? name : peerName
        let c = screenCenter(containing: owner == id ? p : platform.mouseLocation(), owner: id)
        fx.banner("\(winner.uppercased()) IS CHAMPION OF THE DESKTOP", "\(myKills) – \(enemyKills) • scores reset", color: .yellow, at: c, life: 4.5)
        fx.confetti(at: CGPoint(x: c.x, y: c.y - 300), count: 220, spread: 2.5)
        sfx(.fanfare, owner: id, at: c, vol: 1)
        speak(iWon ? "Flawless click-tory" : "You have been defeated. Please restart your computer.", voice: iWon ? "Good News" : "Bad News", owner: id)
        championUntil = platform.now + 4.5
        myKills = 0
        enemyKills = 0
        firstBloodDone = false
    }

    func hitSound(_ w: WeaponKind) -> Sfx {
        switch w {
        case .longsword: return .swordHit
        case .baguette: return .bread
        case .trout: return .meatSlap
        case .noodle: return .squeak
        case .plasma: return .saberHit
        case .spatula: return .spatula
        }
    }

    // MARK: combos — land hits in a row (each within comboWindow, none blocked, without getting hit).
    // Hits 1-6 climb the combo jingle; hit 7 is a FULL COMBO (double damage) and the count starts over.

    static let comboWindow: Double = 2.5
    static let comboLength = 7
    var myCombo = 0, myComboAt = 0.0
    var theirCombo = 0, theirComboAt = 0.0
    var fullCombos = 0
    /// The next hit I land finishes a full combo.
    var fullComboReady: Bool { myCombo == Game.comboLength - 1 && platform.now - myComboAt < Game.comboWindow }

    func countCombo(_ e: FxEvent, fromMe: Bool, at p: CGPoint, now: Double) {
        if fromMe {   // I got hit (or blocked it)
            if e.blocked { theirCombo = 0; return }
            myCombo = 0
            theirCombo = now - theirComboAt > Game.comboWindow ? 1 : theirCombo + 1
            theirComboAt = now
            comboStep(theirCombo, mine: false, e: e, at: p)
            if theirCombo >= Game.comboLength { theirCombo = 0 }
        } else {      // I landed it
            if e.blocked { myCombo = 0; return }
            theirCombo = 0
            myCombo = now - myComboAt > Game.comboWindow ? 1 : myCombo + 1
            myComboAt = now
            comboStep(myCombo, mine: true, e: e, at: p)
            if myCombo >= Game.comboLength { myCombo = 0; fullCombos += 1 }
        }
    }

    func comboStep(_ n: Int, mine: Bool, e: FxEvent, at p: CGPoint) {
        let full = n >= Game.comboLength
        let steps: [Sfx] = [.combo1, .combo2, .combo3, .combo4, .combo5, .combo6]
        let s: Sfx = full ? .comboFull : steps[min(n, 6) - 1]
        sfx(s, owner: e.owner, at: p, vol: full ? 1 : (mine ? 0.85 : 0.6))
        if full { logEvent(mine ? "FULL COMBO!" : "got full-comboed") }
        guard e.owner == id else { return }   // visuals only on the screen it happened on
        let who = mine ? RGB.palette(color) : RGB.palette(enemyColor)
        fx.texts.removeAll { $0.text.hasSuffix("HIT COMBO") }   // one counter at a time
        if full {
            let c = screenCenter(containing: p, owner: id)
            fx.banner("FULL COMBO!", mine ? "\(Game.comboLength) hits. Double damage." : "\(remote.state?.name ?? peerName) is cooking you", color: .orange, at: c, life: 2.2)
            fx.confetti(at: p, count: 90)
            fx.ring(at: p, r0: 20, r1: 260, color: .orange, life: 0.6, width: 10)
            fx.shake = max(fx.shake, 22)
        } else if n >= 2 {
            fx.text("\(n) HIT COMBO", at: p + CGPoint(x: 0, y: 150), size: 20 + CGFloat(n) * 4, color: n >= 5 ? .orange : who, life: 1.2, up: 60)
        }
    }

    func swingSound(_ w: WeaponKind) -> Sfx {
        switch w {
        case .longsword: return .swordSwing
        case .plasma: return .saberSwing
        case .noodle: return .squeakSmall
        case .trout: return .fishFlap
        default: return .whoosh
        }
    }

    /// Blade meets blade (or a block). The silliest weapon involved wins.
    func clashSound(_ a: WeaponKind, _ b: WeaponKind) -> Sfx {
        let both = [a, b]
        if both.contains(.noodle) { return .squeak }
        if both.contains(.trout) { return .meatSlap }
        if both.contains(.plasma) { return .saberClash }
        if both.contains(.baguette) { return .bread }
        if both.allSatisfy({ $0 == .longsword || $0 == .spatula }) { return .swordClash }
        return .clang
    }

    var remoteWeapon: WeaponKind { WeaponKind(rawValue: remote.state?.weapon ?? 0) ?? .longsword }

    func tauntVoice(for c: Int) -> String { ["Fred", "Junior", "Zarvox", "Albert", "Trinoids", "Whisper"][c % 6] }

    func announce(_ s: String, owner: String, at p: CGPoint) {
        if owner == id {
            let c = screenCenter(containing: p, owner: id)
            fx.banner(s.uppercased(), "", color: .red, at: c, life: 1.8)
        }
        speak(s, voice: "Ralph", owner: owner)
    }

    var lastOuch: Double = 0
    func speakOuch() {
        let now = platform.now
        guard now - lastOuch > 2.5 else { return }
        lastOuch = now
        speak(["Ow!", "Ouch!", "Hey!", "Rude!", "My pixels!", "Not the face!"].randomElement()!, voice: tauntVoice(for: color), owner: myOwner, rate: 0.6)
    }

    func speak(_ s: String, voice: String, owner: String, rate: Float = 0.5) {
        guard announcer, owner == id else { return }
        sound?.say(s, voice: voice, rate: rate)
    }

    func sfx(_ s: Sfx, owner: String, at p: CGPoint, vol: Float) {
        guard let sound else { return }
        let u = owner == id ? myUnion : peerUnion
        var pan = Float((p.x - u.midX) / max(u.width / 2, 1))
        if owner != id { pan = friendOnMyRight ? 0.9 : -0.9 }
        sound.play(s, volume: vol, pan: clamp(pan, -1, 1))
    }

    func logEvent(_ s: String) { log?(s) }

    // MARK: - frame

    func tick() {
        let now = platform.now
        let dt = CGFloat(clamp(now - lastFrameNow, 1.0 / 400, 1.0 / 20))
        lastFrameNow = now

        bot?.tick(dt: dt, now: now)
        if net != nil, now - lastHello > 1.0 { lastHello = now; sendHello() }
        if let p = peer, !p.isBot, now - helloReceivedAt > 6, !(net?.connected ?? false) {
            logEvent("peer timed out")
            peer = nil
        }

        // --- where does the hand want to be?
        var target: CGPoint
        var startHand = me.hand
        if me.dead {
            target = me.hand
            pendingDelta = .zero
        } else if mode == .free {
            target = platform.mouseLocation()
            let push = platform.takeEdgePush(facingRight: friendOnMyRight)
            let u = myUnion
            let atEdge = friendOnMyRight ? target.x >= u.maxX - 3 : target.x <= u.minX + 3
            if canCross && push > 28 && atEdge && !enemyOnMyScreen {
                crossToPeer(from: target)
                target = virtualHand
                startHand = me.hand
            }
        } else {
            target = virtualHand + pendingDelta
            pendingDelta = .zero
            target += knockVel * dt
            knockVel = knockVel * exp(-7.5 * dt)
            if knockVel.len < 5 { knockVel = .zero }

            if mode == .duelHome {
                let u = myUnion
                let pastEdge = friendOnMyRight ? target.x > u.maxX + 2 : target.x < u.minX - 2
                if pastEdge && canCross {
                    // only cross where a screen actually touches the facing edge
                    let edgeX = friendOnMyRight ? u.maxX : u.minX
                    if myScreens.contains(where: { (friendOnMyRight ? $0.maxX : $0.minX) == edgeX && target.y >= $0.minY && target.y <= $0.maxY }) {
                        crossToPeer(from: target)
                        target = virtualHand
                        startHand = me.hand
                    }
                }
                if mode == .duelHome { target = Game.clampToScreens(target, myScreens) }
            } else if mode == .away {
                let o = peerUnion
                let back = friendOnMyRight ? target.x < o.minX - 2 : target.x > o.maxX + 2
                if back {
                    me.hand = target
                    comeHome(reason: now - lastKnockAt < 0.6 ? "knocked" : "walked")
                    target = virtualHand
                    startHand = me.hand
                } else {
                    target = Game.clampToScreens(target, peer?.screens ?? [])
                }
            }
            virtualHand = target
        }

        // --- simulate
        remote.smooth(dt: dt)
        let enemyHand: CGPoint? = enemySameSpace && !(remote.state?.dead ?? true) ? remote.hand : nil
        let n = max(1, Int(ceil(dt / (1.0 / 240))))
        let sdt = dt / CGFloat(n)
        for i in 1...n {
            let h = me.dead ? me.hand : startHand.lerp(target, CGFloat(i) / CGFloat(n))
            me.step(dt: sdt, newHand: h, enemy: enemyHand, now: now)
            if enemySameSpace { combatStep(now: now) }
        }

        // --- mode transitions driven by the enemy's location
        switch mode {
        case .free:
            if enemyOnMyScreen && now > graceUntil && !me.dead { enterDuelHome() }
        case .duelHome:
            if enemyOnMyScreen { enemyGoneSince = nil }
            else {
                if enemyGoneSince == nil { enemyGoneSince = now }
                if now - (enemyGoneSince ?? now) > 0.35 && !me.dead {
                    enemyGoneSince = nil
                    releaseToFree()
                }
            }
        case .away:
            if !(net?.connected ?? false) || peer == nil {
                comeHome(reason: "connection lost")
            }
        }

        if me.dead && now - me.deathTime > 3.3 { respawn() }
        if tauntUntil < now { tauntText = nil }

        // --- broadcast
        if now - lastSend > 1.0 / 90 {
            lastSend = now
            link?.send(Msg(s: makeState(now: now)))
        }

        // --- cosmetics
        myCos.update(hand: me.hand, hilt: me.hilt, tip: me.tip, dt: dt, now: now, dead: me.dead)
        if remote.fresh(now) {
            remote.cosmetics.update(hand: remote.hand, hilt: remote.hilt, tip: remote.tip, dt: dt, now: now, dead: remote.state?.dead ?? false)
        }
        if myCos.tipSpeed > 1900 && now - myCos.swingWhooshAt > 0.28 && mode != .free && !me.dead {
            myCos.swingWhooshAt = now
            let sw = swingSound(me.weapon)
            let base: Float = sw == .squeakSmall ? 0.35 : (sw == .saberSwing ? 0.8 : 0.7)
            sfx(sw, owner: myOwner, at: me.tip, vol: min(1, Float(myCos.tipSpeed / 4000)) * (myOwner == id ? base : base * 0.35))
        }
        weaponAudio(now: now)
        fx.update(dt: dt, now: now)
    }

    /// Saber hum (mine and theirs) and the "weapon out" moments: sword unsheathes, saber ignites.
    func weaponAudio(now: Double) {
        let fighting = mode != .free && !me.dead
        let ready: WeaponKind? = fighting ? me.weapon : nil
        if ready != readyWeapon {
            if let w = ready {
                if w == .longsword { sfx(.swordDraw, owner: myOwner, at: me.hand, vol: 0.55) }
                if w == .plasma { sfx(.saberIgnite, owner: myOwner, at: me.hand, vol: 0.75) }
            } else if readyWeapon == .plasma {
                sfx(.saberOff, owner: myOwner, at: me.hand, vol: 0.5)
            }
            readyWeapon = ready
        }
        guard let sound else { return }
        let mineOn = ready == .plasma
        let sp = Float(myCos.tipSpeed)
        sound.hum(0, level: mineOn ? 0.16 + min(0.5, sp / 6000) : 0, pitch: 1 + min(0.22, sp / 14000))
        let theirsOn = remote.fresh(now) && remoteWeapon == .plasma && !(remote.state?.dead ?? true) && enemyOnMyScreen
        let tsp = Float(remote.cosmetics.tipSpeed)
        sound.hum(1, level: theirsOn ? 0.08 + min(0.3, tsp / 8000) : 0, pitch: 0.96 + min(0.2, tsp / 14000))
    }

    func combatStep(now: Double) {
        guard let rs = remote.state, !rs.dead else { return }
        // my blade vs their cursor
        if now > hitCooldownUntil && !rs.invuln {
            if let h = Combat.testHit(me, victimHand: remote.hand, victimVel: remote.vel, now: now) {
                hitCooldownUntil = now + 0.32
                let finisher = fullComboReady   // 7th hit in a row hits twice as hard
                let ev = HitEvent(dmg: Double(h.dmg) * (finisher ? 2 : 1), crit: h.crit || finisher, stab: h.stab, x: h.point.x, y: h.point.y,
                                  kx: h.knock.x, ky: h.knock.y, weapon: me.weapon.rawValue, owner: myOwner)
                link?.send(Msg(hit: ev))
                logEvent("HIT \(rs.name) for \(h.dmg)\(h.crit ? " CRIT" : "")\(h.stab ? " STAB" : "") rel=\(Int(h.rel))")
            }
        }
        // blade vs blade
        if now > clashCooldownUntil {
            if let c = Combat.testClash(me, otherHilt: remote.hilt, otherTip: remote.tip, otherTipVel: remote.tipVel, now: now) {
                clashCooldownUntil = now + 0.13
                me.bounce(me.tipVel, normal: c.normal, push: min(900, c.rel * 0.5))
                stats.clashes += 1
                let mine = myOwner == id
                let w = me.weapon
                sfx(clashSound(w, WeaponKind(rawValue: rs.weapon) ?? .longsword),
                    owner: myOwner, at: c.point, vol: mine ? min(1, Float(c.rel / 2500) + 0.3) : 0.25)
                if mine {
                    fx.sparks(at: c.point, count: 18 + Int(min(30, c.rel / 100)), speed: 600 + min(900, c.rel * 0.3),
                              color: w == .plasma ? .cyan : .yellow)
                    fx.ring(at: c.point, r0: 4, r1: 34, color: .white, life: 0.18, width: 3)
                    if c.rel > 2200 && !fx.texts.contains(where: { $0.p.dist(c.point) < 200 }) { fx.text(Jokes.clashWords.randomElement()!, at: c.point + CGPoint(x: 0, y: 30), size: 22, color: .white, life: 0.6, up: 120) }
                    fx.shake = max(fx.shake, 3)
                }
                // got parried?
                if rs.blocking && rs.blockAge < 0.28 && me.tipVel.len > 300 {
                    me.stunUntil = now + 0.95
                    let e = FxEvent(kind: .parried, x: c.point.x, y: c.point.y, owner: myOwner, text: rs.name)
                    link?.send(Msg(fx: e))
                    handleFx(e, fromMe: true)
                    logEvent("got PARRIED by \(rs.name)")
                }
            }
        }
    }

    func makeState(now: Double) -> FighterState {
        FighterState(owner: myOwner, hx: me.hand.x, hy: me.hand.y, ix: me.hilt.x, iy: me.hilt.y, tx: me.tip.x, ty: me.tip.y,
                     vx: me.handVel.x, vy: me.handVel.y, tvx: me.tipVel.x, tvy: me.tipVel.y,
                     hp: Double(me.hp), weapon: me.weapon.rawValue, dead: me.dead, blocking: me.blocking,
                     blockAge: me.blocking ? now - me.blockStart : 99, lunging: me.lunging(now), stunned: me.stunned(now),
                     invuln: now < me.invulnUntil, taunt: tauntText, name: name, color: color)
    }

    /// Does this screen need a full repaint this frame (fight, effects, enemy nearby)?
    func needsFullRedraw(on screen: CGRect) -> Bool {
        if mode != .free || enemyOnMyScreen || fx.isBusy || me.dead { return true }
        if let rs = remote.state, remote.fresh(platform.now), rs.owner == peer?.id {
            // enemy lurking near our shared edge animates the edge glow
            let o = peerUnion
            let dist = friendOnMyRight ? CGFloat(rs.hx) - o.minX : o.maxX - CGFloat(rs.hx)
            if dist < 420 { return true }
        }
        if tauntText != nil { return true }
        return false
    }

    /// Bounding box of my idle cursor-and-weapon on this screen (nil if hidden/off-screen).
    func fighterBounds(on screen: CGRect) -> CGRect? {
        guard showIdleSword, myOwner == id else { return nil }
        var r = CGRect(origin: me.hand, size: .zero)
        for p in [me.hilt, me.tip] { r = r.union(CGRect(origin: p, size: .zero)) }
        for t in myCos.trail { r = r.union(CGRect(origin: t.tip, size: .zero)).union(CGRect(origin: t.hilt, size: .zero)) }
        r = r.insetBy(dx: -48, dy: -48)
        // round to whole points so a resting sword produces an identical rect (no repaint)
        r = CGRect(x: (r.minX / 2).rounded(.down) * 2, y: (r.minY / 2).rounded(.down) * 2, width: (r.width / 2).rounded(.up) * 2, height: (r.height / 2).rounded(.up) * 2)
        guard r.intersects(screen) else { return nil }
        return r
    }
}
