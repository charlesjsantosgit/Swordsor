// Port of Sources/Audio.swift: recorded clips (embedded Sounds/*.wav) + the synth for everything else,
// plus a small software mixer (14 one-shot voices + 2 looping varispeed saber hums) that any output can pull from.
using System.Reflection;

namespace Swordsor;

public sealed class SoundBank
{
    public const int SR = 44100;
    public readonly Dictionary<Sfx, float[][]> Buffers = new();
    public readonly HashSet<Sfx> FromFile = new();
    public float[] Hum;
    static readonly Dictionary<Sfx, Sfx> aliases = new() { [Sfx.saberHit] = Sfx.saberClash };

    public SoundBank()
    {
        var files = new Dictionary<string, List<(string name, float[] pcm)>>();
        foreach (var (name, pcm) in EmbeddedClips())
        {
            var key = name.Split('-')[0];
            if (!files.TryGetValue(key, out var l)) files[key] = l = new();
            l.Add((name, pcm));
        }
        foreach (Sfx s in Enum.GetValues(typeof(Sfx)))
        {
            var src = aliases.TryGetValue(s, out var a) ? a : s;
            if (files.TryGetValue(src.ToString(), out var l) && l.Count > 0)
            {
                Buffers[s] = l.OrderBy(x => x.name, StringComparer.Ordinal).Select(x => x.pcm).ToArray();
                FromFile.Add(s);
            }
            else Buffers[s] = Enumerable.Range(0, 3).Select(v => Synth.Render(s, v)).ToArray();
        }
        Hum = files.TryGetValue("saberHum", out var h) && h.Count > 0 ? h[0].pcm : Synth.RenderHum();
    }

    static IEnumerable<(string, float[])> EmbeddedClips()
    {
        var asm = Assembly.GetExecutingAssembly();
        foreach (var r in asm.GetManifestResourceNames())
        {
            if (!r.StartsWith("Sounds/") || !r.EndsWith(".wav")) continue;
            using var st = asm.GetManifestResourceStream(r);
            var pcm = Wav.Read(st);
            if (pcm != null) yield return (Path.GetFileNameWithoutExtension(r), pcm);
        }
    }
}

public static class Wav
{
    /// 16-bit PCM mono (or the first channel of stereo) → float.
    public static float[] Read(Stream s)
    {
        using var br = new BinaryReader(s);
        if (new string(br.ReadChars(4)) != "RIFF") return null;
        br.ReadInt32();
        if (new string(br.ReadChars(4)) != "WAVE") return null;
        int channels = 1, bits = 16;
        while (br.BaseStream.Position + 8 <= br.BaseStream.Length)
        {
            var id = new string(br.ReadChars(4)); var len = br.ReadInt32();
            if (id == "fmt ")
            {
                br.ReadInt16(); channels = br.ReadInt16(); br.ReadInt32(); br.ReadInt32(); br.ReadInt16(); bits = br.ReadInt16();
                if (len > 16) br.ReadBytes(len - 16);
            }
            else if (id == "data")
            {
                if (bits != 16) return null;
                int frames = len / 2 / channels;
                var o = new float[frames];
                for (int i = 0; i < frames; i++) { o[i] = br.ReadInt16() / 32768f; for (int c = 1; c < channels; c++) br.ReadInt16(); }
                return o;
            }
            else br.ReadBytes(len + (len & 1));
        }
        return null;
    }

    public static void Write(string path, float[] samples, int channels = 1, int sr = SoundBank.SR)
    {
        using var bw = new BinaryWriter(File.Create(path));
        bw.Write("RIFF"u8); bw.Write(36 + samples.Length * 2); bw.Write("WAVE"u8);
        bw.Write("fmt "u8); bw.Write(16); bw.Write((short)1); bw.Write((short)channels); bw.Write(sr); bw.Write(sr * 2 * channels); bw.Write((short)(2 * channels)); bw.Write((short)16);
        bw.Write("data"u8); bw.Write(samples.Length * 2);
        foreach (var x in samples) bw.Write((short)(Math.Clamp(x, -1f, 1f) * 32767));
    }
}

/// Mixes voices into interleaved stereo float. Thread-safe: the game thread triggers, the audio thread renders.
public sealed class Mixer
{
    sealed class Voice { public float[] Buf; public int Pos; public float L, R; }
    readonly Voice[] voices = new Voice[14];
    int next;
    readonly SoundBank bank;
    readonly double[] humPos = new double[2];
    readonly float[] humLevel = new float[2], humRate = { 1, 1 };
    readonly float[] humCur = new float[2];
    readonly Dictionary<Sfx, double> lastPlayed = new();
    public bool Enabled = true;
    public float Master = 0.8f;
    readonly object gate = new();

    public Mixer(SoundBank bank) { this.bank = bank; }

    public void Play(Sfx s, float volume, float pan)
    {
        if (!Enabled || !bank.Buffers.TryGetValue(s, out var set) || set.Length == 0) return;
        var now = MainQueue.Now;
        lock (gate)
        {
            if (lastPlayed.TryGetValue(s, out var last) && now - last < 0.03) return;
            lastPlayed[s] = now;
            // AVAudioPlayerNode pan for a mono source: equal-power-ish
            pan = Math.Clamp(pan, -1f, 1f);
            var l = volume * (float)Math.Cos((pan + 1) * Math.PI / 4) * 1.414f;
            var r = volume * (float)Math.Sin((pan + 1) * Math.PI / 4) * 1.414f;
            voices[next] = new Voice { Buf = set[Random.Shared.Next(set.Length)], L = Math.Min(l, volume), R = Math.Min(r, volume) };
            next = (next + 1) % voices.Length;
        }
    }

    public void Hum(int slot, float level, float pitch)
    {
        if (slot < 0 || slot > 1) return;
        lock (gate)
        {
            var target = Enabled ? level : 0;
            humLevel[slot] += (target - humLevel[slot]) * 0.2f;
            humRate[slot] = Math.Clamp(pitch, 0.5f, 2f);
        }
    }

    /// Fills `out` with `frames` stereo frames.
    public void Render(float[] o, int frames)
    {
        Array.Clear(o, 0, frames * 2);
        lock (gate)
        {
            for (int v = 0; v < voices.Length; v++)
            {
                var vc = voices[v]; if (vc == null) continue;
                int n = Math.Min(frames, vc.Buf.Length - vc.Pos);
                for (int i = 0; i < n; i++) { var x = vc.Buf[vc.Pos + i]; o[2 * i] += x * vc.L; o[2 * i + 1] += x * vc.R; }
                vc.Pos += n;
                if (vc.Pos >= vc.Buf.Length) voices[v] = null;
            }
            var hum = bank.Hum;
            for (int h = 0; h < 2; h++)
            {
                var target = humLevel[h] < 0.002f ? 0 : humLevel[h];
                if (target == 0 && humCur[h] == 0) continue;
                for (int i = 0; i < frames; i++)
                {
                    humCur[h] += (target - humCur[h]) * 0.002f;
                    if (target == 0 && humCur[h] < 0.0005f) humCur[h] = 0;
                    var p = humPos[h]; int i0 = (int)p; var fr = (float)(p - i0);
                    var x = hum[i0 % hum.Length] * (1 - fr) + hum[(i0 + 1) % hum.Length] * fr;
                    o[2 * i] += x * humCur[h]; o[2 * i + 1] += x * humCur[h];
                    humPos[h] = (p + humRate[h]) % hum.Length;
                }
            }
        }
        for (int i = 0; i < frames * 2; i++) { var x = o[i] * Master; o[i] = x > 1 ? 1 : x < -1 ? -1 : x; }
    }
}

/// The synth, ported line-for-line from Audio.swift's render().
public static class Synth
{
    const double sr = SoundBank.SR;

    struct SVF
    {
        public double Low, Band;
        public (double low, double band, double high) Run(double x, double fc, double q)
        {
            var f = 2 * Math.Sin(Math.PI * Math.Min(fc, 6500) / (2 * sr));
            var damp = 1 / Math.Max(0.6, q);
            double high = 0;
            for (int k = 0; k < 2; k++) { Low += f * Band; high = x - Low - damp * Band; Band += f * high; }
            return (Low, Band, high);
        }
    }

    public static float[] RenderHum()
    {
        int n = (int)sr; var o = new float[n];
        for (int i = 0; i < n; i++)
        {
            var t = i / sr; double a = 0, b = 0;
            for (int k = 1; k <= 20; k++)
            {
                a += Math.Sin(2 * Math.PI * 92 * k * t) / Math.Pow(k, 0.9);
                if (k <= 8) b += Math.Sin(2 * Math.PI * 95 * k * t) / k;
            }
            o[i] = (float)(Math.Tanh((a + 0.5 * b) * 0.45) * (0.88 + 0.12 * Math.Sin(2 * Math.PI * 6 * t)) * 0.5);
        }
        return o;
    }

    static double Fmod(double a, double b) => a - b * Math.Truncate(a / b);

    public static float[] Render(Sfx s, int v)
    {
        double dur = s switch
        {
            Sfx.trombone or Sfx.death => 2.4, Sfx.fanfare => 1.3, Sfx.clang or Sfx.parry => 0.9, Sfx.alarm => 0.9, Sfx.boing => 0.55,
            Sfx.comboFull => 1.2, Sfx.swordClash => 1.1, Sfx.swordHit or Sfx.saberHit or Sfx.saberIgnite => 0.75, Sfx.saberClash => 0.8,
            Sfx.swordDraw or Sfx.saberSwing or Sfx.saberOff => 0.6, Sfx.meatSlap => 0.45, Sfx.squeak => 0.34, Sfx.squeakSmall => 0.16,
            Sfx.respawn or Sfx.portal => 0.45, _ => 0.35,
        };
        int n = (int)(dur * sr);
        var o = new float[n];
        var rng = new Random();
        double noise() => rng.NextDouble() * 2 - 1;
        var detune = 1 + (v - 1) * 0.06;
        double phase = 0, phase2 = 0, lp = 0, lp2 = 0, hp = 0, prev = 0;
        var svf = new SVF();
        const double twoPi = 2 * Math.PI;

        for (int i = 0; i < n; i++)
        {
            var t = i / sr;
            double x = 0;
            switch (s)
            {
                case Sfx.clang: case Sfx.parry:
                {
                    var partials = new (double m, double a, double k)[] { (1, 1, 3.2), (2.76, 0.7, 4.5), (5.4, 0.5, 6), (8.93, 0.35, 8), (13.3, 0.2, 11) };
                    var f0 = (s == Sfx.parry ? 1180.0 : 820.0) * detune;
                    foreach (var (m, a, k) in partials) x += a * Math.Sin(twoPi * f0 * m * t) * Math.Exp(-k * t);
                    x += noise() * Math.Exp(-t * 90) * 0.8;
                    x *= 0.32;
                    break;
                }
                case Sfx.whoosh:
                {
                    var env = Math.Sin(Math.Min(1, t / 0.28) * Math.PI);
                    var cutoff = 0.05 + 0.25 * env;
                    lp += (noise() - lp) * cutoff; lp2 += (lp - lp2) * cutoff;
                    x = (lp - lp2) * env * 3.2;
                    break;
                }
                case Sfx.slash:
                    x = noise() * Math.Exp(-t * 28) * 0.55;
                    hp = 0.7 * (hp + x - prev); prev = x; x = hp;
                    x += Math.Sin(twoPi * (300 - 200 * t) * t) * Math.Exp(-t * 18) * 0.5;
                    break;
                case Sfx.bread:
                    x = Math.Sin(twoPi * (160 * detune - 120 * t) * t) * Math.Exp(-t * 16) * 0.8;
                    x += noise() * Math.Exp(-t * 35) * 0.45 * (Fmod(t, 0.012) < 0.004 ? 1 : 0.3);
                    break;
                case Sfx.slap:
                    x = noise() * Math.Exp(-t * 60);
                    hp = 0.85 * (hp + x - prev); prev = x;
                    x = hp * 0.9 + Math.Sin(twoPi * 110 * t) * Math.Exp(-t * 25) * 0.6;
                    break;
                case Sfx.boing:
                {
                    var f = (180 + 220 * (1 - Math.Exp(-t * 12))) * detune * (1 + 0.18 * Math.Sin(twoPi * 14 * t) * Math.Exp(-t * 3));
                    phase += twoPi * f / sr;
                    x = Math.Sin(phase) * Math.Exp(-t * 4.5) * 0.7;
                    break;
                }
                case Sfx.zap:
                {
                    var f = (900 - 700 * t / dur) * detune;
                    phase += twoPi * f / sr;
                    x = (Fmod(phase, twoPi) / Math.PI - 1) * Math.Exp(-t * 9) * 0.45;
                    x += noise() * Math.Exp(-t * 30) * 0.2;
                    break;
                }
                case Sfx.spatula:
                {
                    var f = 520 * detune;
                    x = (Math.Sin(twoPi * f * t) + 0.6 * Math.Sin(twoPi * f * 2.4 * t)) * Math.Exp(-t * 20) * 0.5;
                    x += noise() * Math.Exp(-t * 80) * 0.5;
                    break;
                }
                case Sfx.trombone: case Sfx.death:
                {
                    var notes = new (double st, double len, double f)[] { (0, 0.42, 311.1), (0.45, 0.42, 293.7), (0.9, 0.42, 277.2), (1.35, 1.05, 261.6) };
                    foreach (var (st, len, f) in notes)
                    {
                        if (!(t >= st && t < st + len)) continue;
                        var lt = t - st;
                        var vib = lt > 0.35 ? 1 + 0.025 * Math.Sin(twoPi * 6 * lt) : 1;
                        var env = Math.Min(1, lt / 0.04) * Math.Min(1, (st + len - t) / 0.08);
                        phase += twoPi * f * vib / sr;
                        double saw = 0;
                        for (int h = 1; h <= 8; h++) saw += Math.Sin(phase * h) / h * (h == 1 ? 1 : 0.6);
                        x = saw * env * 0.32;
                    }
                    lp += (x - lp) * 0.25; x = lp;
                    break;
                }
                case Sfx.respawn:
                {
                    var f = new[] { 523.3, 659.3, 784.0, 1046.5 }[Math.Min(3, (int)(t / 0.09))];
                    phase += twoPi * f / sr;
                    x = (Fmod(phase, twoPi) < Math.PI ? 0.25 : -0.25) * Math.Exp(-t * 3);
                    break;
                }
                case Sfx.alarm:
                {
                    var f = Fmod(t, 0.3) < 0.15 ? 880.0 : 660.0;
                    phase += twoPi * f / sr;
                    x = (Fmod(phase, twoPi) < Math.PI ? 0.22 : -0.22) * Math.Min(1, (dur - t) / 0.1);
                    break;
                }
                case Sfx.portal:
                {
                    var f = 200 + 1600 * t / dur;
                    phase += twoPi * f / sr; phase2 += twoPi * f * 1.5 / sr;
                    x = (Math.Sin(phase) + 0.5 * Math.Sin(phase2)) * Math.Sin(t / dur * Math.PI) * 0.35;
                    break;
                }
                case Sfx.fanfare:
                    foreach (var (st, f) in new[] { (0.0, 523.3), (0.13, 659.3), (0.26, 784.0), (0.45, 1046.5) })
                    {
                        if (t < st) continue;
                        var lt = t - st;
                        x += (Math.Sin(twoPi * f * lt) + 0.4 * Math.Sin(twoPi * f * 2 * lt) + 0.2 * Math.Sin(twoPi * f * 3 * lt)) * Math.Exp(-lt * (st == 0.45 ? 2.2 : 6)) * 0.18;
                    }
                    break;
                case Sfx.block:
                    x = Math.Sin(twoPi * 240 * t) * Math.Exp(-t * 40) * 0.5 + noise() * Math.Exp(-t * 120) * 0.3;
                    break;
                case Sfx.lunge:
                {
                    var env = Math.Sin(Math.Min(1, t / 0.18) * Math.PI);
                    lp += (noise() - lp) * (0.1 + 0.4 * env);
                    x = lp * env * 1.4;
                    break;
                }
                case Sfx.swordSwing:
                {
                    var bump = Math.Pow(Math.Sin(Math.Min(1, t / 0.3) * Math.PI), 1.5);
                    var fc = (1300 + 2600 * bump) * detune;
                    var band = svf.Run(noise(), fc, 9).band;
                    phase += twoPi * fc / sr;
                    x = (band * 2.2 + Math.Sin(phase) * 0.07) * bump;
                    break;
                }
                case Sfx.swordHit:
                {
                    var f0 = 2900 * detune;
                    foreach (var (m, a, k) in new[] { (1.0, 1.0, 7.0), (1.53, 0.7, 9.0), (2.07, 0.5, 11.0), (2.71, 0.4, 13.0), (3.39, 0.3, 16.0), (4.12, 0.2, 20.0) })
                        x += a * Math.Sin(twoPi * f0 * m * t) * Math.Exp(-k * t);
                    x *= Math.Min(1, t / 0.002) * 0.22;
                    x += svf.Run(noise(), 5200, 1.4).band * Math.Exp(-t * 60) * 0.9;
                    x += Math.Sin(twoPi * (190 - 80 * t) * t) * Math.Exp(-t * 30) * 0.3;
                    break;
                }
                case Sfx.swordClash:
                {
                    var f0 = 640 * detune;
                    foreach (var (m, a, k) in new[] { (1.0, 1.0, 2.2), (2.32, 0.8, 3.0), (4.25, 0.6, 4.0), (6.63, 0.45, 5.5), (9.38, 0.3, 7.0), (12.5, 0.2, 9.0) })
                    {
                        var f = f0 * m;
                        x += a * (Math.Sin(twoPi * f * t) + 0.8 * Math.Sin(twoPi * (f + 1.7 * m) * t)) * Math.Exp(-k * t);
                    }
                    x *= 0.13;
                    var nz = noise();
                    hp = 0.6 * (hp + nz - prev); prev = nz;
                    x += hp * Math.Exp(-t * 120) * 0.8;
                    x += svf.Run(nz, 3200, 3).band * Math.Exp(-t * 25) * 0.35;
                    break;
                }
                case Sfx.swordDraw:
                {
                    var tt = Math.Min(1, t / 0.42);
                    var fc = 1800 + 4200 * tt;
                    var gate = ((int)(t * 330)) % 3 == 0 ? 0.55 : 1.0;
                    x = svf.Run(noise(), fc, 4).band * Math.Sin(tt * Math.PI * 0.9) * gate * 1.4 * (t < 0.44 ? 1 : 0);
                    if (t > 0.4)
                    {
                        var lt = t - 0.4;
                        foreach (var (m, a, k) in new[] { (1.0, 1.0, 6.0), (1.62, 0.6, 9.0), (2.41, 0.4, 12.0) }) x += a * Math.Sin(twoPi * 3300 * detune * m * lt) * Math.Exp(-k * lt) * 0.18;
                    }
                    break;
                }
                case Sfx.saberSwing:
                {
                    var bump = Math.Pow(Math.Sin(Math.Min(1, t / 0.5) * Math.PI), 2);
                    var f = 92 * (1 + 0.65 * bump) * detune;
                    phase += twoPi * f / sr;
                    double h = 0; for (int k = 1; k <= 18; k++) h += Math.Sin(phase * k) / Math.Pow(k, 0.9);
                    x = Math.Tanh(h * 0.5) * (0.25 + 0.75 * bump) * 0.55;
                    x += svf.Run(noise(), 500 + 1400 * bump, 2).band * bump * 0.35;
                    break;
                }
                case Sfx.saberHit:
                {
                    var crackle = rng.NextDouble() < 0.5 * Math.Exp(-t * 4) ? 1.0 : 0.25;
                    var nz = noise();
                    x = svf.Run(nz, 2200, 1.5).band * crackle * Math.Exp(-t * 4) * 0.9;
                    phase += twoPi * (140 + 30 * noise()) / sr;
                    double h = 0; for (int k = 1; k <= 10; k++) h += Math.Sin(phase * k) / k;
                    x += Math.Tanh(h * 3) * Math.Exp(-t * 5) * 0.35;
                    x += nz * Math.Exp(-t * 120) * 0.4;
                    break;
                }
                case Sfx.saberClash:
                {
                    var nz = noise();
                    x = nz * Math.Exp(-t * 45) * 0.9;
                    phase += twoPi * (180 + 90 * noise()) / sr;
                    double h = 0; for (int k = 1; k <= 12; k++) h += Math.Sin(phase * k) / k;
                    x += Math.Tanh(h * 4) * Math.Exp(-t * 4) * 0.35;
                    var spark = rng.NextDouble() < 0.6 * Math.Exp(-t * 4) ? 1.0 : 0.15;
                    x += svf.Run(nz, 3800, 2).band * spark * Math.Exp(-t * 3.5) * 0.6;
                    x = Math.Tanh(x * 1.4);
                    break;
                }
                case Sfx.saberIgnite:
                {
                    var rise = Math.Min(1, t / 0.28);
                    var f = (28 + 64 * (1 - Math.Pow(1 - rise, 2))) * detune;
                    phase += twoPi * f / sr;
                    double h = 0; for (int k = 1; k <= 18; k++) h += Math.Sin(phase * k) / Math.Pow(k, 0.9);
                    x = Math.Tanh(h * 0.5) * rise * Math.Min(1, (dur - t) / 0.15) * 0.6;
                    var nz = noise();
                    x += nz * Math.Exp(-t * 55) * 0.8;
                    lp += (nz - lp) * 0.3;
                    x += lp * Math.Exp(-t * 9) * 0.3;
                    break;
                }
                case Sfx.saberOff:
                {
                    var f = (92 - 70 * Math.Min(1, t / 0.35)) * detune;
                    phase += twoPi * f / sr;
                    double h = 0; for (int k = 1; k <= 18; k++) h += Math.Sin(phase * k) / Math.Pow(k, 0.9);
                    x = Math.Tanh(h * 0.5) * Math.Max(0, 1 - t / 0.4) * 0.5;
                    break;
                }
                case Sfx.squeak: case Sfx.squeakSmall:
                {
                    var small = s == Sfx.squeakSmall;
                    var f0 = (small ? 1500.0 : new[] { 950.0, 1180.0, 1050.0 }[v]) * (small ? detune : 1);
                    var segs = small ? new[] { (0.0, 0.12) } : (v == 2 ? new[] { (0.0, 0.12), (0.15, 0.17) } : new[] { (0.0, 0.26) });
                    foreach (var (st, len) in segs)
                    {
                        if (!(t >= st && t < st + len)) continue;
                        var lt = (t - st) / len;
                        var f = f0 * (1 + 0.45 * Math.Sin(lt * Math.PI)) * (1 + 0.05 * Math.Sin(twoPi * 32 * t));
                        phase += twoPi * f / sr;
                        var env = Math.Min(1, (t - st) / 0.015) * Math.Min(1, (st + len - t) / 0.04);
                        x = (Math.Tanh(2.6 * Math.Sin(phase)) + 0.3 * Math.Sin(2 * phase)) * env * 0.38;
                        x += svf.Run(noise(), Math.Min(6000, f * 2), 3).band * env * 0.12;
                    }
                    break;
                }
                case Sfx.meatSlap:
                {
                    x = Math.Sin(twoPi * (120 - 60 * Math.Min(1, t * 6)) * t * detune) * Math.Exp(-t * 20) * 0.9;
                    var nz = noise();
                    lp2 += (nz - lp2) * 0.35;
                    if (t < 0.008) x += lp2 * 1.2;
                    x += svf.Run(nz, 1200 - 700 * Math.Min(1, t * 5), 2.5).band * Math.Exp(-t * 26) * 1.1;
                    var wet = rng.NextDouble() < 0.3 ? 1.0 : 0.2;
                    lp += (nz - lp) * 0.08;
                    if (t > 0.04 && t < 0.22) x += lp * wet * Math.Exp(-(t - 0.04) * 14) * 1.2;
                    x = Math.Tanh(x * 1.5) * 0.8;
                    break;
                }
                case Sfx.fishFlap:
                {
                    var bump = Math.Sin(Math.Min(1, t / 0.28) * Math.PI);
                    lp += (noise() - lp) * 0.06;
                    x = lp * bump * (0.6 + 0.4 * Math.Sin(twoPi * 22 * t)) * 2.4;
                    break;
                }
                case Sfx.combo1: case Sfx.combo2: case Sfx.combo3: case Sfx.combo4: case Sfx.combo5: case Sfx.combo6:
                {
                    var k = (double)(s - Sfx.combo1);
                    var f = 523.3 * Math.Pow(2, k / 12) * 2;
                    x = (Math.Sin(twoPi * f * t) + 0.3 * Math.Sin(twoPi * f * 2 * t)) * Math.Exp(-t * 12) * 0.4;
                    break;
                }
                case Sfx.comboFull:
                    foreach (var (st, f) in new[] { (0.0, 523.3), (0.1, 659.3), (0.2, 784.0), (0.3, 1046.5) })
                        if (t >= st) x += Math.Sin(twoPi * f * (t - st)) * Math.Exp(-(t - st) * 4) * 0.2;
                    break;
                case Sfx.honk:
                {
                    var f = 330 * detune;
                    phase += twoPi * f / sr;
                    double sq = 0; for (int h = 1; h <= 9; h += 2) sq += Math.Sin(phase * h) / h;
                    x = sq * Math.Min(1, t / 0.02) * Math.Min(1, (0.3 - t) / 0.05) * 0.35;
                    if (t > 0.3) x = 0;
                    break;
                }
            }
            o[i] = (float)x;
        }
        float peak = 0; foreach (var q in o) peak = Math.Max(peak, Math.Abs(q));
        var g = peak > 0.9f ? 0.9f / peak : 1f;
        for (int i = 0; i < n; i++) o[i] = Math.Clamp(o[i] * g, -1f, 1f);
        return o;
    }
}
