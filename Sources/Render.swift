import AppKit
import CoreGraphics

enum Fonts {
    static func impact(_ s: CGFloat) -> NSFont { NSFont(name: "Impact", size: s) ?? .systemFont(ofSize: s, weight: .black) }
    static func rounded(_ s: CGFloat, _ w: NSFont.Weight = .bold) -> NSFont {
        let f = NSFont.systemFont(ofSize: s, weight: w)
        if let d = f.fontDescriptor.withDesign(.rounded), let r = NSFont(descriptor: d, size: s) { return r }
        return f
    }
    static func chalk(_ s: CGFloat) -> NSFont { NSFont(name: "ChalkboardSE-Bold", size: s) ?? rounded(s) }
}

extension RGB { var ns: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) } }

/// Draws one screen's worth of the game. Pure function of game state, so the
/// exact same code renders the live overlay and headless PNG snapshots.
final class Renderer {
    let isSnapshot: Bool
    init(snapshot: Bool = false) { isSnapshot = snapshot }

    var currentScreen = CGRect.infinite

    func draw(_ ctx: CGContext, screen: CGRect, game g: Game) {
        currentScreen = screen
        let now = g.platform.now
        ctx.saveGState()
        let shake = g.fx.shake
        let sx = shake > 0.3 ? rnd(-shake, shake) : 0, sy = shake > 0.3 ? rnd(-shake, shake) : 0
        ctx.translateBy(x: -screen.minX, y: -screen.minY)

        let duelHere = isDuelScreen(g, screen)
        if duelHere { drawVignette(ctx, screen, g: g, now: now) }
        drawEdgeEffects(ctx, screen, g: g, now: now)

        ctx.saveGState()
        ctx.translateBy(x: sx, y: sy)

        // remote fighter on my screen
        if let rs = g.remote.state, g.remote.fresh(now), rs.owner == g.id {
            drawFighter(ctx, hand: g.remote.hand, hilt: g.remote.hilt, tip: g.remote.tip, weapon: WeaponKind(rawValue: rs.weapon) ?? .longsword,
                        color: g.enemyColor, name: rs.name, hp: CGFloat(rs.hp), dead: rs.dead, blocking: rs.blocking, stunned: rs.stunned,
                        lunging: rs.lunging, invuln: rs.invuln, taunt: rs.taunt, cos: g.remote.cosmetics, drawArrow: true, showHUD: true, now: now)
        }
        // me
        if g.myOwner == g.id && (g.showIdleSword || g.mode != .free || g.me.dead) {
            let captured = g.mode != .free || isSnapshot
            drawFighter(ctx, hand: g.me.hand, hilt: g.me.hilt, tip: g.me.tip, weapon: g.me.weapon, color: g.color, name: g.name,
                        hp: g.me.hp, dead: g.me.dead, blocking: g.me.blocking, stunned: g.me.stunned(now), lunging: g.me.lunging(now),
                        invuln: now < g.me.invulnUntil, taunt: g.tauntText, cos: g.myCos, drawArrow: captured,
                        showHUD: g.mode != .free || g.enemyOnMyScreen, now: now)
        }

        drawEffects(ctx, g.fx, screen: screen)
        ctx.restoreGState()

        for d in g.fx.dialogs where screen.contains(d.center) { drawCrashDialog(ctx, d, now: now) }
        if duelHere { drawScoreboard(ctx, screen, g: g, now: now); drawHints(ctx, screen, g: g) }
        drawFeed(ctx, screen, g: g, now: now)
        for b in g.fx.banners where screen.contains(b.at) { drawBanner(ctx, b, screen: screen) }
        if g.fx.flash > 0.02 && screen.contains(g.fx.flashAt) {
            let grad = CGGradient(colorsSpace: nil, colors: [CGColor(gray: 1, alpha: g.fx.flash * 0.55), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 1])!
            ctx.drawRadialGradient(grad, startCenter: g.fx.flashAt, startRadius: 0, endCenter: g.fx.flashAt, endRadius: 420, options: [])
        }
        ctx.restoreGState()
    }

    func isDuelScreen(_ g: Game, _ screen: CGRect) -> Bool {
        let now = g.platform.now
        if g.enemyOnMyScreen && screen.insetBy(dx: -4, dy: -4).contains(g.remote.hand) { return true }
        if g.mode == .duelHome && screen.insetBy(dx: -4, dy: -4).contains(g.me.hand) { return true }
        if isSnapshot && g.remote.fresh(now) && screen.contains(g.me.hand) { return true }
        return false
    }

    // MARK: - backdrop

    func drawVignette(_ ctx: CGContext, _ s: CGRect, g: Game, now: Double) {
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.06))
        ctx.fill(s)
        let c = CGPoint(x: s.midX, y: s.midY)
        let grad = CGGradient(colorsSpace: nil, colors: [CGColor(gray: 0, alpha: 0), CGColor(red: 0.25, green: 0, blue: 0, alpha: 0.34)] as CFArray, locations: [0.55, 1])!
        ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: max(s.width, s.height) * 0.62, options: [.drawsAfterEndLocation])
    }

    func drawEdgeEffects(_ ctx: CGContext, _ s: CGRect, g: Game, now: Double) {
        guard let peer = g.peer, !peer.isBot else { return }
        let u = g.myUnion
        let right = g.friendOnMyRight
        let edgeX = right ? u.maxX : u.minX
        guard (right ? s.maxX : s.minX) == edgeX else { return }
        var intensity: CGFloat = 0.3
        var label: String? = nil
        if let rs = g.remote.state, g.remote.fresh(now), rs.owner == peer.id, !peer.screens.isEmpty {
            let o = g.peerUnion
            let dist = right ? CGFloat(rs.hx) - o.minX : o.maxX - CGFloat(rs.hx)
            let near = clamp(1 - dist / 380, 0, 1)
            intensity = max(intensity, near)
            if near > 0.25 { label = "\(rs.name) is lurking…" }
        }
        let col = RGB.palette(g.enemyColor)
        let w: CGFloat = 22 + 70 * intensity
        let rect = CGRect(x: right ? edgeX - w : edgeX, y: s.minY, width: w, height: s.height)
        let grad = CGGradient(colorsSpace: nil, colors: [col.cg(0.75 * intensity), col.cg(0)] as CFArray, locations: [0, 1])!
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.drawLinearGradient(grad, start: CGPoint(x: edgeX, y: 0), end: CGPoint(x: right ? edgeX - w : edgeX + w, y: 0), options: [])
        ctx.restoreGState()
        if let label {
            drawPill(ctx, text: "⚔️ " + label, center: CGPoint(x: right ? edgeX - 140 : edgeX + 140, y: s.midY), font: Fonts.rounded(15), fg: .white, bg: CGColor(gray: 0, alpha: 0.6))
        }
        if g.mode == .away {
            let y = clamp(g.homeAnchor.y, s.minY + 60, s.maxY - 60)
            let label = right ? "Your cursor is fighting on \(peer.name)'s Mac  ➜" : "⬅  Your cursor is fighting on \(peer.name)'s Mac"
            let lw = NSAttributedString(string: label, attributes: [.font: Fonts.rounded(16)]).size().width + 24
            let x = right ? edgeX - 24 - lw / 2 : edgeX + 24 + lw / 2
            drawPill(ctx, text: label,
                     center: CGPoint(x: x, y: y + 16), font: Fonts.rounded(16), fg: .white, bg: RGB.palette(g.color).cg(0.85))
            drawPill(ctx, text: "Esc = run away", center: CGPoint(x: x, y: y - 20), font: Fonts.rounded(12, .semibold), fg: .white, bg: CGColor(gray: 0, alpha: 0.55))
        }
    }

    // MARK: - fighters

    func drawFighter(_ ctx: CGContext, hand: CGPoint, hilt: CGPoint, tip: CGPoint, weapon: WeaponKind, color: Int, name: String,
                     hp: CGFloat, dead: Bool, blocking: Bool, stunned: Bool, lunging: Bool, invuln: Bool, taunt: String?,
                     cos: Cosmetics, drawArrow: Bool, showHUD: Bool, now: Double) {
        ctx.saveGState()
        if invuln && !dead { ctx.setAlpha(Int(now * 14) % 2 == 0 ? 0.35 : 0.9) }
        let col = RGB.palette(color)

        // trail
        if cos.trail.count > 1 && !dead {
            let tc: RGB = weapon == .plasma ? col : (weapon == .baguette ? RGB(r: 1, g: 0.85, b: 0.5) : .white)
            for i in 1..<cos.trail.count {
                let a = cos.trail[i - 1], b = cos.trail[i]
                let age = CGFloat(now - b.t) / 0.11
                ctx.setFillColor(tc.cg(0.32 * (1 - age)))
                ctx.beginPath()
                ctx.move(to: a.hilt); ctx.addLine(to: a.tip); ctx.addLine(to: b.tip); ctx.addLine(to: b.hilt)
                ctx.closePath(); ctx.fillPath()
            }
        }

        if blocking && !dead {
            ctx.setStrokeColor(RGB.cyan.cg(0.55))
            ctx.setLineWidth(3)
            ctx.setShadow(offset: .zero, blur: 12, color: RGB.cyan.cg(0.9))
            ctx.addArc(center: hand, radius: 34, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
        }

        drawWeapon(ctx, weapon, hilt: hilt, tip: tip, bend: cos.bend, color: col, now: now, lunging: lunging)

        if dead {
            drawBeachball(ctx, at: hand, spin: cos.spin)
        } else {
            if drawArrow { drawArrowCursor(ctx, at: hand, fill: color == 0 ? .white : RGB.white.mix(col, 0.55), glow: col, hurt: cos.hurtFlash) }
            // with the real system cursor on top, stick the eyes beside it so they stay visible
            drawEyes(ctx, at: drawArrow ? hand : hand + CGPoint(x: 9, y: 3), cos: cos, stunned: stunned)
            if stunned {
                for i in 0..<3 {
                    let a = CGFloat(now) * 5 + CGFloat(i) * 2.09
                    drawStar(ctx, center: hand + CGPoint(x: 10 + cos_(a) * 20, y: 34 + sin(a) * 6), r: 6, color: .yellow, rot: a)
                }
            }
        }

        if showHUD && !dead {
            let barW: CGFloat = 70
            let base = hand + CGPoint(x: 10, y: -58)
            let frac = clamp(hp / 100, 0, 1)
            let bg = CGRect(x: base.x - barW / 2, y: base.y, width: barW, height: 8)
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.6))
            ctx.addPath(CGPath(roundedRect: bg.insetBy(dx: -2, dy: -2), cornerWidth: 5, cornerHeight: 5, transform: nil)); ctx.fillPath()
            let hc = frac > 0.5 ? RGB(r: 0.3, g: 0.9, b: 0.35) : (frac > 0.25 ? RGB.yellow : RGB.red)
            ctx.setFillColor(hc.cg())
            ctx.addPath(CGPath(roundedRect: CGRect(x: bg.minX, y: bg.minY, width: max(4, barW * frac), height: 8), cornerWidth: 4, cornerHeight: 4, transform: nil)); ctx.fillPath()
            drawText(name, center: base + CGPoint(x: 0, y: -12), font: Fonts.rounded(13), color: col.mix(.white, 0.35).ns, stroke: 5)
        }

        if let t = taunt, !dead { drawBubble(ctx, text: t, anchor: hand + CGPoint(x: 18, y: 68)) }
        ctx.restoreGState()
    }

    private func cos_(_ a: CGFloat) -> CGFloat { cos(a) }

    func drawArrowCursor(_ ctx: CGContext, at h: CGPoint, fill: RGB, glow: RGB, hurt: CGFloat) {
        let s: CGFloat = 1.55
        let pts: [(CGFloat, CGFloat)] = [(0, 0), (0, 17), (4, 13.2), (6.9, 19.8), (9.6, 18.7), (6.8, 12.2), (12.2, 12.2)]
        let path = CGMutablePath()
        for (i, p) in pts.enumerated() {
            let q = CGPoint(x: h.x + p.0 * s, y: h.y - p.1 * s)
            if i == 0 { path.move(to: q) } else { path.addLine(to: q) }
        }
        path.closeSubpath()
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: glow.cg(0.9))
        ctx.addPath(path)
        ctx.setFillColor(fill.mix(.red, hurt * 0.8).cg())
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
        ctx.setLineWidth(1.6)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

    func drawEyes(_ ctx: CGContext, at h: CGPoint, cos: Cosmetics, stunned: Bool) {
        let centers = [h + CGPoint(x: 5.5, y: -11), h + CGPoint(x: 13.5, y: -15)]
        for (i, c) in centers.enumerated() {
            let r: CGFloat = i == 0 ? 5.8 : 6.6
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1)); ctx.setLineWidth(1.3)
            ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            if stunned {
                ctx.setLineWidth(1.6)
                ctx.move(to: c + CGPoint(x: -2.6, y: -2.6)); ctx.addLine(to: c + CGPoint(x: 2.6, y: 2.6))
                ctx.move(to: c + CGPoint(x: -2.6, y: 2.6)); ctx.addLine(to: c + CGPoint(x: 2.6, y: -2.6))
                ctx.strokePath()
            } else {
                let p = c + cos.pupils[i] * (r / 6.6)
                let pr = r * 0.45
                ctx.setFillColor(CGColor(gray: 0, alpha: 1))
                ctx.fillEllipse(in: CGRect(x: p.x - pr, y: p.y - pr, width: 2 * pr, height: 2 * pr))
                ctx.setFillColor(CGColor(gray: 1, alpha: 0.9))
                ctx.fillEllipse(in: CGRect(x: p.x - pr * 0.2, y: p.y + pr * 0.15, width: pr * 0.55, height: pr * 0.55))
            }
        }
    }

    func drawBeachball(_ ctx: CGContext, at c: CGPoint, spin: CGFloat) {
        let r: CGFloat = 22
        let cols: [RGB] = [RGB(r: 0.98, g: 0.2, b: 0.3), RGB(r: 1, g: 0.55, b: 0.1), RGB(r: 1, g: 0.88, b: 0.15),
                           RGB(r: 0.25, g: 0.85, b: 0.3), RGB(r: 0.15, g: 0.6, b: 1), RGB(r: 0.6, g: 0.3, b: 0.95)]
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 10, color: CGColor(gray: 0, alpha: 0.5))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        ctx.restoreGState()
        for i in 0..<12 {
            let a0 = -spin + CGFloat(i) * .pi / 6
            ctx.setFillColor(cols[i % 6].cg())
            ctx.move(to: c)
            ctx.addArc(center: c, radius: r, startAngle: a0, endAngle: a0 + .pi / 6 + 0.01, clockwise: false)
            ctx.closePath(); ctx.fillPath()
        }
        let shade = CGGradient(colorsSpace: nil, colors: [CGColor(gray: 1, alpha: 0.55), CGColor(gray: 1, alpha: 0), CGColor(gray: 0, alpha: 0.25)] as CFArray, locations: [0, 0.5, 1])!
        ctx.saveGState()
        ctx.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)); ctx.clip()
        ctx.drawRadialGradient(shade, startCenter: c + CGPoint(x: -7, y: 8), startRadius: 0, endCenter: c, endRadius: r, options: [])
        ctx.restoreGState()
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.8)); ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        // X_X
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1)); ctx.setLineWidth(2.6); ctx.setLineCap(.round)
        for ex in [-7.0, 7.0] {
            let e = c + CGPoint(x: ex, y: 4)
            ctx.move(to: e + CGPoint(x: -3.5, y: -3.5)); ctx.addLine(to: e + CGPoint(x: 3.5, y: 3.5))
            ctx.move(to: e + CGPoint(x: -3.5, y: 3.5)); ctx.addLine(to: e + CGPoint(x: 3.5, y: -3.5))
        }
        ctx.move(to: c + CGPoint(x: -6, y: -8)); ctx.addQuadCurve(to: c + CGPoint(x: 6, y: -8), control: c + CGPoint(x: 0, y: -4))
        ctx.strokePath()
    }

    // MARK: - weapons

    func drawWeapon(_ ctx: CGContext, _ w: WeaponKind, hilt: CGPoint, tip: CGPoint, bend: CGFloat, color: RGB, now: Double, lunging: Bool) {
        let d = tip - hilt
        let len = d.len
        guard len > 2 else { return }
        ctx.saveGState()
        ctx.translateBy(x: hilt.x, y: hilt.y)
        ctx.rotate(by: d.angle)
        ctx.setLineJoin(.round)
        ctx.setShadow(offset: CGSize(width: 2, height: -3), blur: 5, color: CGColor(gray: 0, alpha: 0.35))
        switch w {
        case .longsword: drawLongsword(ctx, len)
        case .baguette: drawBaguette(ctx, len)
        case .trout: drawTrout(ctx, len, now: now)
        case .noodle: drawNoodle(ctx, len, bend: bend, color: color)
        case .plasma: drawPlasma(ctx, len, color: color, now: now)
        case .spatula: drawSpatula(ctx, len)
        }
        if lunging {
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.7)); ctx.setLineWidth(2)
            for i in 0..<4 {
                let y = CGFloat(i - 2) * 9 + 4
                ctx.move(to: CGPoint(x: len * 0.2, y: y)); ctx.addLine(to: CGPoint(x: len * 0.6, y: y))
            }
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private func linGrad(_ ctx: CGContext, _ colors: [CGColor], _ locs: [CGFloat], from a: CGPoint, to b: CGPoint) {
        let g = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: locs)!
        ctx.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    func drawLongsword(_ ctx: CGContext, _ L: CGFloat) {
        // blade
        let blade = CGMutablePath()
        blade.move(to: CGPoint(x: 3, y: -5.2)); blade.addLine(to: CGPoint(x: L - 17, y: -4.2))
        blade.addLine(to: CGPoint(x: L, y: 0)); blade.addLine(to: CGPoint(x: L - 17, y: 4.2))
        blade.addLine(to: CGPoint(x: 3, y: 5.2)); blade.closeSubpath()
        ctx.addPath(blade); ctx.fillPath()   // shadow pass
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.saveGState(); ctx.addPath(blade); ctx.clip()
        linGrad(ctx, [CGColor(gray: 0.98, alpha: 1), CGColor(gray: 0.82, alpha: 1), CGColor(gray: 0.55, alpha: 1)], [0, 0.45, 1],
                from: CGPoint(x: 0, y: 5), to: CGPoint(x: 0, y: -5))
        ctx.restoreGState()
        ctx.addPath(blade); ctx.setStrokeColor(CGColor(gray: 0.25, alpha: 1)); ctx.setLineWidth(1); ctx.strokePath()
        ctx.setStrokeColor(CGColor(gray: 0.5, alpha: 0.8)); ctx.setLineWidth(1.3)
        ctx.move(to: CGPoint(x: 8, y: 0)); ctx.addLine(to: CGPoint(x: L * 0.68, y: 0)); ctx.strokePath()
        // grip
        let grip = CGRect(x: -19, y: -3.6, width: 18, height: 7.2)
        ctx.setFillColor(CGColor(red: 0.36, green: 0.2, blue: 0.1, alpha: 1)); ctx.fill(grip)
        ctx.setStrokeColor(CGColor(red: 0.6, green: 0.38, blue: 0.2, alpha: 1)); ctx.setLineWidth(1.2)
        for x in stride(from: -17.0, through: -3.0, by: 3.5) { ctx.move(to: CGPoint(x: x, y: -3.6)); ctx.addLine(to: CGPoint(x: x + 2.5, y: 3.6)) }
        ctx.strokePath()
        // guard + pommel
        let gold = [CGColor(red: 1, green: 0.9, blue: 0.45, alpha: 1), CGColor(red: 0.78, green: 0.55, blue: 0.12, alpha: 1)]
        let guardRect = CGRect(x: -3, y: -16, width: 6, height: 32)
        ctx.saveGState(); ctx.addPath(CGPath(roundedRect: guardRect, cornerWidth: 3, cornerHeight: 3, transform: nil)); ctx.clip()
        linGrad(ctx, gold, [0, 1], from: CGPoint(x: -3, y: 0), to: CGPoint(x: 3, y: 0)); ctx.restoreGState()
        ctx.setStrokeColor(CGColor(red: 0.45, green: 0.3, blue: 0.05, alpha: 1)); ctx.setLineWidth(1)
        ctx.addPath(CGPath(roundedRect: guardRect, cornerWidth: 3, cornerHeight: 3, transform: nil)); ctx.strokePath()
        ctx.setFillColor(gold[1])
        ctx.fillEllipse(in: CGRect(x: -26, y: -5, width: 10, height: 10))
        ctx.setFillColor(gold[0]); ctx.fillEllipse(in: CGRect(x: -24, y: -1, width: 4, height: 4))
    }

    func drawBaguette(_ ctx: CGContext, _ L: CGFloat) {
        let r = CGRect(x: -14, y: -7.5, width: L + 14, height: 15)
        let p = CGPath(roundedRect: r, cornerWidth: 7.5, cornerHeight: 7.5, transform: nil)
        ctx.setFillColor(CGColor(red: 0.8, green: 0.52, blue: 0.2, alpha: 1)); ctx.addPath(p); ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.saveGState(); ctx.addPath(p); ctx.clip()
        linGrad(ctx, [CGColor(red: 0.98, green: 0.78, blue: 0.42, alpha: 1), CGColor(red: 0.85, green: 0.55, blue: 0.2, alpha: 1), CGColor(red: 0.55, green: 0.3, blue: 0.08, alpha: 1)],
                [0, 0.5, 1], from: CGPoint(x: 0, y: 7.5), to: CGPoint(x: 0, y: -7.5))
        ctx.restoreGState()
        ctx.setStrokeColor(CGColor(red: 0.45, green: 0.25, blue: 0.05, alpha: 1)); ctx.setLineWidth(1); ctx.addPath(p); ctx.strokePath()
        // score cuts
        ctx.setFillColor(CGColor(red: 1, green: 0.93, blue: 0.7, alpha: 0.9))
        var x: CGFloat = 4
        while x < L - 14 {
            ctx.saveGState()
            ctx.translateBy(x: x + 7, y: 0.5); ctx.rotate(by: 0.45)
            ctx.fillEllipse(in: CGRect(x: -8, y: -2, width: 16, height: 4))
            ctx.restoreGState()
            x += 19
        }
    }

    func drawTrout(_ ctx: CGContext, _ L: CGFloat, now: Double) {
        let wig = sin(CGFloat(now) * 18) * 0.22
        // tail (held end)
        ctx.saveGState(); ctx.rotate(by: wig)
        let tail = CGMutablePath()
        tail.move(to: CGPoint(x: 6, y: 0)); tail.addLine(to: CGPoint(x: -16, y: 12)); tail.addQuadCurve(to: CGPoint(x: -16, y: -12), control: CGPoint(x: -8, y: 0))
        tail.closeSubpath()
        ctx.setFillColor(CGColor(red: 0.45, green: 0.55, blue: 0.3, alpha: 1)); ctx.addPath(tail); ctx.fillPath()
        ctx.restoreGState()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        let body = CGMutablePath()
        body.move(to: CGPoint(x: 4, y: 0))
        body.addCurve(to: CGPoint(x: L, y: 1), control1: CGPoint(x: L * 0.3, y: 18), control2: CGPoint(x: L * 0.8, y: 15))
        body.addCurve(to: CGPoint(x: 4, y: 0), control1: CGPoint(x: L * 0.8, y: -12), control2: CGPoint(x: L * 0.3, y: -14))
        ctx.saveGState(); ctx.addPath(body); ctx.clip()
        linGrad(ctx, [CGColor(red: 0.35, green: 0.48, blue: 0.25, alpha: 1), CGColor(red: 0.62, green: 0.7, blue: 0.4, alpha: 1),
                      CGColor(red: 0.95, green: 0.6, blue: 0.62, alpha: 1), CGColor(red: 0.95, green: 0.92, blue: 0.85, alpha: 1)],
                [0, 0.38, 0.55, 1], from: CGPoint(x: 0, y: 14), to: CGPoint(x: 0, y: -12))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.25, blue: 0.12, alpha: 0.75))
        for i in 0..<9 {
            let px = L * (0.22 + CGFloat(i) * 0.075), py = 6 + CGFloat((i * 5) % 7) - 1
            ctx.fillEllipse(in: CGRect(x: px, y: py, width: 2.6, height: 2.6))
        }
        ctx.restoreGState()
        ctx.addPath(body); ctx.setStrokeColor(CGColor(red: 0.2, green: 0.25, blue: 0.12, alpha: 1)); ctx.setLineWidth(1.1); ctx.strokePath()
        // dorsal fin
        ctx.setFillColor(CGColor(red: 0.4, green: 0.5, blue: 0.28, alpha: 1))
        ctx.move(to: CGPoint(x: L * 0.42, y: 13)); ctx.addLine(to: CGPoint(x: L * 0.5, y: 21)); ctx.addLine(to: CGPoint(x: L * 0.6, y: 13)); ctx.fillPath()
        // eye + mouth
        let e = CGPoint(x: L - 15, y: 4)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fillEllipse(in: CGRect(x: e.x - 4, y: e.y - 4, width: 8, height: 8))
        ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fillEllipse(in: CGRect(x: e.x - 1.2, y: e.y - 2, width: 3.5, height: 3.5))
        ctx.setStrokeColor(CGColor(gray: 0.1, alpha: 1)); ctx.setLineWidth(1.3)
        ctx.move(to: CGPoint(x: L - 1, y: -1)); ctx.addLine(to: CGPoint(x: L - 7, y: -3)); ctx.strokePath()
        ctx.move(to: CGPoint(x: L * 0.78, y: 9)); ctx.addQuadCurve(to: CGPoint(x: L * 0.78, y: -7), control: CGPoint(x: L * 0.73, y: 1)); ctx.strokePath()
    }

    func drawNoodle(_ ctx: CGContext, _ L: CGFloat, bend: CGFloat, color: RGB) {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: -10, y: 0))
        let endP = CGPoint(x: L, y: bend * L * 0.35)
        path.addQuadCurve(to: endP, control: CGPoint(x: L * 0.5, y: bend * L * 0.45))
        ctx.setLineCap(.round)
        let base = RGB(r: 1, g: 0.35, b: 0.75).mix(color, 0.25)
        ctx.setStrokeColor(base.mix(RGB(r: 0, g: 0, b: 0), 0.35).cg()); ctx.setLineWidth(19); ctx.addPath(path); ctx.strokePath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor(base.cg()); ctx.setLineWidth(16); ctx.addPath(path); ctx.strokePath()
        ctx.saveGState(); ctx.translateBy(x: 0, y: 4)
        ctx.setStrokeColor(RGB.white.mix(base, 0.35).cg(0.7)); ctx.setLineWidth(4); ctx.addPath(path); ctx.strokePath()
        ctx.restoreGState()
        // hollow end
        let ang = atan2(endP.y - bend * L * 0.45, endP.x - L * 0.5)
        ctx.saveGState(); ctx.translateBy(x: endP.x, y: endP.y); ctx.rotate(by: ang)
        ctx.setFillColor(base.mix(RGB(r: 0, g: 0, b: 0), 0.5).cg())
        ctx.fillEllipse(in: CGRect(x: -3, y: -6, width: 6, height: 12))
        ctx.restoreGState()
    }

    func drawPlasma(_ ctx: CGContext, _ L: CGFloat, color: RGB, now: Double) {
        let flick = 1 + 0.12 * sin(CGFloat(now) * 61) + 0.08 * sin(CGFloat(now) * 37)
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setLineCap(.round)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 22, color: color.cg(1))
        ctx.setStrokeColor(color.cg(0.55)); ctx.setLineWidth(15 * flick)
        ctx.move(to: CGPoint(x: 4, y: 0)); ctx.addLine(to: CGPoint(x: L, y: 0)); ctx.strokePath()
        ctx.restoreGState()
        ctx.setStrokeColor(color.mix(.white, 0.5).cg(1)); ctx.setLineWidth(8)
        ctx.move(to: CGPoint(x: 4, y: 0)); ctx.addLine(to: CGPoint(x: L, y: 0)); ctx.strokePath()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1)); ctx.setLineWidth(3.6)
        ctx.move(to: CGPoint(x: 4, y: 0)); ctx.addLine(to: CGPoint(x: L - 1, y: 0)); ctx.strokePath()
        ctx.setLineCap(.butt)
        let hilt = CGRect(x: -26, y: -5, width: 28, height: 10)
        ctx.saveGState(); ctx.addPath(CGPath(roundedRect: hilt, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)); ctx.clip()
        linGrad(ctx, [CGColor(gray: 0.85, alpha: 1), CGColor(gray: 0.45, alpha: 1), CGColor(gray: 0.2, alpha: 1)], [0, 0.5, 1],
                from: CGPoint(x: 0, y: 5), to: CGPoint(x: 0, y: -5))
        ctx.restoreGState()
        ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
        for x in stride(from: -22.0, through: -10.0, by: 4) { ctx.fill(CGRect(x: x, y: -5, width: 2, height: 10)) }
        ctx.setFillColor(CGColor(red: 1, green: 0.2, blue: 0.2, alpha: 1)); ctx.fillEllipse(in: CGRect(x: -6, y: 1, width: 3, height: 3))
    }

    func drawSpatula(_ ctx: CGContext, _ L: CGFloat) {
        let handle = CGRect(x: -22, y: -3.2, width: L * 0.6 + 22, height: 6.4)
        ctx.setFillColor(CGColor(gray: 0.12, alpha: 1))
        ctx.addPath(CGPath(roundedRect: handle, cornerWidth: 3.2, cornerHeight: 3.2, transform: nil)); ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setFillColor(CGColor(gray: 0.85, alpha: 1)); ctx.fillEllipse(in: CGRect(x: -19, y: -1.5, width: 3, height: 3))
        let head = CGMutablePath()
        head.move(to: CGPoint(x: L * 0.58, y: -3)); head.addLine(to: CGPoint(x: L * 0.66, y: -11))
        head.addLine(to: CGPoint(x: L, y: -12)); head.addLine(to: CGPoint(x: L, y: 12)); head.addLine(to: CGPoint(x: L * 0.66, y: 11))
        head.addLine(to: CGPoint(x: L * 0.58, y: 3)); head.closeSubpath()
        ctx.saveGState(); ctx.addPath(head); ctx.clip()
        linGrad(ctx, [CGColor(gray: 0.95, alpha: 1), CGColor(gray: 0.7, alpha: 1), CGColor(gray: 0.5, alpha: 1)], [0, 0.5, 1],
                from: CGPoint(x: 0, y: 12), to: CGPoint(x: 0, y: -12))
        ctx.restoreGState()
        ctx.addPath(head); ctx.setStrokeColor(CGColor(gray: 0.25, alpha: 1)); ctx.setLineWidth(1); ctx.strokePath()
        ctx.setFillColor(CGColor(gray: 0.2, alpha: 1))
        for y in [-6.0, 0.0, 6.0] {
            ctx.addPath(CGPath(roundedRect: CGRect(x: L * 0.7, y: y - 1.3, width: L * 0.25, height: 2.6), cornerWidth: 1.3, cornerHeight: 1.3, transform: nil))
        }
        ctx.fillPath()
    }

    // MARK: - effects

    func drawEffects(_ ctx: CGContext, _ fx: Effects, screen: CGRect) {
        let vis = screen.insetBy(dx: -100, dy: -100)
        for r in fx.rings where vis.contains(r.p) {
            let t = 1 - r.life / r.maxLife
            let rad = r.r0 + (r.r1 - r.r0) * (1 - pow(1 - t, 3))
            ctx.setStrokeColor(r.color.cg(1 - t)); ctx.setLineWidth(r.width * (1 - t) + 0.5)
            ctx.strokeEllipse(in: CGRect(x: r.p.x - rad, y: r.p.y - rad, width: 2 * rad, height: 2 * rad))
        }
        for q in fx.particles where vis.contains(q.p) {
            let a = clamp(q.life / q.maxLife * 1.5, 0, 1)
            switch q.kind {
            case .spark:
                ctx.setStrokeColor(q.color.cg(a)); ctx.setLineWidth(q.size); ctx.setLineCap(.round)
                ctx.move(to: q.p); ctx.addLine(to: q.p - q.v * 0.022); ctx.strokePath()
            case .pixel:
                ctx.setFillColor(q.color.cg(a))
                ctx.fill(CGRect(x: q.p.x.rounded() - q.size / 2, y: q.p.y.rounded() - q.size / 2, width: q.size, height: q.size))
            case .crumb, .confetti, .scale:
                ctx.saveGState(); ctx.translateBy(x: q.p.x, y: q.p.y); ctx.rotate(by: q.rot)
                ctx.setFillColor(q.color.cg(a))
                if q.kind == .confetti {
                    ctx.fill(CGRect(x: -q.size / 2, y: -q.size / 4 * abs(cos(q.rot * 1.7)), width: q.size, height: max(1, q.size / 2 * abs(cos(q.rot * 1.7)))))
                } else {
                    ctx.fillEllipse(in: CGRect(x: -q.size / 2, y: -q.size / 3, width: q.size, height: q.size * 0.66))
                }
                ctx.restoreGState()
            case .star:
                drawStar(ctx, center: q.p, r: q.size, color: q.color, rot: q.rot, alpha: a)
            case .bubble:
                ctx.setStrokeColor(q.color.cg(a * 0.9)); ctx.setLineWidth(1.4)
                ctx.strokeEllipse(in: CGRect(x: q.p.x - q.size, y: q.p.y - q.size, width: q.size * 2, height: q.size * 2))
            }
        }
        for t in fx.texts where vis.contains(t.p) {
            let age = t.maxLife - t.life
            let pop = 1 + 0.7 * max(0, 1 - age / 0.12)
            let a = clamp(t.life / (t.maxLife * 0.35), 0, 1)
            ctx.saveGState()
            ctx.translateBy(x: t.p.x, y: t.p.y); ctx.rotate(by: t.rot); ctx.scaleBy(x: pop, y: pop)
            ctx.setAlpha(a)
            drawText(t.text, center: .zero, font: Fonts.impact(t.size), color: t.color.ns, stroke: t.size * 0.2)
            ctx.restoreGState()
        }
    }

    func drawStar(_ ctx: CGContext, center c: CGPoint, r: CGFloat, color: RGB, rot: CGFloat, alpha: CGFloat = 1) {
        let p = CGMutablePath()
        for i in 0..<10 {
            let rr = i % 2 == 0 ? r : r * 0.45
            let a = rot + CGFloat(i) * .pi / 5 - .pi / 2
            let q = c + .polar(a, rr)
            if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        p.closeSubpath()
        ctx.addPath(p); ctx.setFillColor(color.cg(alpha)); ctx.fillPath()
        ctx.addPath(p); ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.6 * alpha)); ctx.setLineWidth(1); ctx.strokePath()
    }

    // MARK: - UI chrome

    @discardableResult
    func drawText(_ s: String, center: CGPoint, font: NSFont, color: NSColor, stroke: CGFloat = 0, strokeColor: NSColor = .black) -> CGSize {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let str = NSAttributedString(string: s, attributes: attrs)
        let size = str.size()
        let origin = CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
        if stroke > 0 {
            NSGraphicsContext.current?.cgContext.setLineJoin(.round)
            let pct = stroke / font.pointSize * 100
            let o = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor.clear, .strokeColor: strokeColor, .strokeWidth: pct])
            o.draw(at: origin)
        }
        str.draw(at: origin)
        return size
    }

    func drawPill(_ ctx: CGContext, text: String, center: CGPoint, font: NSFont, fg: NSColor, bg: CGColor) {
        let str = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: fg])
        let sz = str.size()
        let r = CGRect(x: center.x - sz.width / 2 - 12, y: center.y - sz.height / 2 - 5, width: sz.width + 24, height: sz.height + 10)
        ctx.setFillColor(bg)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil)); ctx.fillPath()
        str.draw(at: CGPoint(x: center.x - sz.width / 2, y: center.y - sz.height / 2))
    }

    func drawBubble(_ ctx: CGContext, text: String, anchor: CGPoint) {
        let font = Fonts.chalk(15)
        let para = NSMutableParagraphStyle(); para.alignment = .center
        let str = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black, .paragraphStyle: para])
        let maxW: CGFloat = 250
        let bound = str.boundingRect(with: CGSize(width: maxW, height: 400), options: [.usesLineFragmentOrigin])
        let w = ceil(bound.width) + 26, h = ceil(bound.height) + 18
        var r = CGRect(x: anchor.x - 20, y: anchor.y, width: w, height: h)
        if currentScreen != .infinite {
            r.origin.x = clamp(r.origin.x, currentScreen.minX + 10, currentScreen.maxX - w - 10)
            r.origin.y = min(r.origin.y, currentScreen.maxY - h - 40)
        }
        let p = CGMutablePath()
        p.addRoundedRect(in: r, cornerWidth: 14, cornerHeight: 14)
        let tx = clamp(anchor.x, r.minX + 18, r.maxX - 36)
        p.move(to: CGPoint(x: tx, y: r.minY + 1)); p.addLine(to: CGPoint(x: anchor.x - 8, y: anchor.y - 20)); p.addLine(to: CGPoint(x: tx + 18, y: r.minY + 1))
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 8, color: CGColor(gray: 0, alpha: 0.4))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.addPath(p); ctx.fillPath()
        ctx.restoreGState()
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1)); ctx.setLineWidth(2); ctx.addRoundedRectPath(r); ctx.strokePath()
        str.draw(with: CGRect(x: r.minX + 13, y: r.minY + 9, width: w - 26, height: h - 18), options: [.usesLineFragmentOrigin])
    }

    func drawBanner(_ ctx: CGContext, _ b: Banner, screen: CGRect) {
        let age = b.maxLife - b.life
        let inT = clamp(age / 0.22, 0, 1)
        let outT = clamp(b.life / 0.3, 0, 1)
        let ease = 1 - pow(1 - inT, 3)
        let alpha = outT
        let y = b.at.y + screen.height * 0.18
        let bandH: CGFloat = b.sub.isEmpty ? 96 : 132
        ctx.saveGState()
        ctx.setAlpha(alpha)
        // slanted band
        let bw = screen.width * ease
        let band = CGMutablePath()
        band.move(to: CGPoint(x: b.at.x - bw / 2, y: y - bandH / 2 - 10)); band.addLine(to: CGPoint(x: b.at.x + bw / 2, y: y - bandH / 2 + 10))
        band.addLine(to: CGPoint(x: b.at.x + bw / 2, y: y + bandH / 2 + 10)); band.addLine(to: CGPoint(x: b.at.x - bw / 2, y: y + bandH / 2 - 10))
        band.closeSubpath()
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.62)); ctx.addPath(band); ctx.fillPath()
        ctx.setStrokeColor(b.color.cg(0.9)); ctx.setLineWidth(3)
        ctx.move(to: CGPoint(x: b.at.x - bw / 2, y: y - bandH / 2 - 10)); ctx.addLine(to: CGPoint(x: b.at.x + bw / 2, y: y - bandH / 2 + 10))
        ctx.move(to: CGPoint(x: b.at.x - bw / 2, y: y + bandH / 2 - 10)); ctx.addLine(to: CGPoint(x: b.at.x + bw / 2, y: y + bandH / 2 + 10))
        ctx.strokePath()
        let scale = 1.6 - 0.6 * ease
        ctx.translateBy(x: b.at.x, y: y + (b.sub.isEmpty ? 0 : 16)); ctx.scaleBy(x: scale, y: scale); ctx.rotate(by: 0.02)
        var fs: CGFloat = 64
        while fs > 24 && NSAttributedString(string: b.text, attributes: [.font: Fonts.impact(fs)]).size().width > screen.width * 0.86 { fs -= 4 }
        drawText(b.text, center: .zero, font: Fonts.impact(fs), color: b.color.ns, stroke: 9)
        ctx.restoreGState()
        if !b.sub.isEmpty {
            ctx.saveGState(); ctx.setAlpha(alpha * ease)
            drawText(b.sub, center: CGPoint(x: b.at.x, y: y - 36), font: Fonts.rounded(21, .semibold), color: .white, stroke: 4)
            ctx.restoreGState()
        }
    }

    func drawCrashDialog(_ ctx: CGContext, _ d: CrashDialog, now: Double) {
        let age = now - d.start
        let inT = CGFloat(clamp(age / 0.25, 0, 1))
        let outT = CGFloat(clamp((3.3 - age) / 0.25, 0, 1))
        let s = (0.7 + 0.3 * (1 - pow(1 - inT, 3))) * (0.9 + 0.1 * outT)
        let w: CGFloat = 460, h: CGFloat = 196
        ctx.saveGState()
        ctx.setAlpha(min(inT, outT))
        ctx.translateBy(x: d.center.x, y: d.center.y); ctx.scaleBy(x: s, y: s)
        let r = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 40, color: CGColor(gray: 0, alpha: 0.55))
        ctx.setFillColor(CGColor(gray: 0.95, alpha: 0.98))
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 16, cornerHeight: 16, transform: nil)); ctx.fillPath()
        ctx.restoreGState()
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.15)); ctx.setLineWidth(1)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 16, cornerHeight: 16, transform: nil)); ctx.strokePath()
        // icon: a broken cursor
        let ic = CGPoint(x: r.minX + 52, y: r.maxY - 58)
        ctx.saveGState()
        ctx.translateBy(x: ic.x, y: ic.y); ctx.rotate(by: -0.25)
        drawArrowCursor(ctx, at: CGPoint(x: -8, y: 18), fill: .white, glow: RGB(r: 0, g: 0, b: 0), hurt: 0)
        ctx.setStrokeColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)); ctx.setLineWidth(3)
        ctx.move(to: CGPoint(x: -10, y: 8)); ctx.addLine(to: CGPoint(x: 0, y: 2)); ctx.addLine(to: CGPoint(x: -4, y: -4)); ctx.addLine(to: CGPoint(x: 8, y: -12))
        ctx.strokePath()
        ctx.restoreGState()
        let title = NSAttributedString(string: d.title, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .bold), .foregroundColor: NSColor(white: 0.08, alpha: 1)])
        title.draw(with: CGRect(x: r.minX + 96, y: r.maxY - 62, width: w - 120, height: 40), options: [.usesLineFragmentOrigin])
        let bodyText = d.body + (d.mine ? "\n\nYour cursor will reopen automatically. Probably." : "\n\nClick “Report…” to send a strongly worded letter.")
        let body = NSAttributedString(string: bodyText, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(white: 0.2, alpha: 1)])
        body.draw(with: CGRect(x: r.minX + 96, y: r.minY + 60, width: w - 120, height: 80), options: [.usesLineFragmentOrigin])
        // buttons
        let pressed = age > 2.6
        let labels = ["Ignore", "Report…", "Reopen"]
        var bx = r.maxX - 20
        for (i, l) in labels.enumerated().reversed() {
            let str = NSAttributedString(string: l, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium),
                                                                 .foregroundColor: i == 2 ? NSColor.white : NSColor(white: 0.1, alpha: 1)])
            let bw = str.size().width + 30
            let br = CGRect(x: bx - bw, y: r.minY + 16, width: bw, height: 28)
            ctx.setFillColor(i == 2 ? CGColor(red: 0.1, green: pressed ? 0.35 : 0.48, blue: pressed ? 0.8 : 1, alpha: 1) : CGColor(gray: 1, alpha: 1))
            ctx.addPath(CGPath(roundedRect: br, cornerWidth: 7, cornerHeight: 7, transform: nil)); ctx.fillPath()
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.12))
            ctx.addPath(CGPath(roundedRect: br, cornerWidth: 7, cornerHeight: 7, transform: nil)); ctx.strokePath()
            str.draw(at: CGPoint(x: br.minX + 15, y: br.minY + 5))
            bx = br.minX - 10
        }
        ctx.restoreGState()
    }

    func drawScoreboard(_ ctx: CGContext, _ s: CGRect, g: Game, now: Double) {
        let mine = RGB.palette(g.color), theirs = RGB.palette(g.enemyColor)
        let left = g.friendOnMyRight ? (g.name, g.myKills, mine) : (g.remote.state?.name ?? g.peerName, g.enemyKills, theirs)
        let right = g.friendOnMyRight ? (g.remote.state?.name ?? g.peerName, g.enemyKills, theirs) : (g.name, g.myKills, mine)
        let y = s.maxY - 64
        let f = Fonts.rounded(20, .heavy)
        let score = "\(left.1)  —  \(right.1)"
        let ls = NSAttributedString(string: left.0, attributes: [.font: f]).size().width
        let rs = NSAttributedString(string: right.0, attributes: [.font: f]).size().width
        let ss = NSAttributedString(string: score, attributes: [.font: Fonts.impact(30)]).size().width
        let total = ls + rs + ss + 110
        let r = CGRect(x: s.midX - total / 2, y: y - 22, width: total, height: 44)
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.62))
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 22, cornerHeight: 22, transform: nil)); ctx.fillPath()
        ctx.setFillColor(left.2.cg()); ctx.fillEllipse(in: CGRect(x: r.minX + 16, y: y - 7, width: 14, height: 14))
        ctx.setFillColor(right.2.cg()); ctx.fillEllipse(in: CGRect(x: r.maxX - 30, y: y - 7, width: 14, height: 14))
        drawText(left.0, center: CGPoint(x: r.minX + 40 + ls / 2, y: y), font: f, color: .white)
        drawText(score, center: CGPoint(x: r.minX + 55 + ls + ss / 2, y: y), font: Fonts.impact(30), color: RGB.yellow.ns, stroke: 4)
        drawText(right.0, center: CGPoint(x: r.maxX - 40 - rs / 2, y: y), font: f, color: .white)
        drawText("FIRST TO 5 IS CHAMPION OF THE DESKTOP", center: CGPoint(x: s.midX, y: y - 36), font: Fonts.rounded(11, .heavy), color: NSColor(white: 1, alpha: 0.85), stroke: 3)
    }

    func drawHints(_ ctx: CGContext, _ s: CGRect, g: Game) {
        guard g.mode != .free else { return }
        drawPill(ctx, text: "Swing the mouse to slash  •  Click: lunge  •  Hold right-click: block/parry  •  T: taunt  •  Esc: flee",
                 center: CGPoint(x: s.midX, y: s.minY + 34), font: Fonts.rounded(13, .semibold), fg: NSColor(white: 1, alpha: 0.92), bg: CGColor(gray: 0, alpha: 0.55))
    }

    func drawFeed(_ ctx: CGContext, _ s: CGRect, g: Game, now: Double) {
        guard !g.fx.feed.isEmpty, s.contains(CGPoint(x: g.myUnion.maxX - 1, y: s.midY)) || g.myScreens.count == 1 else { return }
        var y = s.maxY - 70
        for e in g.fx.feed.reversed() {
            let a = CGFloat(clamp((6 - (now - e.time)) / 0.5, 0, 1))
            ctx.saveGState(); ctx.setAlpha(a)
            let str = NSAttributedString(string: e.text, attributes: [.font: Fonts.rounded(13, .bold), .foregroundColor: NSColor.white])
            let w = str.size().width
            drawPill(ctx, text: e.text, center: CGPoint(x: s.maxX - 30 - w / 2, y: y), font: Fonts.rounded(13, .bold), fg: .white, bg: CGColor(red: 0.5, green: 0, blue: 0, alpha: 0.7))
            ctx.restoreGState()
            y -= 34
        }
    }
}

private extension CGContext {
    func addRoundedRectPath(_ r: CGRect) { addPath(CGPath(roundedRect: r, cornerWidth: 14, cornerHeight: 14, transform: nil)) }
}
