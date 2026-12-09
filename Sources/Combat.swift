import Foundation
import CoreGraphics

struct HitResult {
    var point: CGPoint
    var dmg: CGFloat
    var crit: Bool
    var stab: Bool
    var knock: CGPoint
    var rel: CGFloat
}

struct ClashResult {
    var point: CGPoint
    var normal: CGPoint   // pushes the attacker's tip away
    var rel: CGFloat
}

enum Combat {
    static let handRadius: CGFloat = 23
    /// The visible arrow body hangs down-right of the hotspot; that's what you aim at.
    static func body(_ hand: CGPoint) -> CGPoint { hand + CGPoint(x: 8, y: -14) }

    /// Does the attacker's blade connect with the victim's cursor hand hard enough to hurt?
    static func testHit(_ a: Fighter, victimHand hotspot: CGPoint, victimVel: CGPoint, now: Double) -> HitResult? {
        if a.dead || a.stunned(now) { return nil }
        let victimHand = body(hotspot)
        let spec = a.spec
        let base = a.hilt + (a.tip - a.hilt).norm * 10
        let c = closestOnSegment(base, a.tip, victimHand)
        let reach = handRadius + spec.width * 0.5
        guard c.d < reach else { return nil }
        let s = 0.1 + c.t * 0.9
        let pointVel = a.bladeVelocity(at: s)
        let rel = (pointVel - victimVel).len
        let lunging = a.lunging(now)
        let stab = lunging && s > 0.55
        if rel < 380 && !stab { return nil }

        var dmg = spec.damage * clamp((rel - 330) / 105, 3, 27)
        if stab { dmg += 13 * spec.damage }
        let crit = s > 0.8 && rel > 2300
        if crit { dmg *= 1.6 }
        dmg = (dmg * 10).rounded() / 10

        let point = base.lerp(a.tip, c.t)
        var dir = (victimHand - point).norm * 0.55 + pointVel.norm * 0.45
        if stab { dir = a.lungeDir }
        let mag = min(2400, (240 + rel * 0.34) * spec.knockback * (stab ? 1.25 : 1))
        return HitResult(point: point, dmg: dmg, crit: crit, stab: stab, knock: dir.norm * mag, rel: rel)
    }

    /// Blade-on-blade contact.
    static func testClash(_ a: Fighter, otherHilt: CGPoint, otherTip: CGPoint, otherTipVel: CGPoint, now: Double) -> ClashResult? {
        if a.dead { return nil }
        let mine0 = a.hilt + (a.tip - a.hilt).norm * 12
        let theirs0 = otherHilt + (otherTip - otherHilt).norm * 12
        let r = segmentDistance(mine0, a.tip, theirs0, otherTip)
        let thick = a.spec.width * 0.5 + 5
        guard r.d < thick else { return nil }
        let rel = (a.tipVel - otherTipVel).len
        guard rel > 240 else { return nil }
        let bladeDir = (otherTip - otherHilt).norm
        var n = bladeDir.perp
        // push toward the side my tip is on
        if (a.tip - otherHilt).dot(n) < 0 { n = n * -1 }
        return ClashResult(point: r.point, normal: n, rel: rel)
    }
}
