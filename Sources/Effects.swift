import Foundation
import CoreGraphics

struct RGB {
    var r, g, b: CGFloat
    static let white = RGB(r: 1, g: 1, b: 1)
    static let yellow = RGB(r: 1, g: 0.86, b: 0.2)
    static let red = RGB(r: 1, g: 0.25, b: 0.25)
    static let orange = RGB(r: 1, g: 0.55, b: 0.1)
    static let cyan = RGB(r: 0.3, g: 0.95, b: 1)
    static func palette(_ i: Int) -> RGB { let c = Palette.colors[((i % Palette.colors.count) + Palette.colors.count) % Palette.colors.count]; return RGB(r: c.0, g: c.1, b: c.2) }
    func cg(_ a: CGFloat = 1) -> CGColor { CGColor(red: r, green: g, blue: b, alpha: a) }
    func mix(_ o: RGB, _ t: CGFloat) -> RGB { RGB(r: r + (o.r - r) * t, g: g + (o.g - g) * t, b: b + (o.b - b) * t) }
}

struct Particle {
    enum Kind { case spark, pixel, crumb, confetti, star, bubble, scale }
    var kind: Kind
    var p: CGPoint
    var v: CGPoint
    var life: CGFloat
    var maxLife: CGFloat
    var size: CGFloat
    var color: RGB
    var rot: CGFloat = 0
    var spin: CGFloat = 0
    var gravity: CGFloat = 0
    var drag: CGFloat = 1.5
}

struct FloatText {
    var text: String
    var p: CGPoint
    var v: CGPoint
    var life: CGFloat
    var maxLife: CGFloat
    var size: CGFloat
    var color: RGB
    var rot: CGFloat
}

struct Banner {
    var text: String
    var sub: String
    var life: CGFloat
    var maxLife: CGFloat
    var color: RGB
    var at: CGPoint   // world-space center of the screen to show it on
}

struct Ring {
    var p: CGPoint
    var life: CGFloat
    var maxLife: CGFloat
    var r0: CGFloat
    var r1: CGFloat
    var color: RGB
    var width: CGFloat
}

struct CrashDialog {
    var center: CGPoint
    var start: Double
    var title: String
    var body: String
    var mine: Bool
}

struct KillFeedEntry {
    var text: String
    var time: Double
}

final class Effects {
    var particles: [Particle] = []
    var texts: [FloatText] = []
    var banners: [Banner] = []
    var rings: [Ring] = []
    var dialogs: [CrashDialog] = []
    var feed: [KillFeedEntry] = []
    var shake: CGFloat = 0
    var flash: CGFloat = 0
    var flashAt = CGPoint.zero

    var isBusy: Bool { !particles.isEmpty || !texts.isEmpty || !banners.isEmpty || !rings.isEmpty || !dialogs.isEmpty || shake > 0.2 || flash > 0.01 }

    func update(dt: CGFloat, now: Double) {
        for i in particles.indices.reversed() {
            var q = particles[i]
            q.life -= dt
            if q.life <= 0 { particles.remove(at: i); continue }
            q.v.y -= q.gravity * dt
            q.v = q.v * exp(-q.drag * dt)
            q.p += q.v * dt
            q.rot += q.spin * dt
            particles[i] = q
        }
        for i in texts.indices.reversed() {
            texts[i].life -= dt
            if texts[i].life <= 0 { texts.remove(at: i); continue }
            texts[i].p += texts[i].v * dt
            texts[i].v = texts[i].v * exp(-3.2 * dt)
        }
        for i in banners.indices.reversed() {
            banners[i].life -= dt
            if banners[i].life <= 0 { banners.remove(at: i) }
        }
        for i in rings.indices.reversed() {
            rings[i].life -= dt
            if rings[i].life <= 0 { rings.remove(at: i) }
        }
        dialogs.removeAll { now - $0.start > 3.3 }
        feed.removeAll { now - $0.time > 6 }
        shake *= exp(-9 * dt)
        flash *= exp(-14 * dt)
        if particles.count > 900 { particles.removeFirst(particles.count - 900) }
    }

    // MARK: spawners

    func sparks(at p: CGPoint, count: Int, speed: CGFloat, color: RGB = .yellow) {
        for _ in 0..<count {
            let a = rnd(0, .pi * 2)
            let s = rnd(speed * 0.3, speed)
            particles.append(Particle(kind: .spark, p: p, v: .polar(a, s), life: rnd(0.18, 0.45), maxLife: 0.45,
                                      size: rnd(1.5, 3), color: color.mix(.white, rnd(0, 0.6)), gravity: 900, drag: 3))
        }
    }

    /// "Pixel blood": colored square dead-pixels burst out of a hit cursor.
    func pixels(at p: CGPoint, dir: CGPoint, count: Int, base: RGB) {
        let rgb: [RGB] = [RGB(r: 1, g: 0.1, b: 0.2), RGB(r: 0.1, g: 1, b: 0.3), RGB(r: 0.2, g: 0.4, b: 1), base, .white]
        for _ in 0..<count {
            let a = dir.angle + rnd(-1.1, 1.1)
            let s = rnd(180, 900)
            particles.append(Particle(kind: .pixel, p: p, v: .polar(a, s), life: rnd(0.6, 1.3), maxLife: 1.3,
                                      size: rnd(3, 7), color: rgb.randomElement()!, rot: 0, spin: 0, gravity: 1400, drag: 1.2))
        }
    }

    func crumbs(at p: CGPoint, count: Int) {
        for _ in 0..<count {
            particles.append(Particle(kind: .crumb, p: p, v: .polar(rnd(0, 6.28), rnd(120, 520)), life: rnd(0.6, 1.2), maxLife: 1.2,
                                      size: rnd(2.5, 6), color: RGB(r: 0.85, g: rnd(0.55, 0.7), b: 0.25), rot: rnd(0, 6), spin: rnd(-12, 12), gravity: 1500, drag: 1))
        }
    }

    func bubbles(at p: CGPoint, count: Int) {
        for _ in 0..<count {
            particles.append(Particle(kind: .bubble, p: p, v: .polar(rnd(0.3, 2.8), rnd(60, 260)), life: rnd(0.6, 1.4), maxLife: 1.4,
                                      size: rnd(3, 9), color: RGB(r: 0.7, g: 0.9, b: 1), gravity: -120, drag: 2))
        }
    }

    func confetti(at p: CGPoint, count: Int, spread: CGFloat = 1) {
        for _ in 0..<count {
            particles.append(Particle(kind: .confetti, p: p + CGPoint(x: rnd(-20, 20) * spread, y: 0),
                                      v: CGPoint(x: rnd(-500, 500) * spread, y: rnd(300, 1100)), life: rnd(1.5, 3), maxLife: 3,
                                      size: rnd(5, 10), color: RGB.palette(Int.random(in: 0..<6)), rot: rnd(0, 6), spin: rnd(-14, 14), gravity: 900, drag: 1.6))
        }
    }

    func stars(at p: CGPoint, count: Int) {
        for _ in 0..<count {
            particles.append(Particle(kind: .star, p: p, v: .polar(rnd(0, 6.28), rnd(100, 380)), life: rnd(0.4, 0.8), maxLife: 0.8,
                                      size: rnd(6, 11), color: .yellow, rot: rnd(0, 6), spin: rnd(-10, 10), gravity: 300, drag: 2))
        }
    }

    func text(_ s: String, at p: CGPoint, size: CGFloat, color: RGB, life: CGFloat = 1.1, up: CGFloat = 220) {
        texts.append(FloatText(text: s, p: p, v: CGPoint(x: rnd(-60, 60), y: up), life: life, maxLife: life,
                               size: size, color: color, rot: rnd(-0.18, 0.18)))
    }

    func ring(at p: CGPoint, r0: CGFloat, r1: CGFloat, color: RGB, life: CGFloat = 0.35, width: CGFloat = 4) {
        rings.append(Ring(p: p, life: life, maxLife: life, r0: r0, r1: r1, color: color, width: width))
    }

    func banner(_ t: String, _ sub: String = "", color: RGB = .yellow, at: CGPoint, life: CGFloat = 2.6) {
        banners.removeAll { $0.at.dist(at) < 1 && $0.text == t }
        banners.append(Banner(text: t, sub: sub, life: life, maxLife: life, color: color, at: at))
    }

    func addFeed(_ s: String, now: Double) {
        feed.append(KillFeedEntry(text: s, time: now))
        if feed.count > 5 { feed.removeFirst() }
    }
}

/// Purely cosmetic per-fighter state: googly eyes, sword trail, beachball spin.
final class Cosmetics {
    var pupils: [CGPoint] = [.zero, .zero]
    var pupilVel: [CGPoint] = [.zero, .zero]
    var lastHand: CGPoint?
    var lastVel = CGPoint.zero
    var trail: [(hilt: CGPoint, tip: CGPoint, t: Double)] = []
    var spin: CGFloat = 0
    var tipSpeed: CGFloat = 0
    var lastTip: CGPoint?
    var bend: CGFloat = 0
    var lastAngle: CGFloat?
    var hurtFlash: CGFloat = 0
    var swingWhooshAt: Double = 0

    func update(hand: CGPoint, hilt: CGPoint, tip: CGPoint, dt: CGFloat, now: Double, dead: Bool) {
        let v = lastHand.map { (hand - $0) / max(dt, 1e-4) } ?? .zero
        let acc = (v - lastVel) / max(dt, 1e-4)
        lastVel = v
        lastHand = hand
        for i in 0..<2 {
            var a = (CGPoint(x: 0, y: -2.2) - pupils[i]) * 260 - pupilVel[i] * 7
            a = a - acc * 0.0045
            pupilVel[i] += a * dt
            pupils[i] += pupilVel[i] * dt
            let maxR: CGFloat = 3.6
            if pupils[i].len > maxR {
                let n = pupils[i].norm
                pupils[i] = n * maxR
                let vn = pupilVel[i].dot(n)
                if vn > 0 { pupilVel[i] = pupilVel[i] - n * (vn * 1.7) }
            }
        }
        if let lt = lastTip { tipSpeed = tipSpeed * 0.6 + ((tip - lt).len / max(dt, 1e-4)) * 0.4 }
        lastTip = tip
        let ang = (tip - hilt).angle
        if let la = lastAngle {
            var d = ang - la
            while d > .pi { d -= 2 * .pi }
            while d < -.pi { d += 2 * .pi }
            let omega = d / max(dt, 1e-4)
            bend = bend * 0.82 + clamp(-omega * 0.035, -0.9, 0.9) * 0.18
        }
        lastAngle = ang
        if tipSpeed > 650 && !dead {
            trail.append((hilt.lerp(tip, 0.35), tip, now))
        }
        trail.removeAll { now - $0.t > 0.11 }
        if trail.count > 24 { trail.removeFirst(trail.count - 24) }
        spin += dt * (dead ? 9 : 0)
        hurtFlash = max(0, hurtFlash - dt * 4)
    }
}
