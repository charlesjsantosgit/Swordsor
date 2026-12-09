import Foundation
import CoreGraphics

// MARK: - Vector math

extension CGPoint {
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: CGPoint, s: CGFloat) -> CGPoint { CGPoint(x: a.x * s, y: a.y * s) }
    static func / (a: CGPoint, s: CGFloat) -> CGPoint { CGPoint(x: a.x / s, y: a.y / s) }
    static func += (a: inout CGPoint, b: CGPoint) { a = a + b }
    static func -= (a: inout CGPoint, b: CGPoint) { a = a - b }
    var len: CGFloat { (x * x + y * y).squareRoot() }
    var norm: CGPoint { let l = len; return l > 1e-6 ? self / l : CGPoint(x: 0, y: 1) }
    var perp: CGPoint { CGPoint(x: -y, y: x) }
    func dot(_ o: CGPoint) -> CGFloat { x * o.x + y * o.y }
    func cross(_ o: CGPoint) -> CGFloat { x * o.y - y * o.x }
    func dist(_ o: CGPoint) -> CGFloat { (self - o).len }
    func lerp(_ o: CGPoint, _ t: CGFloat) -> CGPoint { self + (o - self) * t }
    var angle: CGFloat { atan2(y, x) }
    static func polar(_ a: CGFloat, _ r: CGFloat = 1) -> CGPoint { CGPoint(x: cos(a) * r, y: sin(a) * r) }
}

func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(max(v, lo), hi) }
func rnd(_ a: CGFloat, _ b: CGFloat) -> CGFloat { CGFloat.random(in: a...b) }

/// Closest point parameter on segment ab to p, and the distance.
func closestOnSegment(_ a: CGPoint, _ b: CGPoint, _ p: CGPoint) -> (t: CGFloat, d: CGFloat) {
    let ab = b - a
    let l2 = ab.dot(ab)
    let t = l2 < 1e-6 ? 0 : clamp((p - a).dot(ab) / l2, 0, 1)
    return (t, (a + ab * t).dist(p))
}

/// Intersection point of segments p1p2 and q1q2, if any.
func segmentIntersection(_ p1: CGPoint, _ p2: CGPoint, _ q1: CGPoint, _ q2: CGPoint) -> CGPoint? {
    let r = p2 - p1, s = q2 - q1
    let denom = r.cross(s)
    if abs(denom) < 1e-6 { return nil }
    let t = (q1 - p1).cross(s) / denom
    let u = (q1 - p1).cross(r) / denom
    if t >= 0 && t <= 1 && u >= 0 && u <= 1 { return p1 + r * t }
    return nil
}

/// Shortest distance between two segments (approximate, endpoint based + intersection).
func segmentDistance(_ p1: CGPoint, _ p2: CGPoint, _ q1: CGPoint, _ q2: CGPoint) -> (d: CGFloat, point: CGPoint) {
    if let x = segmentIntersection(p1, p2, q1, q2) { return (0, x) }
    var best: (CGFloat, CGPoint) = (.greatestFiniteMagnitude, p1)
    for (a, b, p) in [(q1, q2, p1), (q1, q2, p2), (p1, p2, q1), (p1, p2, q2)] {
        let c = closestOnSegment(a, b, p)
        if c.d < best.0 { best = (c.d, a.lerp(b, c.t).lerp(p, 0.5)) }
    }
    return best
}

// MARK: - Weapons

enum WeaponKind: Int, Codable, CaseIterable {
    case longsword, baguette, trout, noodle, plasma, spatula
}

struct WeaponSpec {
    let kind: WeaponKind
    let name: String          // "a baguette"
    let length: CGFloat
    let width: CGFloat
    let stiffness: CGFloat    // spring toward rest pose
    let damping: CGFloat
    let damage: CGFloat       // multiplier
    let knockback: CGFloat
    let verbs: [String]
    let killLines: [String]

    static func of(_ k: WeaponKind) -> WeaponSpec { all[k.rawValue] }

    static let all: [WeaponSpec] = [
        WeaponSpec(kind: .longsword, name: "a Longsword", length: 118, width: 10, stiffness: 150, damping: 3.2,
                   damage: 1.0, knockback: 1.0,
                   verbs: ["SLASHED", "SKEWERED", "SLICED", "FILLETED", "EN GARDE'D"],
                   killLines: ["was diced by a perfectly normal sword", "got Ctrl+X'd", "was cut and not pasted"]),
        WeaponSpec(kind: .baguette, name: "a Baguette", length: 128, width: 14, stiffness: 120, damping: 3.0,
                   damage: 0.85, knockback: 1.25,
                   verbs: ["BREADED", "CARB-LOADED", "CROUTON'D", "OUI OUI'D", "GLUTENED"],
                   killLines: ["was beaten to death with bread", "got toasted. Literally.", "has been served (with butter)"]),
        WeaponSpec(kind: .trout, name: "a Trout", length: 104, width: 24, stiffness: 95, damping: 2.4,
                   damage: 0.9, knockback: 1.7,
                   verbs: ["SLAPPED", "TROUT-SLAPPED", "GILL'D", "FISHED", "BASS-BOOSTED"],
                   killLines: ["was slapped into the shadow realm by a fish", "sleeps with the fishes now", "got reeled in"]),
        WeaponSpec(kind: .noodle, name: "a Pool Noodle", length: 150, width: 17, stiffness: 55, damping: 2.0,
                   damage: 0.55, knockback: 2.6,
                   verbs: ["BOINGED", "NOODLED", "FLOPPED ON", "SPLASHED", "PUNTED"],
                   killLines: ["lost a duel to foam", "was noodled into oblivion", "got bonked by a pool toy. Embarrassing."]),
        WeaponSpec(kind: .plasma, name: "a Plasma Blade", length: 132, width: 9, stiffness: 210, damping: 4.2,
                   damage: 1.3, knockback: 0.8,
                   verbs: ["VWOOMED", "VAPORIZED", "IONIZED", "OVERCLOCKED", "THERMAL-PASTED"],
                   killLines: ["was overclocked to death", "melted like an Intel MacBook", "hit thermal throttle. Permanently."]),
        WeaponSpec(kind: .spatula, name: "a Spatula", length: 96, width: 22, stiffness: 170, damping: 3.6,
                   damage: 0.8, knockback: 2.0,
                   verbs: ["FLIPPED", "FLAPJACKED", "SPATCHCOCKED", "GRIDDLED", "SERVED"],
                   killLines: ["got flipped like a pancake", "was served medium-rare", "was spatula'd. Order up!"]),
    ]
}

// MARK: - Fighter physics

/// A cursor holding a weapon. The hand is the cursor hotspot; the weapon is a
/// spring-loaded rod pivoting at the hand, simulated with position-based dynamics
/// so whipping the mouse genuinely swings it.
final class Fighter {
    var hand: CGPoint
    var handVel = CGPoint.zero
    var hilt: CGPoint
    var tip: CGPoint
    var tipVel = CGPoint.zero
    var weapon: WeaponKind = .longsword

    var hp: CGFloat = 100
    var dead = false
    var deathTime: Double = 0
    var invulnUntil: Double = 0
    var stunUntil: Double = 0
    var lungeStart: Double = -10
    var lungeDir = CGPoint(x: 1, y: 0)
    var blocking = false
    var blockStart: Double = 0
    var facing: CGFloat = 1

    // corpse physics (when dead)
    var ballVel = CGPoint.zero
    var hiltVel = CGPoint.zero

    static let lungeDuration = 0.22
    static let lungeCooldown = 0.45

    init(at p: CGPoint, weapon: WeaponKind = .longsword) {
        hand = p
        hilt = p
        self.weapon = weapon
        tip = p + CGPoint(x: 0.5, y: 0.86) * WeaponSpec.of(weapon).length
    }

    var spec: WeaponSpec { WeaponSpec.of(weapon) }

    func lunging(_ now: Double) -> Bool { now - lungeStart < Fighter.lungeDuration }
    func stunned(_ now: Double) -> Bool { now < stunUntil }

    func currentLength(_ now: Double) -> CGFloat {
        let base = spec.length
        let t = now - lungeStart
        if t >= 0 && t < Fighter.lungeDuration {
            return base * (1 + 0.55 * sin(CGFloat(t / Fighter.lungeDuration) * .pi))
        }
        return base
    }

    /// Advance the weapon simulation by dt with the hand moving to `newHand`.
    func step(dt: CGFloat, newHand: CGPoint, enemy: CGPoint?, now: Double) {
        let old = hand
        hand = newHand
        handVel = (hand - old) / dt

        if let e = enemy { facing = e.x >= hand.x ? 1 : -1 }

        if dead {
            stepCorpse(dt: dt)
            return
        }

        var rest: CGPoint
        var stiff = spec.stiffness
        var damp = spec.damping
        var pivot = hand
        if stunned(now) {
            rest = CGPoint(x: facing * 0.3, y: -1).norm
            stiff = 18
            damp = 1.5
        } else if lunging(now) {
            rest = lungeDir
            stiff = 2400
            damp = 14
        } else if blocking {
            let toEnemy = ((enemy ?? (hand + CGPoint(x: facing * 100, y: 0))) - hand).norm
            var p = toEnemy.perp
            if p.y < 0 { p = p * -1 }
            rest = (p + toEnemy * 0.25).norm
            pivot = hand + toEnemy * 16
            stiff = 900
            damp = 12
        } else {
            rest = CGPoint(x: facing * 0.75, y: 0.66).norm
        }

        hilt = pivot
        let len = currentLength(now)
        let target = pivot + rest * len
        tipVel += (target - tip) * (stiff * dt)
        tipVel = tipVel * exp(-damp * dt)
        var p = tip + tipVel * dt
        p = pivot + (p - pivot).norm * len
        tipVel = (p - tip) / dt
        tip = p
    }

    func bounce(_ v: CGPoint, normal: CGPoint, push: CGFloat) {
        let n = normal.norm
        let vn = tipVel.dot(n)
        if vn < 0 { tipVel = tipVel - n * (1.8 * vn) }
        tipVel += n * push
        tip += n * 5
    }

    // Floor provider for corpse bouncing (set by the game for the owning screens).
    var floorAt: ((CGPoint) -> CGFloat)?

    func die(now: Double) {
        dead = true
        deathTime = now
        ballVel = CGPoint(x: handVel.x * 0.25 + rnd(-120, 120), y: rnd(380, 620))
        hiltVel = CGPoint(x: rnd(-260, 260), y: rnd(300, 600))
        tipVel = CGPoint(x: rnd(-500, 500), y: rnd(500, 900))
        blocking = false
    }

    private func stepCorpse(dt: CGFloat) {
        let g = CGPoint(x: 0, y: -1800)
        // beachball
        ballVel += g * dt
        hand += ballVel * dt
        if let floor = floorAt?(hand), hand.y < floor + 22 {
            hand.y = floor + 22
            ballVel.y = abs(ballVel.y) * 0.55
            ballVel.x *= 0.8
        }
        // free-falling weapon rod
        hiltVel += g * dt
        tipVel += g * dt
        hilt += hiltVel * dt
        tip += tipVel * dt
        let len = spec.length
        let mid = hilt.lerp(tip, 0.5)
        let dir = (tip - hilt).norm
        hilt = mid - dir * (len / 2)
        tip = mid + dir * (len / 2)
        if let floor = floorAt?(mid) {
            for idx in 0..<2 {
                var p = idx == 0 ? hilt : tip
                if p.y < floor + 4 {
                    p.y = floor + 4
                    if idx == 0 { hiltVel.y = abs(hiltVel.y) * 0.4; hiltVel.x *= 0.7; hilt = p }
                    else { tipVel.y = abs(tipVel.y) * 0.4; tipVel.x *= 0.7; tip = p }
                }
            }
        }
    }

    func respawn(at p: CGPoint, now: Double) {
        dead = false
        hp = 100
        hand = p
        hilt = p
        tip = p + CGPoint(x: facing * 0.75, y: 0.66) * spec.length
        tipVel = .zero
        handVel = .zero
        invulnUntil = now + 1.6
        stunUntil = 0
        blocking = false
    }

    func startLunge(now: Double, toward: CGPoint?) -> Bool {
        if dead || stunned(now) || now - lungeStart < Fighter.lungeCooldown { return false }
        lungeStart = now
        if let t = toward { lungeDir = (t - hand).norm } else { lungeDir = CGPoint(x: facing, y: 0.15).norm }
        return true
    }

    /// Point velocity at parameter s along the blade.
    func bladeVelocity(at s: CGFloat) -> CGPoint { handVel * (1 - s) + tipVel * s }
}

// MARK: - Wire protocol

struct FighterState: Codable {
    var owner: String       // id of the machine whose coordinate space these points are in
    var hx, hy, ix, iy, tx, ty: Double  // hand, hilt, tip
    var vx, vy: Double      // hand velocity
    var tvx, tvy: Double    // tip velocity
    var hp: Double
    var weapon: Int
    var dead: Bool
    var blocking: Bool
    var blockAge: Double
    var lunging: Bool
    var stunned: Bool
    var invuln: Bool
    var taunt: String?
    var name: String
    var color: Int
}

struct HitEvent: Codable {
    var dmg: Double
    var crit: Bool
    var stab: Bool
    var x, y: Double         // contact point (owner space)
    var kx, ky: Double       // knockback velocity
    var weapon: Int
    var owner: String
}

struct FxEvent: Codable {
    enum Kind: String, Codable { case hit, parried, died, taunt, fled, crossed, kicked, hello }
    var kind: Kind
    var x: Double = 0, y: Double = 0
    var dmg: Double = 0
    var crit = false
    var stab = false
    var blocked = false
    var weapon: Int = 0
    var owner: String = ""
    var text: String = ""
}

struct Hello: Codable {
    var id: String
    var name: String
    var screens: [[Double]]   // x, y, w, h
    var friendOnMyRight: Bool
    var color: Int
    var version: Int
    var app: String? = nil    // marketing version, e.g. "1.1.0" (absent from 1.0 builds)
}

struct Msg: Codable {
    var s: FighterState?
    var hit: HitEvent?
    var fx: FxEvent?
    var hello: Hello?
    var swapSides: Bool?
    var bye: Bool?
}

extension CGRect {
    var asArray: [Double] { [Double(origin.x), Double(origin.y), Double(width), Double(height)] }
    init(array a: [Double]) { self.init(x: a[0], y: a[1], width: a[2], height: a[3]) }
}

// MARK: - Comedy

enum Jokes {
    static let hitWords = ["BONK", "OOF", "SEGFAULT", "404: HP NOT FOUND", "CTRL+OUCH", "KERNEL PANIC", "SKILL ISSUE",
                           "rm -rf hp", "SPINNING BEACHBALL", "CMD+OW", "BAD ACCESS", "STACK OVERFLOW",
                           "DID YOU MEAN: DODGE?", "LAG?? (no)", "100% CPU", "MEMORY LEAK", "FORCE QUIT", "NOT RESPONDING",
                           "WHAM", "THWACK", "*dial-up noises*", "ERROR -36", "SPLAT", "BLUE SCREEN (wrong OS)"]
    static let critWords = ["CRITICAL CLICK!", "DOUBLE CLICKED!", "TRIPLE-CLICK KILL STREAK", "RIGHT IN THE POINTER",
                            "OBLITERATED", "UNINSTALLED", "DELETED (NOT EVEN TRASH)", "ABSOLUTE CINEMA"]
    static let stabWords = ["STAB", "POKE", "PRODDED", "*boop*", "PIERCED", "LUNGED ON"]
    static let parryWords = ["DENIED", "PARRIED!", "NOT TODAY", "REJECTED", "ACCESS DENIED", "NICE TRY"]
    static let clashWords = ["CLANG", "CLASH", "TING", "SHING", "CLONK"]
    static let taunts = [
        "Is that a sword or a trackpad gesture?",
        "I've seen faster cursors on a 2009 iMac",
        "You click like a screensaver",
        "Cmd+Z won't save you",
        "I'm on your computer. Reading your tabs.",
        "Nice wallpaper. Shame about your sword skills.",
        "Your mouse acceleration is a war crime",
        "I've been hovering for 3 business days",
        "This duel is sponsored by NOTHING",
        "Get Cmd+Tab'd",
        "My DPI is higher than your GPA",
        "You fight like a loading bar",
        "Imagine being the cursor that loses",
        "Have you tried turning your skill off and on?",
        "Brb, gonna right-click your mom",
        "En garde, nerd",
    ]
    static let invasion = ["INTRUDER CURSOR DETECTED", "HOSTILE POINTER INBOUND", "YOU ARE BEING INVADED",
                           "UNAUTHORIZED CURSOR ACCESS", "A WILD CURSOR APPEARED"]
    static let invasionSub = ["Your clicks have been confiscated. FIGHT.", "Mouse privileges suspended until further notice",
                              "Click to lunge • Right-click to block • T to taunt", "Defend your desktop!"]
    static let fleeLines = ["fled like a coward", "rage-quit to Finder", "Cmd+Tabbed out of shame",
                            "went to 'check something real quick'", "has left the chat"]
    static let deathTitles = ["“Pointer” quit unexpectedly.", "Your cursor has stopped responding.",
                              "“Pointer” was force quit by a stranger.", "Cursor.app has been killed."]
}

enum Palette {
    // RGB triplets
    static let colors: [(CGFloat, CGFloat, CGFloat)] = [
        (0.20, 0.62, 1.00),  // blue
        (1.00, 0.30, 0.30),  // red
        (0.35, 0.85, 0.40),  // green
        (1.00, 0.70, 0.15),  // orange
        (0.75, 0.40, 1.00),  // purple
        (1.00, 0.40, 0.75),  // pink
    ]
}
