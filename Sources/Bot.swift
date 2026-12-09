import Foundation
import CoreGraphics

/// "Sir Pointsalot": an in-process opponent that speaks the same wire protocol as a
/// real friend, so practice mode exercises the exact same game code paths.
final class BotLink: Link {
    var onMessage: ((Msg) -> Void)?
    var connected: Bool { true }

    let ownerId: String
    let screens: () -> [CGRect]
    let fromRight: Bool
    let f: Fighter
    var player: FighterState?
    var name = "Sir Pointsalot"
    let color = 1
    var difficulty: CGFloat = 1

    enum Plan { case enter, approach, windup, swing, retreat, block, idle }
    var plan: Plan = .enter
    var planUntil: Double = 0
    var goal = CGPoint.zero
    var swingFrom = CGPoint.zero
    var swingTo = CGPoint.zero
    var vel = CGPoint.zero
    var hitCooldown: Double = 0
    var clashCooldown: Double = 0
    var lastHello: Double = -10
    var lastTaunt: Double = 0
    var started = false
    var orbitSign: CGFloat = 1

    init(ownerId: String, fromRight: Bool, screens: @escaping () -> [CGRect]) {
        self.ownerId = ownerId
        self.fromRight = fromRight
        self.screens = screens
        let u = Game.union(screens())
        let start = CGPoint(x: fromRight ? u.maxX + 140 : u.minX - 140, y: u.midY)
        f = Fighter(at: start, weapon: WeaponKind.allCases.randomElement()!)
        f.facing = fromRight ? -1 : 1
        f.floorAt = { p in
            let scr = screens()
            return scr.first(where: { p.x >= $0.minX && p.x <= $0.maxX })?.minY ?? Game.union(scr).minY
        }
    }

    // Messages the player sends to "the bot's machine".
    func send(_ m: Msg) {
        if let s = m.s { player = s }
        if let h = m.hit { takeHit(h) }
        if let e = m.fx, e.kind == .taunt, Double.random(in: 0...1) < 0.6 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.taunt() }
        }
    }

    private func emit(_ m: Msg) { onMessage?(m) }

    func taunt() {
        let lines = ["Thou art but a trackpad.", "I have slain a thousand screensavers.", "Have at thee, peasant pointer!",
                     "My lord, your cursor is showing.", "Hah! A palpable click!", "I was trained by Clip... a paperclip."]
        let t = lines.randomElement()!
        tauntText = t
        tauntUntil = now + 3
        emit(Msg(fx: FxEvent(kind: .taunt, x: f.hand.x, y: f.hand.y, owner: ownerId, text: t)))
    }

    var tauntText: String?
    var tauntUntil: Double = 0
    var now: Double = 0

    func takeHit(_ h: HitEvent) {
        if f.dead || now < f.invulnUntil { return }
        let blocked = f.blocking
        let dmg = CGFloat(h.dmg) * (blocked ? 0.3 : 1)
        f.hp = max(0, f.hp - dmg)
        vel += CGPoint(x: h.kx, y: h.ky) * (blocked ? 0.45 : 1)
        var e = FxEvent(kind: .hit, x: h.x, y: h.y, dmg: Double(dmg), crit: h.crit, stab: h.stab, blocked: blocked, weapon: h.weapon, owner: ownerId)
        e.text = name
        emit(Msg(fx: e))
        if f.hp <= 0 {
            f.die(now: now)
            emit(Msg(fx: FxEvent(kind: .died, x: f.hand.x, y: f.hand.y, weapon: h.weapon, owner: ownerId, text: name)))
        } else if !blocked && Double.random(in: 0...1) < 0.35 {
            plan = .retreat; planUntil = now + 0.35
        }
    }

    func tick(dt: CGFloat, now: Double) {
        self.now = now
        if now - lastHello > 1 {
            lastHello = now
            emit(Msg(hello: Hello(id: "bot", name: name, screens: [], friendOnMyRight: !fromRight, color: color, version: 1)))
        }
        let scr = screens()
        let u = Game.union(scr)
        let P = player.map { CGPoint(x: $0.hx, y: $0.hy) } ?? CGPoint(x: u.midX, y: u.midY)
        let playerHere = player.map { $0.owner == ownerId && !$0.dead } ?? false

        if f.dead {
            if now - f.deathTime > 3.3 {
                var ws = WeaponKind.allCases.filter { $0 != f.weapon }; ws.shuffle()
                f.weapon = ws[0]
                let start = CGPoint(x: fromRight ? u.maxX + 140 : u.minX - 140, y: rnd(u.minY + 200, u.maxY - 200))
                f.respawn(at: start, now: now)
                f.invulnUntil = 0
                plan = .enter
            } else {
                f.step(dt: dt, newHand: f.hand, enemy: nil, now: now)
                sendState()
                return
            }
        }

        let L = f.spec.length
        let toP = P - f.hand
        let d = toP.len
        let pTip = player.map { CGPoint(x: $0.tx, y: $0.ty) } ?? P
        let pTipVel = player.map { CGPoint(x: $0.tvx, y: $0.tvy) } ?? .zero
        var maxSpeed: CGFloat = 900 * difficulty

        if now > planUntil || plan == .enter {
            switch plan {
            case .enter:
                goal = CGPoint(x: fromRight ? u.maxX - 260 : u.minX + 260, y: clamp(P.y, u.minY + 150, u.maxY - 150))
                if f.hand.dist(goal) < 40 || (f.hand.x < u.maxX - 100 && f.hand.x > u.minX + 100) {
                    plan = .approach; planUntil = now + 0.6
                    if !started { started = true; taunt() }
                }
            case .approach, .retreat, .idle, .block:
                f.blocking = false
                if !playerHere { plan = .idle; planUntil = now + 0.5; break }
                let r = Double.random(in: 0...1)
                if d < L * 1.5 && r < 0.62 {
                    plan = .windup; planUntil = now + Double(rnd(0.10, 0.2))
                    orbitSign = Bool.random() ? 1 : -1
                    let side = toP.norm.perp * orbitSign
                    swingFrom = P - toP.norm * (L * 0.75) + side * (L * 0.85)
                    swingTo = P + toP.norm * (L * 0.25) - side * (L * 0.9)
                } else if d < L * 1.35 && r < 0.75 {
                    _ = f.startLunge(now: now, toward: P)
                    plan = .retreat; planUntil = now + 0.35
                } else {
                    plan = .approach; planUntil = now + Double(rnd(0.25, 0.6))
                }
            case .windup:
                plan = .swing; planUntil = now + 0.16
            case .swing:
                plan = .retreat; planUntil = now + Double(rnd(0.2, 0.45))
            }
            if now - lastTaunt > 14 && Double.random(in: 0...1) < 0.02 { lastTaunt = now; taunt() }
        }

        // react to incoming fast swings by blocking sometimes
        if plan != .swing && plan != .block && playerHere && pTipVel.len > 1800 && pTip.dist(f.hand) < L * 1.1 && Double.random(in: 0...1) < 0.04 * Double(difficulty) {
            plan = .block; planUntil = now + 0.45
            f.blocking = true; f.blockStart = now
        }

        switch plan {
        case .enter:
            maxSpeed = 700
        case .approach:
            let side = toP.norm.perp * orbitSign
            // approach from whichever side has more room so fights drift toward the middle
            let fromSide: CGFloat = P.x > u.midX ? -1 : 1
            let approachDir = (toP.norm * -1).lerp(CGPoint(x: fromSide, y: 0), 0.5).norm
            goal = P + approachDir * (L * 1.05) + side * 40 + CGPoint(x: 0, y: 30)
        case .windup:
            goal = swingFrom; maxSpeed = 1400
        case .swing:
            goal = swingTo; maxSpeed = 3400 * difficulty
        case .retreat:
            let away = P - toP.norm * (L * 1.7)
            goal = away.lerp(CGPoint(x: u.midX, y: u.midY), 0.35); maxSpeed = 1000
        case .block:
            goal = P - toP.norm * (L * 0.9)
        case .idle:
            goal = CGPoint(x: fromRight ? u.maxX - 300 : u.minX + 300, y: u.midY + sin(CGFloat(now)) * 120)
        }

        // steer
        let want = goal - f.hand
        var desired = want.norm * min(maxSpeed, want.len * 9)
        desired += CGPoint(x: sin(CGFloat(now) * 7) * 30, y: cos(CGFloat(now) * 5) * 30)
        let k: CGFloat = plan == .swing ? 30 : 12
        vel = vel + (desired - vel) * min(1, k * dt)
        var next = f.hand + vel * dt
        if plan != .enter { next = Game.clampToScreens(next, scr) }

        let n = max(1, Int(ceil(dt / (1.0 / 240))))
        let start = f.hand
        for i in 1...n {
            f.step(dt: dt / CGFloat(n), newHand: start.lerp(next, CGFloat(i) / CGFloat(n)), enemy: P, now: now)
            if playerHere, let ps = player { combat(ps, now: now) }
        }
        if tauntUntil < now { tauntText = nil }
        sendState()
    }

    func combat(_ ps: FighterState, now: Double) {
        if now > hitCooldown && !ps.invuln {
            if let h = Combat.testHit(f, victimHand: CGPoint(x: ps.hx, y: ps.hy), victimVel: CGPoint(x: ps.vx, y: ps.vy), now: now) {
                hitCooldown = now + 0.45
                let scaled = h.dmg * 0.8 * difficulty
                emit(Msg(hit: HitEvent(dmg: Double(scaled), crit: h.crit, stab: h.stab, x: h.point.x, y: h.point.y,
                                       kx: h.knock.x, ky: h.knock.y, weapon: f.weapon.rawValue, owner: ownerId)))
            }
        }
        if now > clashCooldown {
            if let c = Combat.testClash(f, otherHilt: CGPoint(x: ps.ix, y: ps.iy), otherTip: CGPoint(x: ps.tx, y: ps.ty),
                                        otherTipVel: CGPoint(x: ps.tvx, y: ps.tvy), now: now) {
                clashCooldown = now + 0.13
                f.bounce(f.tipVel, normal: c.normal, push: min(900, c.rel * 0.5))
                if ps.blocking && ps.blockAge < 0.28 && f.tipVel.len > 300 {
                    f.stunUntil = now + 0.95
                    plan = .retreat; planUntil = now + 0.95
                    emit(Msg(fx: FxEvent(kind: .parried, x: c.point.x, y: c.point.y, owner: ownerId, text: "you")))
                }
            }
        }
    }

    func sendState() {
        emit(Msg(s: FighterState(owner: ownerId, hx: f.hand.x, hy: f.hand.y, ix: f.hilt.x, iy: f.hilt.y, tx: f.tip.x, ty: f.tip.y,
                                 vx: f.handVel.x, vy: f.handVel.y, tvx: f.tipVel.x, tvy: f.tipVel.y,
                                 hp: Double(f.hp), weapon: f.weapon.rawValue, dead: f.dead, blocking: f.blocking,
                                 blockAge: f.blocking ? now - f.blockStart : 99, lunging: f.lunging(now), stunned: f.stunned(now),
                                 invuln: now < f.invulnUntil, taunt: tauntText, name: name, color: color)))
    }
}
