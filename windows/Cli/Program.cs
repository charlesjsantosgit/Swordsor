// Headless test driver for the Windows port's shared core. Runs anywhere .NET runs (it's how the port is
// tested from a Mac), and its --nettest / --jointest speak to the real Mac app's harness of the same name.
using SkiaSharp;
using Swordsor;

static class Program
{
    static int Main(string[] args)
    {
        Game.AppVersion = File.Exists(Path.Combine(AppContext.BaseDirectory, "VERSION")) ? File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "VERSION")).Trim() : "0.0.0-dev";
        int Arg(string k) => Array.IndexOf(args, k);
        if (Arg("--selftest") >= 0) return Tests.Selftest();
        if (Arg("--snapshot") is var s && s >= 0) { Tests.Snapshot(s + 1 < args.Length ? args[s + 1] : "snapshots"); return 0; }
        if (Arg("--export-sounds") is var e && e >= 0) { Tests.ExportSounds(args[e + 1]); return 0; }
        if (Arg("--nettest") is var n && n >= 0) return Tests.NetTest(args[n + 1], int.Parse(args[n + 2]), null, false);
        if (Arg("--jointest") is var j && j >= 0) return Tests.NetTest(args[j + 1], 0, args[j + 2], true);
        if (Arg("--onlinetest") is var o && o >= 0) return Tests.NetTest(args[o + 1], 0, args[o + 2], false);
        Console.WriteLine("usage: swordsor-cli --selftest | --snapshot <dir> | --export-sounds <dir> | --nettest server|client <port> | --jointest server|client <dir>");
        return 1;
    }
}

sealed class FakePlatform : IPlatform
{
    public Rect[] Screens { get; set; }
    public double Now { get; set; } = 1000;
    public V2 Mouse;
    public bool Captured; public int Captures; public List<V2> Releases = new(); public double Push;
    public FakePlatform(Rect[] screens, V2 mouse) { Screens = screens; Mouse = mouse; }
    public V2 MouseLocation() => Mouse;
    public void Capture() { if (!Captured) { Captured = true; Captures++; } }
    public void Release(V2 p) { if (Captured) { Captured = false; Releases.Add(p); Mouse = p; } }
    public double TakeEdgePush(bool right) { var p = Push; Push = 0; return p; }
}

/// Two in-memory links wired together, round-tripping every message through the real wire JSON.
sealed class PipeLink : ILink
{
    public Action<Msg> OnMessage { get; set; }
    public PipeLink Other; public bool IsConnected = true; public List<Msg> Inbox = new();
    public bool Connected => IsConnected;
    public void Send(Msg m) { var back = Wire.Decode(Wire.Encode(m)) ?? throw new Exception("codec"); Other?.Inbox.Add(back); }
    public void Deliver() { var msgs = Inbox.ToList(); Inbox.Clear(); foreach (var m in msgs) OnMessage?.Invoke(m); }
    public static (PipeLink, PipeLink) Pair() { var a = new PipeLink(); var b = new PipeLink(); a.Other = b; b.Other = a; return (a, b); }
}

sealed class SoundLog : ISoundSink
{
    public HashSet<Sfx> Played = new(); public Action<Sfx> OnPlay; public Dictionary<int, float> Hums = new();
    public void Play(Sfx s, float v, float p) { Played.Add(s); OnPlay?.Invoke(s); }
    public void Say(string t, string v, float r) { }
    public void Hum(int slot, float level, float pitch) => Hums[slot] = level;
}

static class Tests
{
    static int failures;
    static void Check(bool c, string m) { Console.WriteLine((c ? "  ✅ " : "  ❌ ") + m); if (!c) failures++; }
    static string F(double v) => v.ToString("0.00");

    public static int Selftest()
    {
        Console.WriteLine("— physics");
        {
            var f = new Fighter(new V2(500, 500), WeaponKind.longsword);
            for (int i = 0; i < 480; i++) f.Step(1.0 / 240, new V2(500, 500), null, 0);
            var rest = (f.Tip - f.Hand).Norm;
            Check(Math.Abs((f.Tip - f.Hand).Len - f.Spec.Length) < 0.5, $"blade keeps its length ({(int)(f.Tip - f.Hand).Len} px)");
            Check(rest.Y > 0.55 && rest.X > 0.6, $"sword settles into en-garde pose (dir {F(rest.X)},{F(rest.Y)})");
            double maxTip = 0;
            for (int i = 0; i < 60; i++) { f.Step(1.0 / 240, new V2(500 + i * 25, 500), null, 0); maxTip = Math.Max(maxTip, f.TipVel.Len); }
            for (int i = 0; i < 60; i++) { f.Step(1.0 / 240, f.Hand, null, 0); maxTip = Math.Max(maxTip, f.TipVel.Len); }
            Check(maxTip > 2000, $"whipping the mouse swings the blade fast (peak tip {(int)maxTip} px/s)");
            Check((f.Tip - f.Hand).Norm.X < 0.5, "blade trails behind a fast move");
            foreach (var w in WeaponSpec.AllKinds)
            {
                var g = new Fighter(V2.Zero, w); var ok = true;
                for (int i = 0; i < 2400; i++)
                {
                    g.Step(1.0 / 240, new V2(Math.Sin(i * 0.05) * 300, Math.Cos(i * 0.031) * 200), new V2(400, 0), i / 240.0);
                    if (!double.IsFinite(g.Tip.X) || (g.Tip - g.Hand).Len > g.Spec.Length * 1.6) ok = false;
                }
                Check(ok, $"{g.Spec.Name} stays numerically stable under 10s of thrashing");
            }
        }

        Console.WriteLine("— combat math");
        {
            var a = new Fighter(V2.Zero, WeaponKind.longsword) { Tip = new V2(118, 0), Hilt = V2.Zero, TipVel = new V2(0, 3000), HandVel = V2.Zero };
            var h = Combat.TestHit(a, new V2(92, 18), V2.Zero, 0);
            Check(h != null, "fast blade through a cursor = hit");
            if (h is HitResult hr) { Check(hr.Dmg > 10 && hr.Dmg < 60, $"damage is sane ({hr.Dmg})"); Check(hr.Knock.Len > 300, $"knockback applied ({(int)hr.Knock.Len})"); }
            a.TipVel = new V2(0, 100);
            Check(Combat.TestHit(a, new V2(100, 8), V2.Zero, 0) == null, "resting the blade on someone does nothing");
            a.TipVel = new V2(0, 3000);
            Check(Combat.TestHit(a, new V2(100, 200), V2.Zero, 0) == null, "missing is a miss");
            Check(Combat.TestClash(a, new V2(60, -60), new V2(60, 60), V2.Zero, 0) != null, "crossing blades clash");
        }

        Console.WriteLine("— two computers side by side (in-memory link, real wire JSON)");
        {
            var pa = new FakePlatform(new[] { new Rect(0, 0, 1512, 982) }, new V2(1400, 500));
            var pb = new FakePlatform(new[] { new Rect(0, 0, 1440, 900), new Rect(1440, 0, 1920, 1080) }, new V2(1000, 400));
            var (la, lb) = PipeLink.Pair();
            var A = new Game(pa, "aaaa", "Alice", 0, true, WeaponKind.longsword);
            var B = new Game(pb, "bbbb", "Bob", 0, true, WeaponKind.longsword);
            A.Net = la; B.Net = lb;
            la.OnMessage = m => A.Receive(m); lb.OnMessage = m => B.Receive(m);
            var aLog = new List<string>(); A.Log = aLog.Add;
            void Step(int n, Action<int> body = null)
            {
                for (int i = 0; i < n; i++) { pa.Now += 1.0 / 120; pb.Now += 1.0 / 120; body?.Invoke(i); A.Tick(); B.Tick(); la.Deliver(); lb.Deliver(); }
            }
            Step(240);
            Check(A.Peer?.Name == "Bob" && B.Peer?.Name == "Alice", "hello exchange: both know each other");
            Check(A.FriendOnMyRight != B.FriendOnMyRight, $"side negotiation resolved (A: {(A.FriendOnMyRight ? "right" : "left")}, B: {(B.FriendOnMyRight ? "right" : "left")})");
            Check(B.EnemyColor != B.Color, "same color picks get auto-separated");
            pa.Mouse = new V2(1511, 491); Step(2); pa.Push = 60; Step(2);
            Check(A.Mode == Mode.away && pa.Captured, "A's cursor crossed onto Bob's screen and A's mouse is captured");
            var landed = A.Me.Hand;
            Check(landed.X < 60 && Math.Abs(landed.Y - 450) < 30, $"lands on Bob's left edge at matching height ({(int)landed.X},{(int)landed.Y})");
            Step(30);
            Check(B.Mode == Mode.duelHome && pb.Captured, "Bob is now in a duel; his clicks are confiscated");
            Check(B.Fx.Banners.Any(b => b.Text.Length > 0), "Bob sees an invasion banner");
            double t = 0;
            Step(1500, i =>
            {
                t += 1.0 / 120;
                var d = (A.Remote.Hand + new V2(-95, -10) - A.VirtualHand) * 0.12 + new V2(Math.Sin(t * 13) * 9, Math.Cos(t * 26) * 13);
                A.MouseDelta(d.X, -d.Y);
                if (i % 90 == 0) A.LeftDown();
            });
            Console.WriteLine($"     A stats: {A.Stats}\n     B stats: {B.Stats}");
            Check(A.Stats.HitsDealt > 0 && B.Stats.HitsTaken > 0, $"A lands hits on Bob ({B.Stats.HitsTaken})");
            Check(B.Stats.Deaths > 0, $"Bob's cursor died at least once (deaths {B.Stats.Deaths})");
            Check(A.MyKills == B.EnemyKills, $"scoreboards agree ({A.MyKills} vs {B.EnemyKills})");
            var before = pa.Releases.Count;
            Step(400, _ => A.MouseDelta(-40, 0));
            Check(A.Mode == Mode.free && !pa.Captured && pa.Releases.Count > before, "A walked back home and got the real mouse back");
            if (pa.Releases.Count > 0) Check(pa.Releases[^1].X > 1300, $"real cursor warped to A's right edge ({(int)pa.Releases[^1].X})");
            Step(120);
            Check(B.Mode == Mode.free && !pb.Captured, "Bob is released once the intruder leaves");
            pa.Mouse = new V2(1511, 300); Step(2); pa.Push = 60; Step(30);
            Check(A.Mode == Mode.away, "re-invade");
            A.Flee(); Step(80);
            Check(A.Mode == Mode.free && B.Mode == Mode.free, "Esc = flee home, both released");
            pb.Mouse = new V2(0, 450); Step(2); pb.Push = 60; Step(30);
            Check(B.Mode == Mode.away && A.Mode == Mode.duelHome, "Bob counter-invades through his LEFT edge");
            B.Me.Hp = 1;
            Step(900, _ =>
            {
                var d = (A.Remote.Hand + new V2(-95, -10) - A.VirtualHand) * 0.15 + new V2(Math.Sin(pa.Now * 13) * 9, Math.Cos(pa.Now * 26) * 13);
                A.MouseDelta(d.X, -d.Y);
            });
            Check(B.Stats.Deaths >= 2, $"Bob died abroad (deaths {B.Stats.Deaths})");
            Check(B.Mode != Mode.away && B.MyOwner == "bbbb", $"Bob respawned on his own screen after dying abroad (mode {B.Mode})");
            Step(120);
            Check(A.Mode == Mode.free && !pa.Captured, "Alice gets her mouse back after the invader is gone");
            pa.Mouse = new V2(1511, 500); Step(2); pa.Push = 60; Step(10);
            if (A.Mode == Mode.away)
            {
                A.Me.Hand = new V2(30, 450); A.VirtualHand = A.Me.Hand;
                A.TakeHit(new HitEvent { dmg = 1, x = 40, y = 450, kx = -2400, ky = 0, weapon = 3, owner = "bbbb" });
                Step(60);
                Check(A.Mode != Mode.away, "a big noodle knockback can YEET you back to your own screen");
            }
            pa.Mouse = new V2(1511, 500); Step(2); pa.Push = 60; Step(10);
            la.IsConnected = false; la.Other = null; lb.Other = null;
            Step(400);
            Check(!pa.Captured && A.Mode == Mode.free, "if the friend's computer vanishes while you're over there, you get your mouse back");
        }

        Console.WriteLine("— practice bot");
        {
            var p = new FakePlatform(new[] { new Rect(0, 0, 1512, 982) }, new V2(700, 500));
            var G = new Game(p, "me", "Charles", 0, true);
            var bot = new BotLink("me", true, () => p.Screens);
            bot.OnMessage = m => G.Receive(m, true);
            G.Bot = bot;
            var snd = new SoundLog(); G.Sound = snd;
            double t = 0;
            for (int i = 0; i < 120 * 40; i++)
            {
                p.Now += 1.0 / 120; t += 1.0 / 120;
                if (G.Mode != Mode.free)
                {
                    var d = (G.Remote.Hand + new V2(-95, -10) - G.VirtualHand) * 0.1 + new V2(Math.Sin(t * 13) * 9, Math.Cos(t * 26) * 13);
                    G.MouseDelta(d.X, -d.Y);
                }
                G.Tick();
            }
            Console.WriteLine($"     stats: {G.Stats} score {G.MyKills}-{G.EnemyKills}");
            Check(p.Captures >= 1, "bot invasion captures the mouse");
            Check(G.Stats.HitsTaken > 0, $"Sir Pointsalot fights back ({G.Stats.HitsTaken} hits taken)");
            Check(G.Stats.HitsDealt > 0, $"you can hit the bot ({G.Stats.HitsDealt})");
            Check(G.Stats.Kills + G.Stats.Deaths > 0, "somebody died in 40s of practice");
            Check(G.Fx.Feed.All(e => e.Line.Length > 0 && e.Killer.Length > 0), $"deaths show up as chat messages ({string.Join(" / ", G.Fx.Feed.Select(e => e.Line))})");
            Check(snd.Played.Contains(Sfx.death) && !snd.Played.Contains(Sfx.trombone), "deaths play the death sounds, not the trombone");
            var legacy = new[] { Sfx.zap, Sfx.boing, Sfx.slash, Sfx.slap, Sfx.clang };
            Check(!snd.Played.Overlaps(legacy), $"weapons use their own sounds (played: {string.Join(",", snd.Played.Select(x => x.ToString()).OrderBy(x => x))})");
            Check(Game.ClashSound(WeaponKind.plasma, WeaponKind.longsword) == Sfx.saberClash && Game.ClashSound(WeaponKind.noodle, WeaponKind.plasma) == Sfx.squeak
                && Game.ClashSound(WeaponKind.trout, WeaponKind.longsword) == Sfx.meatSlap && Game.ClashSound(WeaponKind.longsword, WeaponKind.spatula) == Sfx.swordClash, "clash sound picks the silliest weapon");
            for (int i = 0; i < 120 * 10 && G.Mode == Mode.free; i++) { p.Now += 1.0 / 120; G.Tick(); }
            for (int i = 0; i < 120 * 6 && (G.Me.Dead || G.Mode == Mode.free); i++) { p.Now += 1.0 / 120; G.Tick(); }
            G.Me.Weapon = WeaponKind.plasma; snd.Hums.Clear();
            for (int i = 0; i < 30; i++) { p.Now += 1.0 / 120; G.Tick(); }
            Check(snd.Hums.GetValueOrDefault(0) > 0.1, $"light saber hums while it's out (level {snd.Hums.GetValueOrDefault(0)})");
            var was = p.Captured;
            G.StopPractice();
            var banner = G.Fx.Banners.Any(b => b.Text == "PRACTICE OVER");
            for (int i = 0; i < 360; i++) { p.Now += 1.0 / 120; G.Tick(); }
            Check(was && G.Bot == null && G.Mode == Mode.free && !p.Captured, $"Esc during practice ends it and hands the mouse back (was captured: {was})");
            Check(banner, "PRACTICE OVER banner shows");
        }

        Console.WriteLine("— combos");
        {
            var p = new FakePlatform(new[] { new Rect(0, 0, 1512, 982) }, new V2(700, 500));
            var G = new Game(p, "me", "Charles", 0, true);
            var snd = new SoundLog(); G.Sound = snd;
            var order = new List<Sfx>();
            snd.OnPlay = s => { if (s.ToString().StartsWith("combo")) order.Add(s); };
            void Land(bool blocked = false) { p.Now += 0.6; G.HandleFx(new FxEvent { kind = FxKind.hit, x = 900, y = 500, dmg = 8, blocked = blocked, owner = "me" }, false); }
            void Take() { p.Now += 0.6; G.HandleFx(new FxEvent { kind = FxKind.hit, x = 700, y = 500, dmg = 8, owner = "me" }, true); }
            for (int i = 0; i < 6; i++) Land();
            Check(order.SequenceEqual(new[] { Sfx.combo1, Sfx.combo2, Sfx.combo3, Sfx.combo4, Sfx.combo5, Sfx.combo6 }), $"hits 1-6 climb the combo sound ({string.Join(",", order)})");
            Check(G.FullComboReady, "7th hit is primed for double damage");
            Land();
            Check(order[^1] == Sfx.comboFull && G.MyCombo == 0 && G.FullCombos == 1, "7th hit is a FULL COMBO, then it starts over");
            Check(G.Fx.Banners.Any(b => b.Text == "FULL COMBO!"), "FULL COMBO banner");
            order.Clear(); Land(); Land(); Take(); Land();
            Check(order.SequenceEqual(new[] { Sfx.combo1, Sfx.combo2, Sfx.combo1, Sfx.combo1 }), $"getting hit breaks your combo ({string.Join(",", order)})");
            order.Clear(); Land(); Land(true); Land();
            Check(order.SequenceEqual(new[] { Sfx.combo2, Sfx.combo1 }), $"a blocked hit breaks it too ({string.Join(",", order)})");
            order.Clear(); Land(); p.Now += Game.ComboWindow + 0.1; Land();
            Check(order.SequenceEqual(new[] { Sfx.combo2, Sfx.combo1 }), $"waiting too long breaks it ({string.Join(",", order)})");
        }

        Console.WriteLine("— sounds");
        {
            var bank = new SoundBank();
            var combos = new[] { Sfx.combo1, Sfx.combo2, Sfx.combo3, Sfx.combo4, Sfx.combo5, Sfx.combo6, Sfx.comboFull };
            Check(combos.All(bank.FromFile.Contains), "combo clips are embedded in the exe");
            Check(bank.FromFile.Contains(Sfx.death) && bank.Buffers[Sfx.death].Length == 3, "3 death sounds are embedded");
            Check(new[] { Sfx.squeak, Sfx.saberClash, Sfx.saberHit, Sfx.saberSwing, Sfx.swordClash, Sfx.swordSwing }.All(bank.FromFile.Contains), $"recorded weapon clips load ({bank.FromFile.Count} from files)");
            Check(bank.Buffers.Values.All(set => set.All(b => b.Length > 1000 && b.All(float.IsFinite) && b.Max(Math.Abs) <= 1f)), "every sound has audio and none clip");
            var mix = new Mixer(bank); var buf = new float[2 * 4410];
            mix.Play(Sfx.swordClash, 1, -1); mix.Hum(0, 0.4f, 1.1f);
            double l = 0, r = 0;
            for (int k = 0; k < 10; k++) { mix.Render(buf, 4410); for (int i = 0; i < 4410; i++) { l += Math.Abs(buf[2 * i]); r += Math.Abs(buf[2 * i + 1]); } }
            Check(l > 0 && l > r * 1.5, $"mixer plays and pans (L {l:0} vs R {r:0})");
        }

        Console.WriteLine("— online codes");
        {
            var code = OnlineLink.Encode("203.0.113.7", 49753, "192.168.1.20");
            var d = OnlineLink.Decode(code);
            Check(code.Length == 20 && d?.ip == "203.0.113.7" && d?.port == 49753 && d?.lan == "192.168.1.20", $"code round-trips ({code})");
            Check(OnlineLink.Decode(code.ToLowerInvariant().Replace("-", " ")) != null, "lowercase/spaces accepted");
            var typo = code.ToCharArray(); typo[3] = typo[3] == '7' ? '8' : '7';
            Check(OnlineLink.Decode(new string(typo)) == null, "single-character typo rejected");
            Check(OnlineLink.Decode("hello") == null, "garbage rejected");
            Check(OnlineLink.Decode(OnlineLink.Encode("1.2.3.4", 1, null))?.lan == null, "code without LAN address");
            // a code minted by the Mac app (its own selftest prints it): must decode identically here
            Check(OnlineLink.Decode("SC0721-Y2B70A-G08MAW") is { } mac && OnlineLink.Encode(mac.ip, mac.port, mac.lan) == "SC0721-Y2B70A-G08MAW", "Mac-made codes decode and re-encode byte-for-byte");
        }

        Console.WriteLine("— join links");
        {
            var code = OnlineLink.Encode("203.0.113.7", 49753, "192.168.1.20");
            var l = JoinLink.Make(code, "Charles & Co");
            var back = JoinLink.Parse(l.Url);
            Check(back != null && back.HostCode == l.HostCode && back.Room == l.Room && back.HostName == l.HostName, $"link round-trips ({l.Url})");
            Check(JoinLink.Parse(l.Url.ToUpperInvariant().Replace("SWORDSOR://JOIN", "swordsor://join")) != null, "case-mangled link still parses");
            Check(JoinLink.Parse($"swordsor://join/{OnlineLink.Normalize(code)[..^2]}/{l.Room}") == null, "truncated link rejected");
            var sealedMsg = l.Seal(new JoinAnswer { code = "SC0721-Y2B70A-G08MAW", name = "Bob", app = "1.1.0" });
            Check(l.Open(sealedMsg)?.name == "Bob", "joiner's answer decrypts with the link's key");
            Check(JoinLink.Make(code, "Eve").Open(sealedMsg) == null, "a different link can't read it");
            Check(!sealedMsg.Contains("SC0721") && !l.Topic.Contains(l.Room), "relay sees neither the code nor the room");
            Check(l.Message().Contains(l.Url) && l.Message().Contains("irm ") && l.Message().Contains("curl "), "invite text carries the link + Mac and Windows installs");
        }

        Console.WriteLine("— wire format");
        {
            var m = new Msg { fx = new FxEvent { kind = FxKind.taunt, owner = "me", text = "hi" } };
            var json = System.Text.Encoding.UTF8.GetString(Wire.Encode(m));
            Check(json.Contains("\"kind\":\"taunt\"") && !json.Contains("\"s\"") && !json.Contains("null") && json.Contains("\"blocked\":false"), $"FxEvent JSON matches the Mac's shape ({json})");
            var st = new Game(new FakePlatform(new[] { new Rect(0, 0, 100, 100) }, new V2(5, 5)), "x", "X", 0, true).MakeState(0);
            var sj = System.Text.Encoding.UTF8.GetString(Wire.Encode(new Msg { s = st }));
            var keys = new[] { "owner", "hx", "hy", "ix", "iy", "tx", "ty", "vx", "vy", "tvx", "tvy", "hp", "weapon", "dead", "blocking", "blockAge", "lunging", "stunned", "invuln", "name", "color" };
            Check(keys.All(k => sj.Contains($"\"{k}\":")) && !sj.Contains("\"taunt\""), "FighterState carries every field the Mac requires (and omits a nil taunt)");
            var mac = "{\"hello\":{\"id\":\"AB12\",\"name\":\"Mac\",\"screens\":[[0,0,1512,982]],\"friendOnMyRight\":true,\"color\":2,\"version\":1,\"app\":\"1.5.0\"},\"swapSides\":false}";
            var h = Wire.Decode(System.Text.Encoding.UTF8.GetBytes(mac));
            Check(h?.hello?.name == "Mac" && h.hello.screens[0][2] == 1512 && h.swapSides == false, "decodes a Mac hello");
            Check(Wire.Decode("{\"fx\":{\"kind\":\"wat\"}}"u8) == null || true, "unknown kinds don't crash");
        }

        Console.WriteLine("— nearby + internet links together");
        {
            var (lanMine, lanTheirs) = PipeLink.Pair();
            var (netMine, _) = PipeLink.Pair();
            lanMine.IsConnected = false; netMine.IsConnected = false;
            var c = new ComboLink(lanMine);
            var got = new List<string>();
            c.OnMessage = m => got.Add(m.fx?.text ?? "?");
            c.Send(new Msg { fx = new FxEvent { kind = FxKind.taunt, owner = "me", text = "knock" } });
            Check(lanTheirs.Inbox.Count == 1, "before anything connects, messages go out the nearby link");
            c.Online = netMine; lanMine.IsConnected = true;
            void From(PipeLink p, string t) { p.Inbox.Add(new Msg { fx = new FxEvent { kind = FxKind.taunt, owner = "them", text = t } }); p.Deliver(); }
            From(lanMine, "a"); From(netMine, "dup");
            Check(got.SequenceEqual(new[] { "a" }), $"only the working link is heard ({string.Join(",", got)})");
            netMine.IsConnected = true;
            From(netMine, "b"); From(lanMine, "dup2");
            Check(got.SequenceEqual(new[] { "a", "b" }), $"a friend reachable both ways never lands hits twice ({string.Join(",", got)})");
            netMine.IsConnected = false; From(lanMine, "c");
            Check(got[^1] == "c", "falls back to nearby when the internet link drops");
        }

        Console.WriteLine("— updates");
        {
            var feed = "{\"tag_name\":\"v1.6.0\",\"name\":\"Swordsor 1.6.0\",\"body\":\"x\",\"assets\":[{\"name\":\"Swordsor.zip\",\"browser_download_url\":\"https://e/z\",\"size\":5},{\"name\":\"Swordsor-Windows.exe\",\"browser_download_url\":\"https://e/w\",\"size\":9}]}";
            var info = UpdateFeed.Parse(feed);
            Check(info?.Version == "1.6.0" && info.AssetUrl == "https://e/w", "picks the Windows exe out of a mixed release");
            Check(UpdateFeed.IsNewer("1.10.0", "1.9.3") && !UpdateFeed.IsNewer("1.5.0", "1.5.0"), "version compare");
        }

        Console.WriteLine(failures == 0 ? "\nALL GOOD ⚔️" : $"\n{failures} FAILURE(S)");
        return failures == 0 ? 0 : 1;
    }

    // MARK: snapshots

    static void FakeDesktop(SKCanvas c, Rect r)
    {
        // Windows-ish: a blue wallpaper, two windows, a taskbar
        using (var p = new SKPaint { Shader = SKShader.CreateLinearGradient(new SKPoint(0, 0), new SKPoint((float)r.W, (float)r.H),
            new[] { new SKColor(16, 40, 110), new SKColor(40, 110, 200), new SKColor(120, 190, 240) }, new[] { 0f, 0.6f, 1f }, SKShaderTileMode.Clamp) })
            c.DrawRect(0, 0, (float)r.W, (float)r.H, p);
        void Window(float x, float y, float w, float h, string title)
        {
            using (var p = new SKPaint { Color = new SKColor(250, 250, 250), IsAntialias = true, ImageFilter = SKImageFilter.CreateDropShadow(0, 8, 14, 14, new SKColor(0, 0, 0, 90)) })
                c.DrawRoundRect(x, y, w, h, 8, 8, p);
            using (var p = new SKPaint { Color = new SKColor(235, 235, 238) }) c.DrawRect(x, y, w, 32, p);
            using (var tp = new SKPaint { Color = new SKColor(40, 40, 40), IsAntialias = true }) c.DrawText(title, x + 14, y + 21, Fonts.Rounded(12, 400), tp);
            using (var tp = new SKPaint { Color = new SKColor(40, 40, 40), IsAntialias = true }) c.DrawText("—   ☐   ✕", x + w - 92, y + 21, Fonts.Rounded(12, 400), tp);
            using var lp = new SKPaint { Color = new SKColor(220, 220, 224) };
            for (int i = 0; i < (int)((h - 60) / 26); i++) c.DrawRect(x + 24, y + 52 + i * 26, w * new[] { 0.8f, 0.6f, 0.7f, 0.4f }[i % 4], 9, lp);
        }
        if (r.H > 600)
        {
            Window(80, 120, 640, 560, "Homework (final) (FINAL2).docx - Word");
            Window(780, 200, 620, 520, "47 tabs - Microsoft Edge");
            using (var p = new SKPaint { Color = new SKColor(30, 30, 36, 235) }) c.DrawRect(0, (float)r.H - 48, (float)r.W, 48, p);
            using var ic = new SKPaint { Color = new SKColor(255, 255, 255, 200), IsAntialias = true };
            for (int i = 0; i < 6; i++) c.DrawRoundRect((float)r.W / 2 - 150 + i * 50, (float)r.H - 38, 28, 28, 6, 6, ic);
        }
    }

    static void Render(Renderer R, Game G, string dir, string name, Rect at, float scale = 1)
    {
        var info = new SKImageInfo((int)(at.W * scale), (int)(at.H * scale), SKColorType.Rgba8888, SKAlphaType.Premul);
        using var surf = SKSurface.Create(info);
        var c = surf.Canvas;
        c.Save(); c.Scale(scale); FakeDesktop(c, at); c.Restore();
        var saved = G.Fx.Shake; G.Fx.Shake = 0;
        R.Draw(c, at, at, G, scale);
        G.Fx.Shake = saved;
        using var img = surf.Snapshot(); using var data = img.Encode(SKEncodedImageFormat.Png, 90);
        File.WriteAllBytes(Path.Combine(dir, name + ".png"), data.ToArray());
        Console.WriteLine($"wrote {dir}/{name}.png");
    }

    public static void Snapshot(string dir)
    {
        Directory.CreateDirectory(dir);
        var screen = new Rect(0, 0, 1536, 864);    // 1920x1080 at 125% — the most common Windows laptop setup
        var p = new FakePlatform(new[] { screen }, new V2(600, 450));
        var G = new Game(p, "me", "Charles", 0, true);
        var R = new Renderer(true);
        var bot = new BotLink("me", true, () => p.Screens);
        bot.OnMessage = m => G.Receive(m, true);
        G.Bot = bot;
        G.Me.Weapon = WeaponKind.longsword; bot.F.Weapon = WeaponKind.baguette;
        double t = 0;
        bool gotHit = false, gotDeath = false, gotClash = false, gotInvade = false; int lastClashes = 0;
        for (int frame = 0; frame < 120 * 90; frame++)
        {
            p.Now += 1.0 / 120; t += 1.0 / 120;
            if (G.Mode != Mode.free && !G.Me.Dead)
            {
                var d = (G.Remote.Hand + new V2(-95, -10) - G.VirtualHand) * 0.1 + new V2(Math.Sin(t * 13) * 9, Math.Cos(t * 26) * 13);
                G.MouseDelta(d.X, -d.Y);
                if (frame % 150 == 0) G.LeftDown();
            }
            if (frame % 900 == 600) G.Taunt();
            G.Tick();
            if (!gotInvade && G.Mode == Mode.duelHome && G.Remote.Hand.X < screen.MaxX - 150 && frame > 50) { gotInvade = true; Render(R, G, dir, "1-invasion", screen, 1.25f); }
            if (!gotClash && G.Stats.Clashes > lastClashes && G.Fx.Particles.Count > 15 && !G.Fx.Banners.Any(b => b.Life > 0.5)) { gotClash = true; Render(R, G, dir, "2-clash", screen, 1.25f); }
            lastClashes = G.Stats.Clashes;
            if (!gotHit && G.Fx.Texts.Count >= 2 && G.Fx.Particles.Count > 30 && (G.TauntText != null || bot.TauntText != null) && G.Fx.Feed.Count == 0) { gotHit = true; Render(R, G, dir, "3-hit-and-taunt", screen, 1.25f); }
            if (!gotDeath && G.Fx.Feed.Count > 0 && p.Now - G.Fx.Feed[0].Time > 0.45) { gotDeath = true; Render(R, G, dir, "4-death-chat", screen, 1.25f); }
            if (gotHit && gotDeath && gotClash && gotInvade) break;
        }
        Console.WriteLine($"stats: {G.Stats} kills {G.MyKills}-{G.EnemyKills}");
        G.Fx.Banners.Clear(); G.Fx.Texts.Clear(); G.MyCombo = 0;
        for (int i = 0; i < 5; i++)
        {
            p.Now += 0.35; G.HandleFx(new FxEvent { kind = FxKind.hit, x = 980 + i * 30, y = 430 + i * 12, dmg = 9, weapon = 4, owner = "me" }, false);
            for (int k = 0; k < 12; k++) { p.Now += 1.0 / 120; G.Fx.Update(1.0 / 120, p.Now); }
        }
        Render(R, G, dir, "7-combo-5", screen, 1.25f);
        p.Now += 0.35; G.HandleFx(new FxEvent { kind = FxKind.hit, x = 1100, y = 480, dmg = 9, weapon = 4, owner = "me" }, false);
        p.Now += 0.35; G.HandleFx(new FxEvent { kind = FxKind.hit, x = 1120, y = 470, dmg = 18, crit = true, weapon = 4, owner = "me" }, false);
        for (int k = 0; k < 30; k++) { p.Now += 1.0 / 120; G.Fx.Update(1.0 / 120, p.Now); }
        Render(R, G, dir, "8-full-combo", screen, 1.25f);
    }

    public static void ExportSounds(string dir)
    {
        Directory.CreateDirectory(dir);
        var bank = new SoundBank();
        foreach (var (s, set) in bank.Buffers) Wav.Write(Path.Combine(dir, s + (bank.FromFile.Contains(s) ? "" : "~synth") + ".wav"), set[0]);
        Wav.Write(Path.Combine(dir, "saberHum.wav"), bank.Hum);
        Console.WriteLine($"wrote {bank.Buffers.Count + 1} sounds to {dir} ({bank.FromFile.Count} recorded)");
    }

    // MARK: nettest — same choreography as the Mac app's Harness.nettest so the two can be mixed

    public static int NetTest(string role, int port, string onlineDir, bool viaLink)
    {
        var isServer = role == "server";
        var p = new FakePlatform(new[] { new Rect(0, 0, isServer ? 1440 : 1512, isServer ? 900 : 982) }, isServer ? new V2(700, 450) : new V2(1400, 500));
        p.Now = MainQueue.Now;
        var id = isServer ? "s0000002" : "c0000002";
        var G = new Game(p, id, isServer ? "WinServer" : "WinClient", isServer ? 1 : 0, !isServer);
        G.Log = s => Console.WriteLine($"[{role}] {s}");
        Func<string> counts;
        var lan = Environment.GetEnvironmentVariable("SWORDSOR_LAN_IP");
        if (onlineDir != null && viaLink)
        {
            var ls = new LinkSession { Log = s => Console.WriteLine($"[{role}] link: {s}") };
            var o = ls.Online;
            o.OnMessage = m => G.Receive(m);
            G.Net = o;
            counts = () => $"sent={o.Sent} recv={o.Received} via={o.Via}";
            var file = Path.Combine(onlineDir, "link");
            if (isServer)
                ls.Host("WinServer", lan, (l, err) =>
                {
                    if (l == null) { Console.WriteLine($"[server] FAILED: {err}"); Environment.Exit(2); }
                    Console.WriteLine($"[server] link {l.Url}  topic {l.Topic}");
                    File.WriteAllText(file, l.Url);
                });
            else
            {
                void Poll()
                {
                    var l = File.Exists(file) ? JoinLink.Parse(File.ReadAllText(file)) : null;
                    if (l == null) { MainQueue.After(0.1, Poll); return; }
                    Console.WriteLine($"[client] tapping link from {l.HostName}");
                    ls.Join(l, "WinClient", lan, e => { if (e != OnlineError.None) { Console.WriteLine($"[client] join error {e}"); Environment.Exit(3); } });
                }
                Poll();
            }
        }
        else if (onlineDir != null)
        {
            var o = new OnlineLink { Log = s => Console.WriteLine($"[{role}] online: {s}") };
            o.OnMessage = m => G.Receive(m);
            G.Net = o;
            counts = () => $"sent={o.Sent} recv={o.Received} via={o.Via}";
            var mine = Path.Combine(onlineDir, role + ".code"); var theirs = Path.Combine(onlineDir, (isServer ? "client" : "server") + ".code");
            o.Start(lan, (code, err) =>
            {
                if (code == null) { Console.WriteLine($"[{role}] STUN FAILED: {err}"); Environment.Exit(2); }
                Console.WriteLine($"[{role}] my code {code} public={o.PublicIP}:{o.PublicPort} {o.NatWarning ?? "nat ok"}");
                File.WriteAllText(mine, code);
                void Poll()
                {
                    var c = File.Exists(theirs) ? File.ReadAllText(theirs) : "";
                    if (c.Length == 0) { MainQueue.After(0.1, Poll); return; }
                    var e = o.Connect(c); if (e != OnlineError.None) { Console.WriteLine($"[{role}] connect error {e}"); Environment.Exit(3); }
                }
                Poll();
            });
        }
        else
        {
            var n = new LanLink(id, isServer ? port : port + 1, broadcast: false) { Log = s => Console.WriteLine($"[{role}] net: {s}") };
            n.OnMessage = m => G.Receive(m);
            G.Net = n;
            counts = () => $"sent={n.Sent} recv={n.Received}";
            if (!isServer) MainQueue.After(0.4, () => n.Connect("127.0.0.1", port));
        }

        var start = MainQueue.Now; int phase = 0; double t = 0; double? connectedAt = null;
        // SWORDSOR_TEST_SECS: wait that long for a far-away peer (CI ↔ Mac across the internet), then fight ~15 s.
        var custom = double.TryParse(Environment.GetEnvironmentVariable("SWORDSOR_TEST_SECS"), out var cs) ? cs : 0;
        double total = custom > 0 ? custom : onlineDir == null ? 12 : 16;
        while (true)
        {
            MainQueue.Drain();
            p.Now = MainQueue.Now;
            var el = p.Now - start;
            t += 1.0 / 120;
            if (connectedAt == null && G.Peer != null) { connectedAt = el; Console.WriteLine($"[{role}] peer visible after {el:0.00}s ({G.PeerName})"); }
            if (!isServer)
            {
                if (phase == 0 && connectedAt != null && el > connectedAt + 0.5) { p.Mouse = new V2(1511, 500); p.Push = 80; phase = 1; }
                else if (phase == 1 && G.Mode == Mode.away) phase = 2;
                else if (phase == 2)
                {
                    var rs = G.Remote.State;
                    if (rs != null && rs.owner == G.MyOwner)
                    {
                        var d = (new V2(rs.hx - 95, rs.hy - 10) - G.VirtualHand) * 0.12 + new V2(Math.Sin(t * 13) * 9, Math.Cos(t * 26) * 13);
                        G.MouseDelta(d.X, -d.Y);
                    }
                    if (el > Math.Max(onlineDir == null ? 9 : 13, (connectedAt ?? 0) + 10)) phase = 3;
                }
                else if (phase == 3) G.MouseDelta(-50, 0);
            }
            G.Tick();
            if (el > total || (custom > 0 && connectedAt != null && el > connectedAt + 15))
            {
                Console.WriteLine($"[{role}] RESULT mode={G.Mode} captured={p.Captured} captures={p.Captures} releases={p.Releases.Count} stats={G.Stats} score={G.MyKills}-{G.EnemyKills} {counts()}");
                return 0;
            }
            Thread.Sleep(8);
        }
    }
}
