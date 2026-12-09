// Port of Sources/Effects.swift + Combat.swift
namespace Swordsor;

public struct RGB
{
    public double R, G, B;
    public RGB(double r, double g, double b) { R = r; G = g; B = b; }
    public static readonly RGB White = new(1, 1, 1), Yellow = new(1, 0.86, 0.2), Red = new(1, 0.25, 0.25),
        Orange = new(1, 0.55, 0.1), Cyan = new(0.3, 0.95, 1), Black = new(0, 0, 0);
    public static RGB PaletteColor(int i)
    {
        int n = Palette.Colors.Length; var c = Palette.Colors[((i % n) + n) % n];
        return new RGB(c.r, c.g, c.b);
    }
    public RGB Mix(RGB o, double t) => new(R + (o.R - R) * t, G + (o.G - G) * t, B + (o.B - B) * t);
}

public enum PKind { spark, pixel, crumb, confetti, star, bubble, scale }

public struct Particle
{
    public PKind Kind; public V2 P, V; public double Life, MaxLife, Size; public RGB Color;
    public double Rot, Spin, Gravity, Drag;
}

public sealed class FloatText { public string Text; public V2 P, V; public double Life, MaxLife, Size; public RGB Color; public double Rot; }
public sealed class Banner { public string Text, Sub; public double Life, MaxLife; public RGB Color; public V2 At; }
public struct Ring { public V2 P; public double Life, MaxLife, R0, R1; public RGB Color; public double Width; }

/// A death, shown as a chat message on the right edge.
public sealed class KillFeedEntry
{
    public string Killer; public int KillerColor; public string Weapon, Line; public bool IDied; public double Time;
}

public sealed class Effects
{
    public List<Particle> Particles = new();
    public List<FloatText> Texts = new();
    public List<Banner> Banners = new();
    public List<Ring> Rings = new();
    public List<KillFeedEntry> Feed = new();
    public double Shake, Flash;
    public V2 FlashAt;

    public bool IsBusy => Particles.Count > 0 || Texts.Count > 0 || Banners.Count > 0 || Rings.Count > 0 || Feed.Count > 0 || Shake > 0.2 || Flash > 0.01;

    public void Update(double dt, double now)
    {
        for (int i = Particles.Count - 1; i >= 0; i--)
        {
            var q = Particles[i];
            q.Life -= dt;
            if (q.Life <= 0) { Particles.RemoveAt(i); continue; }
            q.V.Y -= q.Gravity * dt;
            q.V = q.V * Math.Exp(-q.Drag * dt);
            q.P = q.P + q.V * dt;
            q.Rot += q.Spin * dt;
            Particles[i] = q;
        }
        for (int i = Texts.Count - 1; i >= 0; i--)
        {
            var t = Texts[i]; t.Life -= dt;
            if (t.Life <= 0) { Texts.RemoveAt(i); continue; }
            t.P = t.P + t.V * dt; t.V = t.V * Math.Exp(-3.2 * dt);
        }
        for (int i = Banners.Count - 1; i >= 0; i--) { Banners[i].Life -= dt; if (Banners[i].Life <= 0) Banners.RemoveAt(i); }
        for (int i = Rings.Count - 1; i >= 0; i--) { var r = Rings[i]; r.Life -= dt; if (r.Life <= 0) Rings.RemoveAt(i); else Rings[i] = r; }
        Feed.RemoveAll(e => now - e.Time > 9);
        Shake *= Math.Exp(-9 * dt);
        Flash *= Math.Exp(-14 * dt);
        if (Particles.Count > 900) Particles.RemoveRange(0, Particles.Count - 900);
    }

    public void Sparks(V2 p, int count, double speed, RGB? color = null)
    {
        var c = color ?? RGB.Yellow;
        for (int i = 0; i < count; i++)
            Particles.Add(new Particle { Kind = PKind.spark, P = p, V = V2.Polar(M.Rnd(0, Math.PI * 2), M.Rnd(speed * 0.3, speed)), Life = M.Rnd(0.18, 0.45), MaxLife = 0.45,
                Size = M.Rnd(1.5, 3), Color = c.Mix(RGB.White, M.Rnd(0, 0.6)), Gravity = 900, Drag = 3 });
    }

    public void Pixels(V2 p, V2 dir, int count, RGB baseColor)
    {
        var rgb = new[] { new RGB(1, 0.1, 0.2), new RGB(0.1, 1, 0.3), new RGB(0.2, 0.4, 1), baseColor, RGB.White };
        for (int i = 0; i < count; i++)
            Particles.Add(new Particle { Kind = PKind.pixel, P = p, V = V2.Polar(dir.Angle + M.Rnd(-1.1, 1.1), M.Rnd(180, 900)), Life = M.Rnd(0.6, 1.3), MaxLife = 1.3,
                Size = M.Rnd(3, 7), Color = M.Pick(rgb), Gravity = 1400, Drag = 1.2 });
    }

    public void Crumbs(V2 p, int count)
    {
        for (int i = 0; i < count; i++)
            Particles.Add(new Particle { Kind = PKind.crumb, P = p, V = V2.Polar(M.Rnd(0, 6.28), M.Rnd(120, 520)), Life = M.Rnd(0.6, 1.2), MaxLife = 1.2,
                Size = M.Rnd(2.5, 6), Color = new RGB(0.85, M.Rnd(0.55, 0.7), 0.25), Rot = M.Rnd(0, 6), Spin = M.Rnd(-12, 12), Gravity = 1500, Drag = 1 });
    }

    public void Bubbles(V2 p, int count)
    {
        for (int i = 0; i < count; i++)
            Particles.Add(new Particle { Kind = PKind.bubble, P = p, V = V2.Polar(M.Rnd(0.3, 2.8), M.Rnd(60, 260)), Life = M.Rnd(0.6, 1.4), MaxLife = 1.4,
                Size = M.Rnd(3, 9), Color = new RGB(0.7, 0.9, 1), Gravity = -120, Drag = 2 });
    }

    public void Confetti(V2 p, int count, double spread = 1)
    {
        for (int i = 0; i < count; i++)
            Particles.Add(new Particle { Kind = PKind.confetti, P = p + new V2(M.Rnd(-20, 20) * spread, 0),
                V = new V2(M.Rnd(-500, 500) * spread, M.Rnd(300, 1100)), Life = M.Rnd(1.5, 3), MaxLife = 3,
                Size = M.Rnd(5, 10), Color = RGB.PaletteColor(M.RndInt(0, 6)), Rot = M.Rnd(0, 6), Spin = M.Rnd(-14, 14), Gravity = 900, Drag = 1.6 });
    }

    public void Stars(V2 p, int count)
    {
        for (int i = 0; i < count; i++)
            Particles.Add(new Particle { Kind = PKind.star, P = p, V = V2.Polar(M.Rnd(0, 6.28), M.Rnd(100, 380)), Life = M.Rnd(0.4, 0.8), MaxLife = 0.8,
                Size = M.Rnd(6, 11), Color = RGB.Yellow, Rot = M.Rnd(0, 6), Spin = M.Rnd(-10, 10), Gravity = 300, Drag = 2 });
    }

    public void Text(string s, V2 at, double size, RGB color, double life = 1.1, double up = 220)
        => Texts.Add(new FloatText { Text = s, P = at, V = new V2(M.Rnd(-60, 60), up), Life = life, MaxLife = life, Size = size, Color = color, Rot = M.Rnd(-0.18, 0.18) });

    public void AddRing(V2 p, double r0, double r1, RGB color, double life = 0.35, double width = 4)
        => Rings.Add(new Ring { P = p, Life = life, MaxLife = life, R0 = r0, R1 = r1, Color = color, Width = width });

    public void AddBanner(string t, string sub, RGB color, V2 at, double life = 2.6)
    {
        Banners.RemoveAll(b => b.At.Dist(at) < 1 && b.Text == t);
        Banners.Add(new Banner { Text = t, Sub = sub ?? "", Life = life, MaxLife = life, Color = color, At = at });
    }

    public void AddFeed(KillFeedEntry e) { Feed.Add(e); if (Feed.Count > 5) Feed.RemoveAt(0); }
}

/// Purely cosmetic per-fighter state: googly eyes, sword trail, beachball spin.
public sealed class Cosmetics
{
    public V2[] Pupils = { V2.Zero, V2.Zero };
    public V2[] PupilVel = { V2.Zero, V2.Zero };
    public V2? LastHand, LastTip;
    public V2 LastVel;
    public List<(V2 hilt, V2 tip, double t)> Trail = new();
    public double Spin, TipSpeed, Bend, HurtFlash, SwingWhooshAt;
    public double? LastAngle;

    public void Update(V2 hand, V2 hilt, V2 tip, double dt, double now, bool dead)
    {
        var v = LastHand is V2 lh ? (hand - lh) / Math.Max(dt, 1e-4) : V2.Zero;
        var acc = (v - LastVel) / Math.Max(dt, 1e-4);
        LastVel = v; LastHand = hand;
        for (int i = 0; i < 2; i++)
        {
            var a = (new V2(0, -2.2) - Pupils[i]) * 260 - PupilVel[i] * 7;
            a = a - acc * 0.0045;
            PupilVel[i] = PupilVel[i] + a * dt;
            Pupils[i] = Pupils[i] + PupilVel[i] * dt;
            const double maxR = 3.6;
            if (Pupils[i].Len > maxR)
            {
                var n = Pupils[i].Norm; Pupils[i] = n * maxR;
                var vn = PupilVel[i].Dot(n);
                if (vn > 0) PupilVel[i] = PupilVel[i] - n * (vn * 1.7);
            }
        }
        if (LastTip is V2 lt) TipSpeed = TipSpeed * 0.6 + ((tip - lt).Len / Math.Max(dt, 1e-4)) * 0.4;
        LastTip = tip;
        var ang = (tip - hilt).Angle;
        if (LastAngle is double la)
        {
            var d = ang - la;
            while (d > Math.PI) d -= 2 * Math.PI;
            while (d < -Math.PI) d += 2 * Math.PI;
            var omega = d / Math.Max(dt, 1e-4);
            Bend = Bend * 0.82 + M.Clamp(-omega * 0.035, -0.9, 0.9) * 0.18;
        }
        LastAngle = ang;
        if (TipSpeed > 650 && !dead) Trail.Add((hilt.Lerp(tip, 0.35), tip, now));
        Trail.RemoveAll(t => now - t.t > 0.11);
        if (Trail.Count > 24) Trail.RemoveRange(0, Trail.Count - 24);
        Spin += dt * (dead ? 9 : 0);
        HurtFlash = Math.Max(0, HurtFlash - dt * 4);
    }

    public void Reset() { Trail.Clear(); LastHand = null; LastTip = null; LastAngle = null; }
}

public struct HitResult { public V2 Point; public double Dmg; public bool Crit, Stab; public V2 Knock; public double Rel; }
public struct ClashResult { public V2 Point, Normal; public double Rel; }

public static class Combat
{
    public const double HandRadius = 23;
    public static V2 Body(V2 hand) => hand + new V2(8, -14);

    public static HitResult? TestHit(Fighter a, V2 hotspot, V2 victimVel, double now)
    {
        if (a.Dead || a.Stunned(now)) return null;
        var victimHand = Body(hotspot);
        var spec = a.Spec;
        var b = a.Hilt + (a.Tip - a.Hilt).Norm * 10;
        var c = M.ClosestOnSegment(b, a.Tip, victimHand);
        var reach = HandRadius + spec.Width * 0.5;
        if (!(c.d < reach)) return null;
        var s = 0.1 + c.t * 0.9;
        var pointVel = a.BladeVelocity(s);
        var rel = (pointVel - victimVel).Len;
        var lunging = a.Lunging(now);
        var stab = lunging && s > 0.55;
        if (rel < 380 && !stab) return null;
        var dmg = spec.Damage * M.Clamp((rel - 330) / 105, 3, 27);
        if (stab) dmg += 13 * spec.Damage;
        var crit = s > 0.8 && rel > 2300;
        if (crit) dmg *= 1.6;
        dmg = Math.Round(dmg * 10) / 10;
        var point = b.Lerp(a.Tip, c.t);
        var dir = (victimHand - point).Norm * 0.55 + pointVel.Norm * 0.45;
        if (stab) dir = a.LungeDir;
        var mag = Math.Min(2400, (240 + rel * 0.34) * spec.Knockback * (stab ? 1.25 : 1));
        return new HitResult { Point = point, Dmg = dmg, Crit = crit, Stab = stab, Knock = dir.Norm * mag, Rel = rel };
    }

    public static ClashResult? TestClash(Fighter a, V2 otherHilt, V2 otherTip, V2 otherTipVel, double now)
    {
        if (a.Dead) return null;
        var mine0 = a.Hilt + (a.Tip - a.Hilt).Norm * 12;
        var theirs0 = otherHilt + (otherTip - otherHilt).Norm * 12;
        var r = M.SegmentDistance(mine0, a.Tip, theirs0, otherTip);
        var thick = a.Spec.Width * 0.5 + 5;
        if (!(r.d < thick)) return null;
        var rel = (a.TipVel - otherTipVel).Len;
        if (!(rel > 240)) return null;
        var n = (otherTip - otherHilt).Norm.Perp;
        if ((a.Tip - otherHilt).Dot(n) < 0) n = n * -1;
        return new ClashResult { Point = r.point, Normal = n, Rel = rel };
    }
}
