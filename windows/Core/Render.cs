// Port of Sources/Render.swift onto SkiaSharp. The canvas is flipped so every drawing call works in the game's
// y-up coordinates exactly like the CoreGraphics original; only text is drawn in a local un-flipped frame.
using SkiaSharp;

namespace Swordsor;

public static class Fonts
{
    static readonly Dictionary<string, SKTypeface> cache = new();
    static SKTypeface Face(string[] families, int weight)
    {
        var key = string.Join(",", families) + "@" + weight;
        lock (cache)
        {
            if (cache.TryGetValue(key, out var t)) return t;
            foreach (var f in families)
            {
                var tf = SKTypeface.FromFamilyName(f, new SKFontStyle(weight, 5, SKFontStyleSlant.Upright));
                if (tf != null && string.Equals(tf.FamilyName, f, StringComparison.OrdinalIgnoreCase)) { cache[key] = tf; return tf; }
            }
            var d = SKTypeface.FromFamilyName(null, new SKFontStyle(weight, 5, SKFontStyleSlant.Upright)) ?? SKTypeface.Default;
            cache[key] = d; return d;
        }
    }
    static readonly string[] impact = { "Impact", "Haettenschweiler", "Arial Black" };
    static readonly string[] rounded = { "Segoe UI", "SF Pro Rounded", "Arial Rounded MT Bold", "Helvetica Neue", "Arial" };
    static readonly string[] chalk = { "Comic Sans MS", "Chalkboard SE", "Segoe Print" };
    public const int Semibold = 600, Bold = 700, Heavy = 800, Black = 900;
    public static SKFont Impact(double s) => new(Face(impact, 400), (float)s) { Subpixel = true, Edging = SKFontEdging.Antialias };
    public static SKFont Rounded(double s, int w = Bold) => new(Face(rounded, w), (float)s) { Subpixel = true, Edging = SKFontEdging.Antialias };
    public static SKFont Chalk(double s) => new(Face(chalk, Bold), (float)s) { Subpixel = true, Edging = SKFontEdging.Antialias };

    /// Splits text into runs a typeface can actually draw (emoji etc. fall back to a system font).
    public static List<(string text, SKFont font)> Runs(string s, SKFont font)
    {
        var res = new List<(string, SKFont)>();
        if (string.IsNullOrEmpty(s)) return res;
        var sb = new System.Text.StringBuilder(); SKFont cur = font;
        foreach (var r in s.EnumerateRunes())
        {
            SKFont f = font;
            if (r.Value > 0x7F && !font.Typeface.ContainsGlyph(r.Value) && r.Value != 0xFE0F && r.Value != 0x200D)
            {
                var fb = SKFontManager.Default.MatchCharacter(font.Typeface.FamilyName, font.Typeface.FontStyle, null, r.Value);
                if (fb != null) f = new SKFont(fb, font.Size) { Subpixel = true, Edging = SKFontEdging.Antialias };
            }
            else if (r.Value == 0xFE0F || r.Value == 0x200D) f = cur;
            if (f.Typeface.FamilyName != cur.Typeface.FamilyName && sb.Length > 0) { res.Add((sb.ToString(), cur)); sb.Clear(); }
            cur = f; sb.Append(r.ToString());
        }
        if (sb.Length > 0) res.Add((sb.ToString(), cur));
        return res;
    }

    public static float Measure(string s, SKFont f) => Runs(s, f).Sum(r => Fonts.W(r.font, r.text));
    public static float W(SKFont f, string s) { using var p = new SKPaint(f); return p.MeasureText(s); }
    public static float LineHeight(SKFont f) { var m = f.Metrics; return m.Descent - m.Ascent + Math.Max(0, m.Leading); }

    public static List<string> Wrap(string s, SKFont f, float maxW)
    {
        var lines = new List<string>();
        foreach (var para in (s ?? "").Split('\n'))
        {
            var line = "";
            foreach (var w in para.Split(' '))
            {
                var t = line.Length == 0 ? w : line + " " + w;
                if (Measure(t, f) <= maxW || line.Length == 0) line = t;
                else { lines.Add(line); line = w; }
            }
            lines.Add(line);
        }
        return lines;
    }
}

public sealed class Renderer
{
    public readonly bool IsSnapshot;
    public Renderer(bool snapshot = false) { IsSnapshot = snapshot; }
    Rect currentScreen = Rect.Infinite;

    static SKColor C(RGB c, double a = 1) => new((byte)(M.Clamp(c.R, 0, 1) * 255), (byte)(M.Clamp(c.G, 0, 1) * 255), (byte)(M.Clamp(c.B, 0, 1) * 255), (byte)(M.Clamp(a, 0, 1) * 255));
    static SKColor Gray(double g, double a = 1) => C(new RGB(g, g, g), a);
    static SKPoint P(V2 v) => new((float)v.X, (float)v.Y);
    static SKPoint P(double x, double y) => new((float)x, (float)y);
    static SKRect R(double x, double y, double w, double h) => new((float)x, (float)y, (float)(x + w), (float)(y + h));
    static SKRect R(Rect r) => R(r.X, r.Y, r.W, r.H);

    static SKPaint Fill(SKColor c) => new() { Color = c, IsAntialias = true, Style = SKPaintStyle.Fill };
    static SKPaint Stroke(SKColor c, double w, SKStrokeCap cap = SKStrokeCap.Butt, SKStrokeJoin join = SKStrokeJoin.Miter)
        => new() { Color = c, IsAntialias = true, Style = SKPaintStyle.Stroke, StrokeWidth = (float)w, StrokeCap = cap, StrokeJoin = join };
    static SKImageFilter Shadow(double dx, double dy, double blur, SKColor c) => SKImageFilter.CreateDropShadow((float)dx, (float)dy, (float)(blur / 2), (float)(blur / 2), c);
    static SKShader Lin(V2 a, V2 b, SKColor[] cols, float[] locs) => SKShader.CreateLinearGradient(P(a), P(b), cols, locs, SKShaderTileMode.Clamp);

    /// Draws the part of `screen` that `view` covers into a canvas of view.W*scale × view.H*scale pixels.
    public void Draw(SKCanvas c, Rect view, Rect screen, Game g, float scale = 1)
    {
        c.Save();
        c.Scale(scale);
        c.Translate(0, (float)view.H);
        c.Scale(1, -1);
        c.Translate((float)-view.X, (float)-view.Y);
        DrawWorld(c, screen, g);
        c.Restore();
    }

    void DrawWorld(SKCanvas c, Rect screen, Game g)
    {
        currentScreen = screen;
        var now = g.Platform.Now;
        var shake = g.Fx.Shake;
        double sx = shake > 0.3 ? M.Rnd(-shake, shake) : 0, sy = shake > 0.3 ? M.Rnd(-shake, shake) : 0;

        var duelHere = IsDuelScreen(g, screen);
        if (duelHere) DrawVignette(c, screen);
        DrawEdgeEffects(c, screen, g, now);

        c.Save();
        c.Translate((float)sx, (float)sy);
        var rs = g.Remote.State;
        if (rs != null && g.Remote.Fresh(now) && rs.owner == g.Id)
            DrawFighter(c, g.Remote.Hand, g.Remote.Hilt, g.Remote.Tip, WeaponSpec.KindOf(rs.weapon), g.EnemyColor, rs.name, rs.hp, rs.dead, rs.blocking,
                rs.stunned, rs.lunging, rs.invuln, rs.taunt, g.Remote.Cosmetics, true, true, now);
        if (g.MyOwner == g.Id && (g.ShowIdleSword || g.Mode != Mode.free || g.Me.Dead))
        {
            var captured = g.Mode != Mode.free || IsSnapshot;
            DrawFighter(c, g.Me.Hand, g.Me.Hilt, g.Me.Tip, g.Me.Weapon, g.Color, g.Name, g.Me.Hp, g.Me.Dead, g.Me.Blocking, g.Me.Stunned(now), g.Me.Lunging(now),
                now < g.Me.InvulnUntil, g.TauntText, g.MyCos, captured, g.Mode != Mode.free || g.EnemyOnMyScreen, now);
        }
        DrawEffects(c, g.Fx, screen);
        c.Restore();

        if (duelHere) { DrawScoreboard(c, screen, g); DrawHints(c, screen, g); }
        DrawFeed(c, screen, g, now);
        foreach (var b in g.Fx.Banners) if (screen.Contains(b.At)) DrawBanner(c, b, screen);
        if (g.Fx.Flash > 0.02 && screen.Contains(g.Fx.FlashAt))
        {
            using var p = new SKPaint { Shader = SKShader.CreateRadialGradient(P(g.Fx.FlashAt), 420, new[] { Gray(1, g.Fx.Flash * 0.55), Gray(1, 0) }, null, SKShaderTileMode.Clamp) };
            c.DrawCircle(P(g.Fx.FlashAt), 420, p);
        }
    }

    public bool IsDuelScreen(Game g, Rect screen)
    {
        var now = g.Platform.Now;
        if (g.EnemyOnMyScreen && screen.Inset(-4, -4).Contains(g.Remote.Hand)) return true;
        if (g.Mode == Mode.duelHome && screen.Inset(-4, -4).Contains(g.Me.Hand)) return true;
        if (IsSnapshot && g.Remote.Fresh(now) && screen.Contains(g.Me.Hand)) return true;
        return false;
    }

    // MARK: backdrop

    void DrawVignette(SKCanvas c, Rect s)
    {
        using (var p = Fill(Gray(0, 0.06))) c.DrawRect(R(s), p);
        using var g = new SKPaint { Shader = SKShader.CreateRadialGradient(P(s.Center), (float)(Math.Max(s.W, s.H) * 0.62),
            new[] { Gray(0, 0), Gray(0, 0), new SKColor(64, 0, 0, 87) }, new[] { 0f, 0.55f, 1f }, SKShaderTileMode.Clamp) };
        c.DrawRect(R(s), g);
    }

    void DrawEdgeEffects(SKCanvas c, Rect s, Game g, double now)
    {
        var peer = g.Peer;
        if (peer == null || peer.IsBot) return;
        var u = g.MyUnion; var right = g.FriendOnMyRight;
        var edgeX = right ? u.MaxX : u.MinX;
        if ((right ? s.MaxX : s.MinX) != edgeX) return;
        double intensity = 0.3; string label = null;
        var rs = g.Remote.State;
        if (rs != null && g.Remote.Fresh(now) && rs.owner == peer.Id && peer.Screens.Length > 0)
        {
            var o = g.PeerUnion;
            var dist = right ? rs.hx - o.MinX : o.MaxX - rs.hx;
            var near = M.Clamp(1 - dist / 380, 0, 1);
            intensity = Math.Max(intensity, near);
            if (near > 0.25) label = $"{rs.name} is lurking…";
        }
        var col = RGB.PaletteColor(g.EnemyColor);
        var w = 22 + 70 * intensity;
        var rect = new Rect(right ? edgeX - w : edgeX, s.MinY, w, s.H);
        using (var p = new SKPaint { Shader = Lin(new V2(edgeX, 0), new V2(right ? edgeX - w : edgeX + w, 0), new[] { C(col, 0.75 * intensity), C(col, 0) }, null) })
            c.DrawRect(R(rect), p);
        if (label != null) DrawPill(c, "⚔️ " + label, new V2(right ? edgeX - 140 : edgeX + 140, s.MidY), Fonts.Rounded(15), SKColors.White, Gray(0, 0.6));
        if (g.Mode == Mode.away)
        {
            var y = M.Clamp(g.HomeAnchor.Y, s.MinY + 60, s.MaxY - 60);
            var text = right ? $"Your cursor is fighting on {peer.Name}'s computer  ➜" : $"⬅  Your cursor is fighting on {peer.Name}'s computer";
            var lw = Fonts.Measure(text, Fonts.Rounded(16)) + 24;
            var x = right ? edgeX - 24 - lw / 2 : edgeX + 24 + lw / 2;
            DrawPill(c, text, new V2(x, y + 16), Fonts.Rounded(16), SKColors.White, C(RGB.PaletteColor(g.Color), 0.85));
            DrawPill(c, "Esc = run away", new V2(x, y - 20), Fonts.Rounded(12, Fonts.Semibold), SKColors.White, Gray(0, 0.55));
        }
    }

    // MARK: fighters

    void DrawFighter(SKCanvas c, V2 hand, V2 hilt, V2 tip, WeaponKind weapon, int color, string name, double hp, bool dead, bool blocking, bool stunned,
        bool lunging, bool invuln, string taunt, Cosmetics cos, bool drawArrow, bool showHUD, double now)
    {
        var layered = invuln && !dead;
        if (layered) c.SaveLayer(new SKPaint { Color = Gray(1, ((int)(now * 14)) % 2 == 0 ? 0.35 : 0.9) });
        var col = RGB.PaletteColor(color);

        if (cos.Trail.Count > 1 && !dead)
        {
            var tc = weapon == WeaponKind.plasma ? col : (weapon == WeaponKind.baguette ? new RGB(1, 0.85, 0.5) : RGB.White);
            for (int i = 1; i < cos.Trail.Count; i++)
            {
                var a = cos.Trail[i - 1]; var b = cos.Trail[i];
                var age = (now - b.t) / 0.11;
                using var path = new SKPath();
                path.MoveTo(P(a.hilt)); path.LineTo(P(a.tip)); path.LineTo(P(b.tip)); path.LineTo(P(b.hilt)); path.Close();
                using var p = Fill(C(tc, 0.32 * (1 - age)));
                c.DrawPath(path, p);
            }
        }

        if (blocking && !dead)
        {
            using var p = Stroke(C(RGB.Cyan, 0.55), 3);
            p.ImageFilter = Shadow(0, 0, 12, C(RGB.Cyan, 0.9));
            c.DrawCircle(P(hand), 34, p);
        }

        DrawWeapon(c, weapon, hilt, tip, cos.Bend, col, now, lunging);

        if (dead) DrawBeachball(c, hand, cos.Spin);
        else
        {
            if (drawArrow) DrawArrowCursor(c, hand, color == 0 ? RGB.White : RGB.White.Mix(col, 0.55), col, cos.HurtFlash);
            DrawEyes(c, drawArrow ? hand : hand + new V2(9, 3), cos, stunned);
            if (stunned)
                for (int i = 0; i < 3; i++)
                {
                    var a = now * 5 + i * 2.09;
                    DrawStar(c, hand + new V2(10 + Math.Cos(a) * 20, 34 + Math.Sin(a) * 6), 6, RGB.Yellow, a);
                }
        }

        if (showHUD && !dead)
        {
            const double barW = 70;
            var b0 = hand + new V2(10, -58);
            var frac = M.Clamp(hp / 100, 0, 1);
            var bg = new Rect(b0.X - barW / 2, b0.Y, barW, 8);
            using (var p = Fill(Gray(0, 0.6))) c.DrawRoundRect(R(bg.Inset(-2, -2)), 5, 5, p);
            var hc = frac > 0.5 ? new RGB(0.3, 0.9, 0.35) : (frac > 0.25 ? RGB.Yellow : RGB.Red);
            using (var p = Fill(C(hc))) c.DrawRoundRect(R(bg.X, bg.Y, Math.Max(4, barW * frac), 8), 4, 4, p);
            DrawText(c, name, b0 + new V2(0, -12), Fonts.Rounded(13), C(col.Mix(RGB.White, 0.35)), 5);
        }

        if (taunt != null && !dead) DrawBubble(c, taunt, hand + new V2(18, 68));
        if (layered) c.Restore();
    }

    void DrawArrowCursor(SKCanvas c, V2 h, RGB fill, RGB glow, double hurt)
    {
        const double s = 1.55;
        var pts = new (double, double)[] { (0, 0), (0, 17), (4, 13.2), (6.9, 19.8), (9.6, 18.7), (6.8, 12.2), (12.2, 12.2) };
        using var path = new SKPath();
        for (int i = 0; i < pts.Length; i++)
        {
            var q = P(h.X + pts[i].Item1 * s, h.Y - pts[i].Item2 * s);
            if (i == 0) path.MoveTo(q); else path.LineTo(q);
        }
        path.Close();
        using (var p = Fill(C(fill.Mix(RGB.Red, hurt * 0.8)))) { p.ImageFilter = Shadow(0, -2, 8, C(glow, 0.9)); c.DrawPath(path, p); }
        using (var p = Stroke(SKColors.Black, 1.6, join: SKStrokeJoin.Round)) c.DrawPath(path, p);
    }

    void DrawEyes(SKCanvas c, V2 h, Cosmetics cos, bool stunned)
    {
        var centers = new[] { h + new V2(5.5, -11), h + new V2(13.5, -15) };
        for (int i = 0; i < 2; i++)
        {
            var e = centers[i];
            double r = i == 0 ? 5.8 : 6.6;
            using (var p = Fill(SKColors.White)) c.DrawCircle(P(e), (float)r, p);
            using (var p = Stroke(SKColors.Black, 1.3)) c.DrawCircle(P(e), (float)r, p);
            if (stunned)
            {
                using var p = Stroke(SKColors.Black, 1.6);
                c.DrawLine(P(e + new V2(-2.6, -2.6)), P(e + new V2(2.6, 2.6)), p);
                c.DrawLine(P(e + new V2(-2.6, 2.6)), P(e + new V2(2.6, -2.6)), p);
            }
            else
            {
                var q = e + cos.Pupils[i] * (r / 6.6);
                var pr = r * 0.45;
                using (var p = Fill(SKColors.Black)) c.DrawCircle(P(q), (float)pr, p);
                using (var p = Fill(Gray(1, 0.9))) c.DrawOval(R(q.X - pr * 0.2, q.Y + pr * 0.15, pr * 0.55, pr * 0.55), p);
            }
        }
    }

    void DrawBeachball(SKCanvas c, V2 ctr, double spin)
    {
        const double r = 22;
        var cols = new[] { new RGB(0.98, 0.2, 0.3), new RGB(1, 0.55, 0.1), new RGB(1, 0.88, 0.15), new RGB(0.25, 0.85, 0.3), new RGB(0.15, 0.6, 1), new RGB(0.6, 0.3, 0.95) };
        var oval = R(ctr.X - r, ctr.Y - r, 2 * r, 2 * r);
        using (var p = Fill(SKColors.White)) { p.ImageFilter = Shadow(0, -3, 10, Gray(0, 0.5)); c.DrawOval(oval, p); }
        for (int i = 0; i < 12; i++)
        {
            var a0 = -spin + i * Math.PI / 6;
            using var path = new SKPath();
            path.MoveTo(P(ctr));
            path.ArcTo(oval, (float)(a0 * 180 / Math.PI), (float)((Math.PI / 6 + 0.01) * 180 / Math.PI), false);
            path.Close();
            using var p = Fill(C(cols[i % 6]));
            c.DrawPath(path, p);
        }
        using (var p = new SKPaint { IsAntialias = true, Shader = SKShader.CreateTwoPointConicalGradient(P(ctr + new V2(-7, 8)), 0, P(ctr), (float)r,
            new[] { Gray(1, 0.55), Gray(1, 0), Gray(0, 0.25) }, new[] { 0f, 0.5f, 1f }, SKShaderTileMode.Clamp) })
            c.DrawOval(oval, p);
        using (var p = Stroke(Gray(0, 0.8), 1.5)) c.DrawOval(oval, p);
        using var x = Stroke(SKColors.Black, 2.6, SKStrokeCap.Round);
        foreach (var ex in new[] { -7.0, 7.0 })
        {
            var e = ctr + new V2(ex, 4);
            c.DrawLine(P(e + new V2(-3.5, -3.5)), P(e + new V2(3.5, 3.5)), x);
            c.DrawLine(P(e + new V2(-3.5, 3.5)), P(e + new V2(3.5, -3.5)), x);
        }
        using var mouth = new SKPath();
        mouth.MoveTo(P(ctr + new V2(-6, -8))); mouth.QuadTo(P(ctr + new V2(0, -4)), P(ctr + new V2(6, -8)));
        c.DrawPath(mouth, x);
    }

    // MARK: weapons

    void DrawWeapon(SKCanvas c, WeaponKind w, V2 hilt, V2 tip, double bend, RGB color, double now, bool lunging)
    {
        var d = tip - hilt; var len = d.Len;
        if (len <= 2) return;
        c.Save();
        c.Translate((float)hilt.X, (float)hilt.Y);
        c.RotateRadians((float)d.Angle);
        // the CoreGraphics shadow offset lives in screen space; undo the rotation so it always falls down-right
        var sh = V2.Polar(-d.Angle, 1);
        var so = new V2(2 * sh.X - (-3) * sh.Y, 2 * sh.Y + (-3) * sh.X);
        var shadow = Shadow(so.X, so.Y, 5, Gray(0, 0.35));
        switch (w)
        {
            case WeaponKind.longsword: DrawLongsword(c, len, shadow); break;
            case WeaponKind.baguette: DrawBaguette(c, len, shadow); break;
            case WeaponKind.trout: DrawTrout(c, len, now, shadow); break;
            case WeaponKind.noodle: DrawNoodle(c, len, bend, color, shadow); break;
            case WeaponKind.plasma: DrawPlasma(c, len, color, now); break;
            case WeaponKind.spatula: DrawSpatula(c, len, shadow); break;
        }
        if (lunging)
        {
            using var p = Stroke(Gray(1, 0.7), 2);
            for (int i = 0; i < 4; i++) { var y = (i - 2) * 9 + 4; c.DrawLine(P(len * 0.2, y), P(len * 0.6, y), p); }
        }
        c.Restore();
    }

    void DrawLongsword(SKCanvas c, double L, SKImageFilter shadow)
    {
        using var blade = new SKPath();
        blade.MoveTo(P(3, -5.2)); blade.LineTo(P(L - 17, -4.2)); blade.LineTo(P(L, 0)); blade.LineTo(P(L - 17, 4.2)); blade.LineTo(P(3, 5.2)); blade.Close();
        using (var p = Fill(Gray(0.8))) { p.ImageFilter = shadow; c.DrawPath(blade, p); }
        using (var p = new SKPaint { IsAntialias = true, Shader = Lin(new V2(0, 5), new V2(0, -5), new[] { Gray(0.98), Gray(0.82), Gray(0.55) }, new[] { 0f, 0.45f, 1f }) }) c.DrawPath(blade, p);
        using (var p = Stroke(Gray(0.25), 1)) c.DrawPath(blade, p);
        using (var p = Stroke(Gray(0.5, 0.8), 1.3)) c.DrawLine(P(8, 0), P(L * 0.68, 0), p);
        using (var p = Fill(C(new RGB(0.36, 0.2, 0.1)))) c.DrawRect(R(-19, -3.6, 18, 7.2), p);
        using (var p = Stroke(C(new RGB(0.6, 0.38, 0.2)), 1.2))
            for (double x = -17; x <= -3; x += 3.5) c.DrawLine(P(x, -3.6), P(x + 2.5, 3.6), p);
        var gold0 = C(new RGB(1, 0.9, 0.45)); var gold1 = C(new RGB(0.78, 0.55, 0.12));
        var guardRect = R(-3, -16, 6, 32);
        using (var p = new SKPaint { IsAntialias = true, Shader = Lin(new V2(-3, 0), new V2(3, 0), new[] { gold0, gold1 }, null) }) c.DrawRoundRect(guardRect, 3, 3, p);
        using (var p = Stroke(C(new RGB(0.45, 0.3, 0.05)), 1)) c.DrawRoundRect(guardRect, 3, 3, p);
        using (var p = Fill(gold1)) c.DrawOval(R(-26, -5, 10, 10), p);
        using (var p = Fill(gold0)) c.DrawOval(R(-24, -1, 4, 4), p);
    }

    void DrawBaguette(SKCanvas c, double L, SKImageFilter shadow)
    {
        var r = R(-14, -7.5, L + 14, 15);
        using (var p = Fill(C(new RGB(0.8, 0.52, 0.2)))) { p.ImageFilter = shadow; c.DrawRoundRect(r, 7.5f, 7.5f, p); }
        using (var p = new SKPaint { IsAntialias = true, Shader = Lin(new V2(0, 7.5), new V2(0, -7.5),
            new[] { C(new RGB(0.98, 0.78, 0.42)), C(new RGB(0.85, 0.55, 0.2)), C(new RGB(0.55, 0.3, 0.08)) }, new[] { 0f, 0.5f, 1f }) }) c.DrawRoundRect(r, 7.5f, 7.5f, p);
        using (var p = Stroke(C(new RGB(0.45, 0.25, 0.05)), 1)) c.DrawRoundRect(r, 7.5f, 7.5f, p);
        using var cut = Fill(C(new RGB(1, 0.93, 0.7), 0.9));
        for (double x = 4; x < L - 14; x += 19)
        {
            c.Save(); c.Translate((float)(x + 7), 0.5f); c.RotateRadians(0.45f);
            c.DrawOval(R(-8, -2, 16, 4), cut);
            c.Restore();
        }
    }

    void DrawTrout(SKCanvas c, double L, double now, SKImageFilter shadow)
    {
        var wig = Math.Sin(now * 18) * 0.22;
        c.Save(); c.RotateRadians((float)wig);
        using (var tail = new SKPath())
        {
            tail.MoveTo(P(6, 0)); tail.LineTo(P(-16, 12)); tail.QuadTo(P(-8, 0), P(-16, -12)); tail.Close();
            using var p = Fill(C(new RGB(0.45, 0.55, 0.3))); p.ImageFilter = shadow;
            c.DrawPath(tail, p);
        }
        c.Restore();
        using var body = new SKPath();
        body.MoveTo(P(4, 0));
        body.CubicTo(P(L * 0.3, 18), P(L * 0.8, 15), P(L, 1));
        body.CubicTo(P(L * 0.8, -12), P(L * 0.3, -14), P(4, 0));
        using (var p = new SKPaint { IsAntialias = true, Shader = Lin(new V2(0, 14), new V2(0, -12),
            new[] { C(new RGB(0.35, 0.48, 0.25)), C(new RGB(0.62, 0.7, 0.4)), C(new RGB(0.95, 0.6, 0.62)), C(new RGB(0.95, 0.92, 0.85)) }, new[] { 0f, 0.38f, 0.55f, 1f }) })
            c.DrawPath(body, p);
        c.Save(); c.ClipPath(body, antialias: true);
        using (var p = Fill(C(new RGB(0.2, 0.25, 0.12), 0.75)))
            for (int i = 0; i < 9; i++) c.DrawOval(R(L * (0.22 + i * 0.075), 6 + ((i * 5) % 7) - 1, 2.6, 2.6), p);
        c.Restore();
        using (var p = Stroke(C(new RGB(0.2, 0.25, 0.12)), 1.1)) c.DrawPath(body, p);
        using (var fin = new SKPath())
        {
            fin.MoveTo(P(L * 0.42, 13)); fin.LineTo(P(L * 0.5, 21)); fin.LineTo(P(L * 0.6, 13)); fin.Close();
            using var p = Fill(C(new RGB(0.4, 0.5, 0.28))); c.DrawPath(fin, p);
        }
        var e = new V2(L - 15, 4);
        using (var p = Fill(SKColors.White)) c.DrawCircle(P(e), 4, p);
        using (var p = Fill(SKColors.Black)) c.DrawOval(R(e.X - 1.2, e.Y - 2, 3.5, 3.5), p);
        using var ln = Stroke(Gray(0.1), 1.3);
        c.DrawLine(P(L - 1, -1), P(L - 7, -3), ln);
        using var gill = new SKPath();
        gill.MoveTo(P(L * 0.78, 9)); gill.QuadTo(P(L * 0.73, 1), P(L * 0.78, -7));
        c.DrawPath(gill, ln);
    }

    void DrawNoodle(SKCanvas c, double L, double bend, RGB color, SKImageFilter shadow)
    {
        using var path = new SKPath();
        path.MoveTo(P(-10, 0));
        var endP = new V2(L, bend * L * 0.35);
        path.QuadTo(P(L * 0.5, bend * L * 0.45), P(endP));
        var bse = new RGB(1, 0.35, 0.75).Mix(color, 0.25);
        using (var p = Stroke(C(bse.Mix(RGB.Black, 0.35)), 19, SKStrokeCap.Round)) { p.ImageFilter = shadow; c.DrawPath(path, p); }
        using (var p = Stroke(C(bse), 16, SKStrokeCap.Round)) c.DrawPath(path, p);
        c.Save(); c.Translate(0, 4);
        using (var p = Stroke(C(RGB.White.Mix(bse, 0.35), 0.7), 4, SKStrokeCap.Round)) c.DrawPath(path, p);
        c.Restore();
        var ang = Math.Atan2(endP.Y - bend * L * 0.45, endP.X - L * 0.5);
        c.Save(); c.Translate((float)endP.X, (float)endP.Y); c.RotateRadians((float)ang);
        using (var p = Fill(C(bse.Mix(RGB.Black, 0.5)))) c.DrawOval(R(-3, -6, 6, 12), p);
        c.Restore();
    }

    void DrawPlasma(SKCanvas c, double L, RGB color, double now)
    {
        var flick = 1 + 0.12 * Math.Sin(now * 61) + 0.08 * Math.Sin(now * 37);
        using (var p = Stroke(C(color, 0.55), 15 * flick, SKStrokeCap.Round)) { p.ImageFilter = Shadow(0, 0, 22, C(color)); c.DrawLine(P(4, 0), P(L, 0), p); }
        using (var p = Stroke(C(color.Mix(RGB.White, 0.5)), 8, SKStrokeCap.Round)) c.DrawLine(P(4, 0), P(L, 0), p);
        using (var p = Stroke(SKColors.White, 3.6, SKStrokeCap.Round)) c.DrawLine(P(4, 0), P(L - 1, 0), p);
        var hilt = R(-26, -5, 28, 10);
        using (var p = new SKPaint { IsAntialias = true, Shader = Lin(new V2(0, 5), new V2(0, -5), new[] { Gray(0.85), Gray(0.45), Gray(0.2) }, new[] { 0f, 0.5f, 1f }) })
            c.DrawRoundRect(hilt, 2.5f, 2.5f, p);
        using (var p = Fill(Gray(0.1))) for (double x = -22; x <= -10; x += 4) c.DrawRect(R(x, -5, 2, 10), p);
        using (var p = Fill(C(new RGB(1, 0.2, 0.2)))) c.DrawOval(R(-6, 1, 3, 3), p);
    }

    void DrawSpatula(SKCanvas c, double L, SKImageFilter shadow)
    {
        var handle = R(-22, -3.2, L * 0.6 + 22, 6.4);
        using (var p = Fill(Gray(0.12))) { p.ImageFilter = shadow; c.DrawRoundRect(handle, 3.2f, 3.2f, p); }
        using (var p = Fill(Gray(0.85))) c.DrawOval(R(-19, -1.5, 3, 3), p);
        using var head = new SKPath();
        head.MoveTo(P(L * 0.58, -3)); head.LineTo(P(L * 0.66, -11)); head.LineTo(P(L, -12)); head.LineTo(P(L, 12)); head.LineTo(P(L * 0.66, 11)); head.LineTo(P(L * 0.58, 3)); head.Close();
        using (var p = new SKPaint { IsAntialias = true, Shader = Lin(new V2(0, 12), new V2(0, -12), new[] { Gray(0.95), Gray(0.7), Gray(0.5) }, new[] { 0f, 0.5f, 1f }) }) c.DrawPath(head, p);
        using (var p = Stroke(Gray(0.25), 1)) c.DrawPath(head, p);
        using (var p = Fill(Gray(0.2))) foreach (var y in new[] { -6.0, 0, 6 }) c.DrawRoundRect(R(L * 0.7, y - 1.3, L * 0.25, 2.6), 1.3f, 1.3f, p);
    }

    // MARK: effects

    void DrawEffects(SKCanvas c, Effects fx, Rect screen)
    {
        var vis = screen.Inset(-100, -100);
        foreach (var r in fx.Rings)
        {
            if (!vis.Contains(r.P)) continue;
            var t = 1 - r.Life / r.MaxLife;
            var rad = r.R0 + (r.R1 - r.R0) * (1 - Math.Pow(1 - t, 3));
            using var p = Stroke(C(r.Color, 1 - t), r.Width * (1 - t) + 0.5);
            c.DrawCircle(P(r.P), (float)rad, p);
        }
        using var fill = new SKPaint { IsAntialias = true, Style = SKPaintStyle.Fill };
        using var line = new SKPaint { IsAntialias = true, Style = SKPaintStyle.Stroke, StrokeCap = SKStrokeCap.Round };
        foreach (var q in fx.Particles)
        {
            if (!vis.Contains(q.P)) continue;
            var a = M.Clamp(q.Life / q.MaxLife * 1.5, 0, 1);
            switch (q.Kind)
            {
                case PKind.spark:
                    line.Color = C(q.Color, a); line.StrokeWidth = (float)q.Size;
                    c.DrawLine(P(q.P), P(q.P - q.V * 0.022), line);
                    break;
                case PKind.pixel:
                    fill.Color = C(q.Color, a);
                    c.DrawRect(R(Math.Round(q.P.X) - q.Size / 2, Math.Round(q.P.Y) - q.Size / 2, q.Size, q.Size), fill);
                    break;
                case PKind.crumb: case PKind.confetti: case PKind.scale:
                    c.Save(); c.Translate(P(q.P)); c.RotateRadians((float)q.Rot);
                    fill.Color = C(q.Color, a);
                    if (q.Kind == PKind.confetti)
                    {
                        var k = Math.Abs(Math.Cos(q.Rot * 1.7));
                        c.DrawRect(R(-q.Size / 2, -q.Size / 4 * k, q.Size, Math.Max(1, q.Size / 2 * k)), fill);
                    }
                    else c.DrawOval(R(-q.Size / 2, -q.Size / 3, q.Size, q.Size * 0.66), fill);
                    c.Restore();
                    break;
                case PKind.star: DrawStar(c, q.P, q.Size, q.Color, q.Rot, a); break;
                case PKind.bubble:
                    line.Color = C(q.Color, a * 0.9); line.StrokeWidth = 1.4f;
                    c.DrawCircle(P(q.P), (float)q.Size, line);
                    break;
            }
        }
        foreach (var t in fx.Texts)
        {
            if (!vis.Contains(t.P)) continue;
            var age = t.MaxLife - t.Life;
            var pop = 1 + 0.7 * Math.Max(0, 1 - age / 0.12);
            var a = M.Clamp(t.Life / (t.MaxLife * 0.35), 0, 1);
            c.Save();
            c.Translate(P(t.P)); c.RotateRadians((float)t.Rot); c.Scale((float)pop);
            DrawText(c, t.Text, V2.Zero, Fonts.Impact(t.Size), C(t.Color, a), t.Size * 0.2, Gray(0, a));
            c.Restore();
        }
    }

    void DrawStar(SKCanvas c, V2 ctr, double r, RGB color, double rot, double alpha = 1)
    {
        using var p = new SKPath();
        for (int i = 0; i < 10; i++)
        {
            var rr = i % 2 == 0 ? r : r * 0.45;
            var a = rot + i * Math.PI / 5 - Math.PI / 2;
            var q = ctr + V2.Polar(a, rr);
            if (i == 0) p.MoveTo(P(q)); else p.LineTo(P(q));
        }
        p.Close();
        using (var f = Fill(C(color, alpha))) c.DrawPath(p, f);
        using (var s = Stroke(Gray(0, 0.6 * alpha), 1)) c.DrawPath(p, s);
    }

    // MARK: text + UI chrome

    /// Draws one line centred on `center` (y-up world coords). Returns its size.
    public (float w, float h) DrawText(SKCanvas c, string s, V2 center, SKFont font, SKColor color, double stroke = 0, SKColor? strokeColor = null)
    {
        var runs = Fonts.Runs(s, font);
        var w = runs.Sum(r => Fonts.W(r.font, r.text));
        var h = Fonts.LineHeight(font);
        c.Save();
        c.Translate((float)center.X, (float)center.Y);
        c.Scale(1, -1);
        var baseline = -h / 2 - font.Metrics.Ascent;
        if (stroke > 0)
        {
            using var sp = new SKPaint { IsAntialias = true, Style = SKPaintStyle.Stroke, StrokeWidth = (float)stroke, StrokeJoin = SKStrokeJoin.Round, Color = strokeColor ?? SKColors.Black };
            float x = -w / 2;
            foreach (var r in runs) { c.DrawText(r.text, x, baseline, r.font, sp); x += Fonts.W(r.font, r.text); }
        }
        using (var fp = new SKPaint { IsAntialias = true, Color = color })
        {
            float x = -w / 2;
            foreach (var r in runs) { c.DrawText(r.text, x, baseline, r.font, fp); x += Fonts.W(r.font, r.text); }
        }
        c.Restore();
        return (w, h);
    }

    /// Draws one line with its top-left at (x, top) in world coords.
    void DrawTextTopLeft(SKCanvas c, string s, double x, double top, SKFont font, SKColor color)
    {
        var w = Fonts.Measure(s, font); var h = Fonts.LineHeight(font);
        DrawText(c, s, new V2(x + w / 2, top - h / 2), font, color);
    }

    void DrawPill(SKCanvas c, string text, V2 center, SKFont font, SKColor fg, SKColor bg)
    {
        var w = Fonts.Measure(text, font); var h = Fonts.LineHeight(font);
        var r = R(center.X - w / 2 - 12, center.Y - h / 2 - 5, w + 24, h + 10);
        using (var p = Fill(bg)) c.DrawRoundRect(r, r.Height / 2, r.Height / 2, p);
        DrawText(c, text, center, font, fg);
    }

    void DrawBubble(SKCanvas c, string text, V2 anchor)
    {
        var font = Fonts.Chalk(15);
        var lines = Fonts.Wrap(text, font, 250);
        var lh = Fonts.LineHeight(font);
        var tw = lines.Max(l => Fonts.Measure(l, font));
        var w = Math.Ceiling(tw) + 26; var h = Math.Ceiling(lh * lines.Count) + 18;
        var r = new Rect(anchor.X - 20, anchor.Y, w, h);
        if (!currentScreen.IsInfinite)
        {
            r.X = M.Clamp(r.X, currentScreen.MinX + 10, currentScreen.MaxX - w - 10);
            r.Y = Math.Min(r.Y, currentScreen.MaxY - h - 40);
        }
        using var path = new SKPath();
        path.AddRoundRect(R(r), 14, 14);
        var tx = M.Clamp(anchor.X, r.MinX + 18, r.MaxX - 36);
        path.MoveTo(P(tx, r.MinY + 1)); path.LineTo(P(anchor.X - 8, anchor.Y - 20)); path.LineTo(P(tx + 18, r.MinY + 1)); path.Close();
        using (var p = Fill(SKColors.White)) { p.ImageFilter = Shadow(0, -3, 8, Gray(0, 0.4)); c.DrawPath(path, p); }
        using (var p = Stroke(SKColors.Black, 2)) c.DrawRoundRect(R(r), 14, 14, p);
        var top = r.MaxY - 9;
        foreach (var l in lines) { DrawText(c, l, new V2(r.MidX, top - lh / 2), font, SKColors.Black); top -= lh; }
    }

    void DrawBanner(SKCanvas c, Banner b, Rect screen)
    {
        var age = b.MaxLife - b.Life;
        var inT = M.Clamp(age / 0.22, 0, 1);
        var outT = M.Clamp(b.Life / 0.3, 0, 1);
        var ease = 1 - Math.Pow(1 - inT, 3);
        var y = b.At.Y + screen.H * 0.18;
        double bandH = string.IsNullOrEmpty(b.Sub) ? 96 : 132;
        c.SaveLayer(new SKPaint { Color = Gray(1, outT) });
        var bw = screen.W * ease;
        using (var band = new SKPath())
        {
            band.MoveTo(P(b.At.X - bw / 2, y - bandH / 2 - 10)); band.LineTo(P(b.At.X + bw / 2, y - bandH / 2 + 10));
            band.LineTo(P(b.At.X + bw / 2, y + bandH / 2 + 10)); band.LineTo(P(b.At.X - bw / 2, y + bandH / 2 - 10)); band.Close();
            using (var p = Fill(Gray(0, 0.62))) c.DrawPath(band, p);
            using var s = Stroke(C(b.Color, 0.9), 3);
            c.DrawLine(P(b.At.X - bw / 2, y - bandH / 2 - 10), P(b.At.X + bw / 2, y - bandH / 2 + 10), s);
            c.DrawLine(P(b.At.X - bw / 2, y + bandH / 2 - 10), P(b.At.X + bw / 2, y + bandH / 2 + 10), s);
        }
        c.Save();
        var scale = 1.6 - 0.6 * ease;
        c.Translate((float)b.At.X, (float)(y + (string.IsNullOrEmpty(b.Sub) ? 0 : 16))); c.Scale((float)scale); c.RotateRadians(0.02f);
        double fs = 64;
        while (fs > 24 && Fonts.Measure(b.Text, Fonts.Impact(fs)) > screen.W * 0.86) fs -= 4;
        DrawText(c, b.Text, V2.Zero, Fonts.Impact(fs), C(b.Color), 9);
        c.Restore();
        if (!string.IsNullOrEmpty(b.Sub))
            DrawText(c, b.Sub, new V2(b.At.X, y - 36), Fonts.Rounded(21, Fonts.Semibold), Gray(1, ease), 4, Gray(0, ease));
        c.Restore();
    }

    void DrawScoreboard(SKCanvas c, Rect s, Game g)
    {
        var mine = RGB.PaletteColor(g.Color); var theirs = RGB.PaletteColor(g.EnemyColor);
        var them = g.Remote.State?.name ?? g.PeerName;
        var left = g.FriendOnMyRight ? (g.Name, g.MyKills, mine) : (them, g.EnemyKills, theirs);
        var right = g.FriendOnMyRight ? (them, g.EnemyKills, theirs) : (g.Name, g.MyKills, mine);
        var y = s.MaxY - 64;
        var f = Fonts.Rounded(20, Fonts.Heavy);
        var score = $"{left.Item2}  —  {right.Item2}";
        var ls = Fonts.Measure(left.Item1, f); var rs = Fonts.Measure(right.Item1, f); var ss = Fonts.Measure(score, Fonts.Impact(30));
        var total = ls + rs + ss + 110;
        var r = new Rect(s.MidX - total / 2, y - 22, total, 44);
        using (var p = Fill(Gray(0, 0.62))) c.DrawRoundRect(R(r), 22, 22, p);
        using (var p = Fill(C(left.Item3))) c.DrawOval(R(r.MinX + 16, y - 7, 14, 14), p);
        using (var p = Fill(C(right.Item3))) c.DrawOval(R(r.MaxX - 30, y - 7, 14, 14), p);
        DrawText(c, left.Item1, new V2(r.MinX + 40 + ls / 2, y), f, SKColors.White);
        DrawText(c, score, new V2(r.MinX + 55 + ls + ss / 2, y), Fonts.Impact(30), C(RGB.Yellow), 4);
        DrawText(c, right.Item1, new V2(r.MaxX - 40 - rs / 2, y), f, SKColors.White);
        DrawText(c, "FIRST TO 5 IS CHAMPION OF THE DESKTOP", new V2(s.MidX, y - 36), Fonts.Rounded(11, Fonts.Heavy), Gray(1, 0.85), 3);
    }

    void DrawHints(SKCanvas c, Rect s, Game g)
    {
        if (g.Mode == Mode.free) return;
        DrawPill(c, $"Swing the mouse to slash  •  Click: lunge  •  Hold right-click: block/parry  •  T: taunt  •  Esc: {(g.Bot != null ? "quit practice" : "flee")}",
            new V2(s.MidX, s.MinY + 34), Fonts.Rounded(13, Fonts.Semibold), Gray(1, 0.92), Gray(0, 0.55));
    }

    /// Death messages as a chat column on the right edge: newest at the bottom, slides in, fades out.
    void DrawFeed(SKCanvas c, Rect s, Game g, double now)
    {
        if (g.Fx.Feed.Count == 0) return;
        if (!(s.Contains(new V2(g.MyUnion.MaxX - 1, s.MidY)) || g.MyScreens.Length == 1)) return;
        var right = s.MaxX - 22;
        const float maxText = 300;
        var headF = Fonts.Rounded(13, Fonts.Heavy); var withF = Fonts.Rounded(11, Fonts.Semibold); var bodyF = Fonts.Rounded(14, Fonts.Semibold);
        var layouts = new List<(KillFeedEntry e, List<string> body, double w, double h, double hh)>();
        foreach (var e in g.Fx.Feed)
        {
            var hw = Fonts.Measure(e.Killer, headF) + Fonts.Measure("  with " + e.Weapon, withF);
            var hh = Math.Ceiling(Fonts.LineHeight(headF));
            var body = Fonts.Wrap(e.Line, bodyF, maxText);
            var bw = body.Max(l => Fonts.Measure(l, bodyF));
            var w = Math.Ceiling(Math.Max(Math.Min(hw, maxText), bw)) + 28;
            var h = hh + Math.Ceiling(Fonts.LineHeight(bodyF) * body.Count) + 18;
            layouts.Add((e, body, w, h, hh));
        }
        const double gap = 10, avatar = 30;
        var total = layouts.Sum(l => l.h + gap);
        var top = s.MidY + total / 2 + 60;
        foreach (var l in layouts)
        {
            var age = now - l.e.Time;
            var fadeIn = M.Clamp(age / 0.22, 0, 1); var fadeOut = M.Clamp((9 - age) / 0.6, 0, 1);
            var ease = 1 - Math.Pow(1 - fadeIn, 3);
            var slide = (1 - ease) * 60;
            c.SaveLayer(new SKPaint { Color = Gray(1, Math.Min(fadeIn, fadeOut)) });
            var bx = right - avatar - 8 - l.w + slide;
            var r = new Rect(bx, top - l.h, l.w, l.h);
            using (var path = new SKPath())
            {
                path.AddRoundRect(R(r), 16, 16);
                path.MoveTo(P(r.MaxX - 6, r.MinY + 8)); path.LineTo(P(r.MaxX + 7, r.MinY + 2)); path.LineTo(P(r.MaxX - 2, r.MinY + 20)); path.Close();
                using var p = Fill(C(new RGB(0.12, 0.12, 0.15), 0.92)); p.ImageFilter = Shadow(0, -2, 8, Gray(0, 0.45));
                c.DrawPath(path, p);
            }
            if (l.e.IDied) using (var p = Stroke(C(new RGB(1, 0.3, 0.3), 0.95), 2)) c.DrawRoundRect(R(r.Inset(1, 1)), 15, 15, p);
            var ac = new Rect(right - avatar + slide, r.MinY, avatar, avatar);
            using (var p = Fill(C(RGB.PaletteColor(l.e.KillerColor)))) c.DrawOval(R(ac), p);
            using (var p = Stroke(Gray(1, 0.9), 2)) c.DrawOval(R(ac.Inset(1, 1)), p);
            DrawText(c, (l.e.Killer.Length > 0 ? l.e.Killer[..1] : "?").ToUpperInvariant(), ac.Center, Fonts.Rounded(15, Fonts.Heavy), SKColors.White);
            var tx = r.MinX + 14; var ty = r.MaxY - 9;
            DrawTextTopLeft(c, l.e.Killer, tx, ty, headF, C(RGB.PaletteColor(l.e.KillerColor)));
            DrawTextTopLeft(c, "  with " + l.e.Weapon, tx + Fonts.Measure(l.e.Killer, headF), ty - (Fonts.LineHeight(headF) - Fonts.LineHeight(withF)) * 0.7, withF, Gray(1, 0.55));
            ty -= l.hh;
            foreach (var line in l.body) { DrawTextTopLeft(c, line, tx, ty, bodyF, SKColors.White); ty -= Fonts.LineHeight(bodyF); }
            c.Restore();
            top -= l.h + gap;
        }
    }
}
