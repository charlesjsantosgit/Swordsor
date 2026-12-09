// Port of Sources/Core.swift. Coordinates are the Mac's: y points UP, origin at the bottom-left of the
// primary display, units are "points" (Windows pixels / DPI scale). The wire protocol is byte-compatible
// with the Mac app, so a Windows PC and a Mac can fight each other.
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Swordsor;

public struct V2
{
    public double X, Y;
    public V2(double x, double y) { X = x; Y = y; }
    public static readonly V2 Zero = new(0, 0);
    public static V2 operator +(V2 a, V2 b) => new(a.X + b.X, a.Y + b.Y);
    public static V2 operator -(V2 a, V2 b) => new(a.X - b.X, a.Y - b.Y);
    public static V2 operator *(V2 a, double s) => new(a.X * s, a.Y * s);
    public static V2 operator /(V2 a, double s) => new(a.X / s, a.Y / s);
    public double Len => Math.Sqrt(X * X + Y * Y);
    public V2 Norm { get { var l = Len; return l > 1e-6 ? this / l : new V2(0, 1); } }
    public V2 Perp => new(-Y, X);
    public double Dot(V2 o) => X * o.X + Y * o.Y;
    public double Cross(V2 o) => X * o.Y - Y * o.X;
    public double Dist(V2 o) => (this - o).Len;
    public V2 Lerp(V2 o, double t) => this + (o - this) * t;
    public double Angle => Math.Atan2(Y, X);
    public static V2 Polar(double a, double r = 1) => new(Math.Cos(a) * r, Math.Sin(a) * r);
    public bool IsFinite => double.IsFinite(X) && double.IsFinite(Y);
    public override string ToString() => $"{X:0},{Y:0}";
}

public struct Rect
{
    public double X, Y, W, H;
    public Rect(double x, double y, double w, double h) { X = x; Y = y; W = w; H = h; }
    public static readonly Rect Zero = new(0, 0, 0, 0);
    public static readonly Rect Infinite = new(-1e9, -1e9, 2e9, 2e9);
    public double MinX => X; public double MaxX => X + W; public double MinY => Y; public double MaxY => Y + H;
    public double MidX => X + W / 2; public double MidY => Y + H / 2;
    public double Width => W; public double Height => H;
    public V2 Center => new(MidX, MidY);
    public bool IsInfinite => W >= 1e9;
    public bool Contains(V2 p) => p.X >= MinX && p.X < MaxX && p.Y >= MinY && p.Y < MaxY;
    public Rect Inset(double dx, double dy) => new(X + dx, Y + dy, W - 2 * dx, H - 2 * dy);
    public Rect Union(Rect o)
    {
        double x0 = Math.Min(MinX, o.MinX), y0 = Math.Min(MinY, o.MinY), x1 = Math.Max(MaxX, o.MaxX), y1 = Math.Max(MaxY, o.MaxY);
        return new(x0, y0, x1 - x0, y1 - y0);
    }
    public static Rect Around(V2 p) => new(p.X, p.Y, 0, 0);
    public Rect UnionPoint(V2 p) => Union(Around(p));
    public bool Intersects(Rect o) => MinX < o.MaxX && o.MinX < MaxX && MinY < o.MaxY && o.MinY < MaxY;
    public double[] AsArray => new[] { X, Y, W, H };
    public static Rect FromArray(double[] a) => a != null && a.Length >= 4 ? new Rect(a[0], a[1], a[2], a[3]) : Zero;
    public static bool operator ==(Rect a, Rect b) => a.X == b.X && a.Y == b.Y && a.W == b.W && a.H == b.H;
    public static bool operator !=(Rect a, Rect b) => !(a == b);
    public override bool Equals(object o) => o is Rect r && r == this;
    public override int GetHashCode() => HashCode.Combine(X, Y, W, H);
    public override string ToString() => $"{X:0},{Y:0} {W:0}x{H:0}";
}

public static class M
{
    static readonly Random R = new();
    public static double Clamp(double v, double lo, double hi) => Math.Min(Math.Max(v, lo), hi);
    public static float Clamp(float v, float lo, float hi) => Math.Min(Math.Max(v, lo), hi);
    public static double Rnd(double a, double b) => a + R.NextDouble() * (b - a);
    public static int RndInt(int lo, int hiExclusive) => R.Next(lo, hiExclusive);
    public static bool Coin() => R.Next(2) == 0;
    public static double Unit() => R.NextDouble();
    public static T Pick<T>(IReadOnlyList<T> a) => a[R.Next(a.Count)];
    public static void Shuffle<T>(IList<T> a) { for (int i = a.Count - 1; i > 0; i--) { int j = R.Next(i + 1); (a[i], a[j]) = (a[j], a[i]); } }

    public static (double t, double d) ClosestOnSegment(V2 a, V2 b, V2 p)
    {
        var ab = b - a; var l2 = ab.Dot(ab);
        var t = l2 < 1e-6 ? 0 : Clamp((p - a).Dot(ab) / l2, 0, 1);
        return (t, (a + ab * t).Dist(p));
    }

    public static V2? SegmentIntersection(V2 p1, V2 p2, V2 q1, V2 q2)
    {
        var r = p2 - p1; var s = q2 - q1;
        var denom = r.Cross(s);
        if (Math.Abs(denom) < 1e-6) return null;
        var t = (q1 - p1).Cross(s) / denom;
        var u = (q1 - p1).Cross(r) / denom;
        if (t >= 0 && t <= 1 && u >= 0 && u <= 1) return p1 + r * t;
        return null;
    }

    public static (double d, V2 point) SegmentDistance(V2 p1, V2 p2, V2 q1, V2 q2)
    {
        if (SegmentIntersection(p1, p2, q1, q2) is V2 x) return (0, x);
        (double, V2) best = (double.MaxValue, p1);
        foreach (var (a, b, p) in new[] { (q1, q2, p1), (q1, q2, p2), (p1, p2, q1), (p1, p2, q2) })
        {
            var c = ClosestOnSegment(a, b, p);
            if (c.d < best.Item1) best = (c.d, a.Lerp(b, c.t).Lerp(p, 0.5));
        }
        return best;
    }
}

// MARK: - Weapons

public enum WeaponKind { longsword = 0, baguette = 1, trout = 2, noodle = 3, plasma = 4, spatula = 5 }

public sealed class WeaponSpec
{
    public WeaponKind Kind; public string Name; public double Length, Width, Stiffness, Damping, Damage, Knockback;
    public string[] Verbs, KillLines;
    public static readonly WeaponKind[] AllKinds = (WeaponKind[])Enum.GetValues(typeof(WeaponKind));
    public static WeaponSpec Of(WeaponKind k) => All[(int)k];
    public static WeaponKind KindOf(int raw) => raw >= 0 && raw < All.Length ? (WeaponKind)raw : WeaponKind.longsword;

    public static readonly WeaponSpec[] All = {
        new() { Kind = WeaponKind.longsword, Name = "a Longsword", Length = 118, Width = 10, Stiffness = 150, Damping = 3.2, Damage = 1.0, Knockback = 1.0,
            Verbs = new[] { "SLASHED", "SKEWERED", "SLICED", "FILLETED", "EN GARDE'D" },
            KillLines = new[] { "was diced by a perfectly normal sword", "got Ctrl+X'd", "was cut and not pasted" } },
        new() { Kind = WeaponKind.baguette, Name = "a Baguette", Length = 128, Width = 14, Stiffness = 120, Damping = 3.0, Damage = 0.85, Knockback = 1.25,
            Verbs = new[] { "BREADED", "CARB-LOADED", "CROUTON'D", "OUI OUI'D", "GLUTENED" },
            KillLines = new[] { "was beaten to death with bread", "got toasted. Literally.", "has been served (with butter)" } },
        new() { Kind = WeaponKind.trout, Name = "a Trout", Length = 104, Width = 24, Stiffness = 95, Damping = 2.4, Damage = 0.9, Knockback = 1.7,
            Verbs = new[] { "SLAPPED", "TROUT-SLAPPED", "GILL'D", "FISHED", "BASS-BOOSTED" },
            KillLines = new[] { "was slapped into the shadow realm by a fish", "sleeps with the fishes now", "got reeled in" } },
        new() { Kind = WeaponKind.noodle, Name = "a Pool Noodle", Length = 150, Width = 17, Stiffness = 55, Damping = 2.0, Damage = 0.55, Knockback = 2.6,
            Verbs = new[] { "BOINGED", "NOODLED", "FLOPPED ON", "SPLASHED", "PUNTED" },
            KillLines = new[] { "lost a duel to foam", "was noodled into oblivion", "got bonked by a pool toy. Embarrassing." } },
        new() { Kind = WeaponKind.plasma, Name = "a Plasma Blade", Length = 132, Width = 9, Stiffness = 210, Damping = 4.2, Damage = 1.3, Knockback = 0.8,
            Verbs = new[] { "VWOOMED", "VAPORIZED", "IONIZED", "OVERCLOCKED", "THERMAL-PASTED" },
            KillLines = new[] { "was overclocked to death", "melted like a gaming laptop", "hit thermal throttle. Permanently." } },
        new() { Kind = WeaponKind.spatula, Name = "a Spatula", Length = 96, Width = 22, Stiffness = 170, Damping = 3.6, Damage = 0.8, Knockback = 2.0,
            Verbs = new[] { "FLIPPED", "FLAPJACKED", "SPATCHCOCKED", "GRIDDLED", "SERVED" },
            KillLines = new[] { "got flipped like a pancake", "was served medium-rare", "was spatula'd. Order up!" } },
    };
}

// MARK: - Fighter physics

public sealed class Fighter
{
    public V2 Hand, HandVel, Hilt, Tip, TipVel;
    public WeaponKind Weapon;
    public double Hp = 100;
    public bool Dead;
    public double DeathTime, InvulnUntil, StunUntil, LungeStart = -10, BlockStart;
    public V2 LungeDir = new(1, 0);
    public bool Blocking;
    public double Facing = 1;
    public V2 BallVel, HiltVel;
    public Func<V2, double> FloorAt;

    public const double LungeDuration = 0.22, LungeCooldown = 0.45;

    public Fighter(V2 p, WeaponKind weapon = WeaponKind.longsword)
    {
        Hand = p; Hilt = p; Weapon = weapon;
        Tip = p + new V2(0.5, 0.86) * WeaponSpec.Of(weapon).Length;
    }

    public WeaponSpec Spec => WeaponSpec.Of(Weapon);
    public bool Lunging(double now) => now - LungeStart < LungeDuration;
    public bool Stunned(double now) => now < StunUntil;

    public double CurrentLength(double now)
    {
        var b = Spec.Length; var t = now - LungeStart;
        if (t >= 0 && t < LungeDuration) return b * (1 + 0.55 * Math.Sin(t / LungeDuration * Math.PI));
        return b;
    }

    public void Step(double dt, V2 newHand, V2? enemy, double now)
    {
        var old = Hand;
        Hand = newHand;
        HandVel = (Hand - old) / dt;
        if (enemy is V2 e) Facing = e.X >= Hand.X ? 1 : -1;
        if (Dead) { StepCorpse(dt); return; }

        V2 rest; double stiff = Spec.Stiffness, damp = Spec.Damping; var pivot = Hand;
        if (Stunned(now)) { rest = new V2(Facing * 0.3, -1).Norm; stiff = 18; damp = 1.5; }
        else if (Lunging(now)) { rest = LungeDir; stiff = 2400; damp = 14; }
        else if (Blocking)
        {
            var toEnemy = ((enemy ?? (Hand + new V2(Facing * 100, 0))) - Hand).Norm;
            var p = toEnemy.Perp; if (p.Y < 0) p = p * -1;
            rest = (p + toEnemy * 0.25).Norm; pivot = Hand + toEnemy * 16; stiff = 900; damp = 12;
        }
        else rest = new V2(Facing * 0.75, 0.66).Norm;

        Hilt = pivot;
        var len = CurrentLength(now);
        var target = pivot + rest * len;
        TipVel = TipVel + (target - Tip) * (stiff * dt);
        TipVel = TipVel * Math.Exp(-damp * dt);
        var q = Tip + TipVel * dt;
        q = pivot + (q - pivot).Norm * len;
        TipVel = (q - Tip) / dt;
        Tip = q;
    }

    public void Bounce(V2 normal, double push)
    {
        var n = normal.Norm; var vn = TipVel.Dot(n);
        if (vn < 0) TipVel = TipVel - n * (1.8 * vn);
        TipVel = TipVel + n * push;
        Tip = Tip + n * 5;
    }

    public void Die(double now)
    {
        Dead = true; DeathTime = now;
        BallVel = new V2(HandVel.X * 0.25 + M.Rnd(-120, 120), M.Rnd(380, 620));
        HiltVel = new V2(M.Rnd(-260, 260), M.Rnd(300, 600));
        TipVel = new V2(M.Rnd(-500, 500), M.Rnd(500, 900));
        Blocking = false;
    }

    void StepCorpse(double dt)
    {
        var g = new V2(0, -1800);
        BallVel = BallVel + g * dt;
        Hand = Hand + BallVel * dt;
        if (FloorAt != null) { var f = FloorAt(Hand); if (Hand.Y < f + 22) { Hand.Y = f + 22; BallVel.Y = Math.Abs(BallVel.Y) * 0.55; BallVel.X *= 0.8; } }
        HiltVel = HiltVel + g * dt; TipVel = TipVel + g * dt;
        Hilt = Hilt + HiltVel * dt; Tip = Tip + TipVel * dt;
        var len = Spec.Length; var mid = Hilt.Lerp(Tip, 0.5); var dir = (Tip - Hilt).Norm;
        Hilt = mid - dir * (len / 2); Tip = mid + dir * (len / 2);
        if (FloorAt != null)
        {
            var floor = FloorAt(mid);
            if (Hilt.Y < floor + 4) { Hilt.Y = floor + 4; HiltVel.Y = Math.Abs(HiltVel.Y) * 0.4; HiltVel.X *= 0.7; }
            if (Tip.Y < floor + 4) { Tip.Y = floor + 4; TipVel.Y = Math.Abs(TipVel.Y) * 0.4; TipVel.X *= 0.7; }
        }
    }

    public void Respawn(V2 p, double now)
    {
        Dead = false; Hp = 100; Hand = p; Hilt = p;
        Tip = p + new V2(Facing * 0.75, 0.66) * Spec.Length;
        TipVel = V2.Zero; HandVel = V2.Zero; InvulnUntil = now + 1.6; StunUntil = 0; Blocking = false;
    }

    public bool StartLunge(double now, V2? toward)
    {
        if (Dead || Stunned(now) || now - LungeStart < LungeCooldown) return false;
        LungeStart = now;
        LungeDir = toward is V2 t ? (t - Hand).Norm : new V2(Facing, 0.15).Norm;
        return true;
    }

    public V2 BladeVelocity(double s) => HandVel * (1 - s) + TipVel * s;
}

// MARK: - Wire protocol (field names and shapes match the Mac app's Codable JSON exactly)

public sealed class FighterState
{
    public string owner = "";
    public double hx, hy, ix, iy, tx, ty, vx, vy, tvx, tvy, hp;
    public int weapon;
    public bool dead, blocking;
    public double blockAge;
    public bool lunging, stunned, invuln;
    public string taunt;          // optional
    public string name = "";
    public int color;
}

public sealed class HitEvent
{
    public double dmg; public bool crit, stab;
    public double x, y, kx, ky;
    public int weapon; public string owner = "";
}

[JsonConverter(typeof(JsonStringEnumConverter<FxKind>))]
public enum FxKind { hit, parried, died, taunt, fled, crossed, kicked, hello }

public sealed class FxEvent
{
    public FxKind kind;
    public double x, y, dmg;
    public bool crit, stab, blocked;
    public int weapon;
    public string owner = "";
    public string text = "";
}

public sealed class Hello
{
    public string id = "", name = "";
    public double[][] screens = Array.Empty<double[]>();
    public bool friendOnMyRight;
    public int color, version;
    public string app;            // optional
}

public sealed class Msg
{
    public FighterState s;
    public HitEvent hit;
    public FxEvent fx;
    public Hello hello;
    public bool? swapSides;
    public bool? bye;
}

[JsonSourceGenerationOptions(IncludeFields = true, DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    NumberHandling = JsonNumberHandling.AllowNamedFloatingPointLiterals)]
[JsonSerializable(typeof(Msg))]
[JsonSerializable(typeof(JoinAnswer))]
public partial class WireJson : JsonSerializerContext { }

public static class Wire
{
    public static byte[] Encode(Msg m) => JsonSerializer.SerializeToUtf8Bytes(m, WireJson.Default.Msg);
    public static Msg Decode(ReadOnlySpan<byte> d)
    {
        try { return JsonSerializer.Deserialize(d, WireJson.Default.Msg); } catch { return null; }
    }
    /// Swift's JSONDecoder rejects NaN/Infinity, so never let one out.
    public static double Safe(double v) => double.IsFinite(v) ? v : 0;
}

// MARK: - Comedy

public static class Jokes
{
    public static readonly string[] HitWords = { "BONK", "OOF", "SEGFAULT", "404: HP NOT FOUND", "CTRL+OUCH", "KERNEL PANIC", "SKILL ISSUE",
        "rm -rf hp", "SPINNING BEACHBALL", "ALT+F4'D", "BAD ACCESS", "STACK OVERFLOW", "DID YOU MEAN: DODGE?", "LAG?? (no)", "100% CPU",
        "MEMORY LEAK", "END TASK", "NOT RESPONDING", "WHAM", "THWACK", "*dial-up noises*", "ERROR 0x80070005", "SPLAT", "BLUE SCREEN" };
    public static readonly string[] CritWords = { "CRITICAL CLICK!", "DOUBLE CLICKED!", "TRIPLE-CLICK KILL STREAK", "RIGHT IN THE POINTER",
        "OBLITERATED", "UNINSTALLED", "DELETED (NOT EVEN RECYCLED)", "ABSOLUTE CINEMA" };
    public static readonly string[] StabWords = { "STAB", "POKE", "PRODDED", "*boop*", "PIERCED", "LUNGED ON" };
    public static readonly string[] ParryWords = { "DENIED", "PARRIED!", "NOT TODAY", "REJECTED", "ACCESS DENIED", "NICE TRY" };
    public static readonly string[] ClashWords = { "CLANG", "CLASH", "TING", "SHING", "CLONK" };
    public static readonly string[] Taunts = {
        "Is that a sword or a touchpad gesture?", "I've seen faster cursors on Windows XP", "You click like a screensaver",
        "Ctrl+Z won't save you", "I'm on your computer. Reading your tabs.", "Nice wallpaper. Shame about your sword skills.",
        "Your mouse acceleration is a war crime", "I've been hovering for 3 business days", "This duel is sponsored by NOTHING",
        "Get Alt+Tab'd", "My DPI is higher than your GPA", "You fight like a loading bar", "Imagine being the cursor that loses",
        "Have you tried turning your skill off and on?", "Brb, gonna right-click your mom", "En garde, nerd" };
    public static readonly string[] Invasion = { "INTRUDER CURSOR DETECTED", "HOSTILE POINTER INBOUND", "YOU ARE BEING INVADED",
        "UNAUTHORIZED CURSOR ACCESS", "A WILD CURSOR APPEARED" };
    public static readonly string[] InvasionSub = { "Your clicks have been confiscated. FIGHT.", "Mouse privileges suspended until further notice",
        "Click to lunge • Right-click to block • T to taunt", "Defend your desktop!" };
    public static readonly string[] FleeLines = { "fled like a coward", "rage-quit to the desktop", "Alt+Tabbed out of shame",
        "went to 'check something real quick'", "has left the chat" };
}

public static class Palette
{
    public static readonly (double r, double g, double b)[] Colors = {
        (0.20, 0.62, 1.00), (1.00, 0.30, 0.30), (0.35, 0.85, 0.40), (1.00, 0.70, 0.15), (0.75, 0.40, 1.00), (1.00, 0.40, 0.75) };
}
