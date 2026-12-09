// Port of Sources/Game.swift — the whole game, platform-independent.
namespace Swordsor;

public interface IPlatform
{
    Rect[] Screens { get; }
    double Now { get; }
    V2 MouseLocation();
    void Capture();
    void Release(V2 warpTo);
    double TakeEdgePush(bool facingRight);
}

public interface ILink
{
    Action<Msg> OnMessage { get; set; }
    bool Connected { get; }
    void Send(Msg m);
}

public enum Sfx
{
    whoosh, clang, slash, bread, slap, boing, zap, spatula, trombone, respawn, alarm, portal, parry, fanfare, block, lunge, honk,
    swordSwing, swordHit, swordClash, swordDraw,
    saberSwing, saberHit, saberClash, saberIgnite, saberOff,
    squeak, squeakSmall,
    meatSlap, fishFlap,
    combo1, combo2, combo3, combo4, combo5, combo6, comboFull,
    death,
}

public interface ISoundSink
{
    void Play(Sfx s, float volume, float pan);
    void Say(string text, string voice, float rate);
    void Hum(int slot, float level, float pitch);
}

public enum Mode { free, duelHome, away }

public sealed class PeerInfo { public string Id, Name; public Rect[] Screens; public int Color; public bool IsBot; }

public sealed class RemoteView
{
    public FighterState State;
    public double LastHeard = -100;
    public V2 Hand, Hilt, Tip, Vel, TipVel;
    bool initialized; string lastOwner = "";
    public readonly Cosmetics Cosmetics = new();

    public void Receive(FighterState s, double now)
    {
        var teleport = !initialized || s.owner != lastOwner || s.dead != (State?.dead ?? false);
        State = s; LastHeard = now; lastOwner = s.owner;
        Vel = new V2(s.vx, s.vy); TipVel = new V2(s.tvx, s.tvy);
        if (teleport)
        {
            Hand = new V2(s.hx, s.hy); Hilt = new V2(s.ix, s.iy); Tip = new V2(s.tx, s.ty);
            Cosmetics.Reset();
            initialized = true;
        }
    }

    public void Smooth(double dt)
    {
        var s = State; if (s == null) return;
        var k = 1 - Math.Exp(-dt * 40);
        var tH = new V2(s.hx, s.hy); var tI = new V2(s.ix, s.iy); var tT = new V2(s.tx, s.ty);
        Hand = Hand.Lerp(tH, k); Hilt = Hilt.Lerp(tI, k); Tip = Tip.Lerp(tT, k);
        var L = (tT - tI).Len;
        if (L > 1) Tip = Hilt + (Tip - Hilt).Norm * L;
    }

    public bool Fresh(double now) => State != null && now - LastHeard < 1.2;
}

public sealed class GameStats { public int HitsDealt, HitsTaken, Clashes, Crossings, Deaths, Kills, Parries;
    public override string ToString() => $"(hitsDealt: {HitsDealt}, hitsTaken: {HitsTaken}, clashes: {Clashes}, crossings: {Crossings}, deaths: {Deaths}, kills: {Kills}, parries: {Parries})"; }

public sealed class Game
{
    public readonly IPlatform Platform;
    public ISoundSink Sound;
    public ILink Net;
    public static string AppVersion = "0";
    public Action<string, string> OnPeerApp;
    public BotLink Bot;
    public ILink Link => (ILink)Bot ?? Net;

    public readonly string Id;
    public string Name;
    public int Color;
    public bool FriendOnMyRight;
    public double SideStamp;
    public bool ShowIdleSword = true, Announcer = true;
    public Action<string> Log;

    public Mode Mode = Mode.free;
    public PeerInfo Peer;
    public readonly Fighter Me;
    public readonly Cosmetics MyCos = new();
    public readonly RemoteView Remote = new();
    public WeaponKind? ReadyWeapon;
    public readonly Effects Fx = new();

    public V2 VirtualHand, PendingDelta, KnockVel;
    public double LastKnockAt = -10, GraceUntil, HitCooldownUntil, ClashCooldownUntil, LastSend, LastHello = -10, HelloReceivedAt = -100;
    public double? EnemyGoneSince;
    public string TauntText; public double TauntUntil;
    public int MyKills, EnemyKills, Streak;
    public double LastKillAt = -100, ChampionUntil;
    public bool FirstBloodDone;
    public V2 HomeAnchor;
    public double LastFrameNow;
    public readonly GameStats Stats = new();

    public Game(IPlatform platform, string id, string name, int color, bool friendOnMyRight, WeaponKind? weapon = null)
    {
        Platform = platform; Id = id; Name = name; Color = color; FriendOnMyRight = friendOnMyRight;
        var p = platform.MouseLocation();
        Me = new Fighter(p, weapon ?? M.Pick(WeaponSpec.AllKinds)) { Facing = friendOnMyRight ? 1 : -1 };
        VirtualHand = p; HomeAnchor = p;
        Me.FloorAt = q => Floor(q);
        LastFrameNow = platform.Now;
    }

    // MARK: geometry

    public Rect[] MyScreens => Platform.Screens;
    public static Rect Union(IEnumerable<Rect> rs) { Rect? u = null; foreach (var r in rs) u = u is Rect a ? a.Union(r) : r; return u ?? Rect.Zero; }
    public Rect MyUnion => Union(MyScreens);
    public Rect PeerUnion => Union(Peer?.Screens ?? Array.Empty<Rect>());
    public string MyOwner => Mode == Mode.away ? (Peer?.Id ?? "?") : Id;
    public bool CanCross => Peer != null && !Peer.IsBot && Peer.Screens.Length > 0 && (Net?.Connected ?? false) && Bot == null;

    public Rect[] ScreensFor(string owner) => owner == Id ? MyScreens : (owner == Peer?.Id ? Peer?.Screens ?? Array.Empty<Rect>() : Array.Empty<Rect>());

    public double Floor(V2 p)
    {
        var scr = ScreensFor(MyOwner);
        foreach (var s in scr) if (p.X >= s.MinX && p.X <= s.MaxX) return s.MinY;
        return Union(scr).MinY;
    }

    public static V2 ClampToScreens(V2 p, Rect[] screens)
    {
        if (screens == null || screens.Length == 0) return p;
        V2 best = p; double bestD = double.MaxValue;
        foreach (var s in screens)
        {
            var q = new V2(M.Clamp(p.X, s.MinX, s.MaxX - 1), M.Clamp(p.Y, s.MinY + 1, s.MaxY));
            var d = q.Dist(p);
            if (d < bestD) { bestD = d; best = q; }
        }
        return best;
    }

    public static (double lo, double hi) EdgeSpan(Rect[] screens, bool right)
    {
        var u = Union(screens);
        var edge = screens.Where(s => right ? Math.Abs(s.MaxX - u.MaxX) < 1 : Math.Abs(s.MinX - u.MinX) < 1).ToArray();
        var e = Union(edge.Length == 0 ? screens : edge);
        return (e.MinY, Math.Max(e.MaxY, e.MinY + 1));
    }

    public V2 ToPeer(V2 p)
    {
        var m = MyUnion; var o = PeerUnion;
        var ms = EdgeSpan(MyScreens, FriendOnMyRight); var ps = EdgeSpan(Peer?.Screens ?? Array.Empty<Rect>(), !FriendOnMyRight);
        var fy = M.Clamp((p.Y - ms.lo) / (ms.hi - ms.lo), 0, 1);
        var y = ps.lo + fy * (ps.hi - ps.lo);
        return FriendOnMyRight ? new V2(o.MinX + (p.X - m.MaxX), y) : new V2(o.MaxX - (m.MinX - p.X), y);
    }

    public V2 FromPeer(V2 p)
    {
        var m = MyUnion; var o = PeerUnion;
        var ms = EdgeSpan(MyScreens, FriendOnMyRight); var ps = EdgeSpan(Peer?.Screens ?? Array.Empty<Rect>(), !FriendOnMyRight);
        var fy = M.Clamp((p.Y - ps.lo) / (ps.hi - ps.lo), 0, 1);
        var y = ms.lo + fy * (ms.hi - ms.lo);
        return FriendOnMyRight ? new V2(m.MaxX - (o.MinX - p.X), y) : new V2(m.MinX + (p.X - o.MaxX), y);
    }

    public V2 ScreenCenter(V2 p, string owner)
    {
        var scr = ScreensFor(owner);
        Rect s = scr.Length > 0 ? scr[0] : new Rect(0, 0, 1440, 900);
        foreach (var r in scr) if (r.Inset(-2, -2).Contains(p)) { s = r; break; }
        return s.Center;
    }

    public bool EnemyOnMyScreen => Remote.State != null && Remote.Fresh(Platform.Now) && Remote.State.owner == Id;
    public bool EnemySameSpace => Remote.State != null && Remote.Fresh(Platform.Now) && Remote.State.owner == MyOwner;
    public string PeerName => Peer?.Name ?? "Your friend";
    public int EnemyColor { get { var c = Remote.State?.color ?? Peer?.Color ?? 1; return c == Color ? (c + 1) % Palette.Colors.Length : c; } }

    // MARK: input (only used while captured)

    /// dx/dy in screen points with y pointing DOWN (like mouse deltas everywhere).
    public void MouseDelta(double dx, double dy)
    {
        if (Mode == Mode.free) return;
        PendingDelta.X += dx; PendingDelta.Y -= dy;
    }

    public void LeftDown()
    {
        if (Mode == Mode.free) return;
        V2? target = EnemySameSpace ? Remote.Hand : null;
        if (Me.StartLunge(Platform.Now, target)) SfxAt(Sfx.lunge, MyOwner, Me.Hand, 0.7f);
    }

    public void RightDown()
    {
        if (Mode == Mode.free || Me.Dead) return;
        Me.Blocking = true; Me.BlockStart = Platform.Now;
        SfxAt(Sfx.block, MyOwner, Me.Hand, 0.35f);
    }

    public void RightUp() => Me.Blocking = false;

    public void Taunt()
    {
        if (Me.Dead) return;
        var t = M.Pick(Jokes.Taunts);
        TauntText = t; TauntUntil = Platform.Now + 3.2;
        HandleFx(new FxEvent { kind = FxKind.taunt, x = Me.Hand.X, y = Me.Hand.Y, owner = MyOwner, text = t }, true);
        Link?.Send(new Msg { fx = new FxEvent { kind = FxKind.taunt, x = Me.Hand.X, y = Me.Hand.Y, owner = MyOwner, text = t } });
    }

    public void Flee()
    {
        var now = Platform.Now;
        switch (Mode)
        {
            case Mode.free: return;
            case Mode.away:
                Link?.Send(new Msg { fx = new FxEvent { kind = FxKind.fled, owner = Peer?.Id ?? "", text = Name } });
                ComeHome("fled");
                break;
            case Mode.duelHome:
                Link?.Send(new Msg { fx = new FxEvent { kind = FxKind.fled, owner = Id, text = Name } });
                GraceUntil = now + 5;
                ReleaseToFree();
                Fx.Text("COWARD MODE: 5s", Me.Hand + new V2(0, 40), 26, RGB.Orange, 1.6);
                break;
        }
    }

    // MARK: transitions

    public void EnterDuelHome()
    {
        Mode = Mode.duelHome;
        Platform.Capture();
        VirtualHand = Platform.MouseLocation();
        HomeAnchor = VirtualHand;
        var c = ScreenCenter(Remote.Hand, Id);
        Fx.AddBanner(M.Pick(Jokes.Invasion), M.Pick(Jokes.InvasionSub), RGB.Red, c, 2.8);
        SfxAt(Sfx.alarm, Id, Remote.Hand, 0.8f);
        Speak("En garde!", "Ralph", Id);
        LogEvent($"duel started (invaded by {PeerName})");
    }

    public void StopPractice()
    {
        if (Bot == null) return;
        var at = ScreenCenter(Me.Hand, Id);
        Bot = null; Remote.State = null; Peer = null;
        MyKills = 0; EnemyKills = 0; GraceUntil = 0;
        if (Mode != Mode.free) ReleaseToFree();
        Fx.AddBanner("PRACTICE OVER", M.Pick(new[] { "Sir Pointsalot will remember this.", "The dummy lives to poke another day.", "Training complete. Probably." }), RGB.Cyan, at, 1.6);
        LogEvent("practice ended");
    }

    public void ReleaseToFree()
    {
        Mode = Mode.free;
        Me.Blocking = false;
        var p = ClampToScreens(Me.Hand, MyScreens);
        Platform.Release(p);
        KnockVel = V2.Zero;
        LogEvent($"released mouse at {(int)p.X},{(int)p.Y}");
    }

    public void CrossToPeer(V2 p)
    {
        var wasFree = Mode == Mode.free;
        var q = ToPeer(p);
        if (wasFree) { Platform.Capture(); HomeAnchor = p; }
        var delta = q - Me.Hand;
        Me.Hand = Me.Hand + delta; Me.Hilt = Me.Hilt + delta; Me.Tip = Me.Tip + delta;
        MyCos.Trail.Clear(); MyCos.LastHand = null; MyCos.LastTip = null;
        VirtualHand = q;
        Mode = Mode.away;
        Stats.Crossings++;
        SfxAt(Sfx.portal, Id, p, 0.6f);
        var kind = Platform.Now - LastKnockAt < 0.6 ? FxKind.kicked : FxKind.crossed;
        Link?.Send(new Msg { fx = new FxEvent { kind = kind, x = q.X, y = q.Y, owner = Peer?.Id ?? "", text = Name } });
        LogEvent($"crossed to {PeerName}'s computer at {(int)q.X},{(int)q.Y}");
    }

    public void ComeHome(string reason)
    {
        var q = ClampToScreens(FromPeer(Me.Hand), MyScreens);
        var delta = q - Me.Hand;
        Me.Hand = Me.Hand + delta; Me.Hilt = Me.Hilt + delta; Me.Tip = Me.Tip + delta;
        MyCos.Trail.Clear(); MyCos.LastHand = null; MyCos.LastTip = null;
        VirtualHand = q;
        KnockVel = KnockVel * 0.5;
        SfxAt(Sfx.portal, Id, q, 0.6f);
        if (reason == "knocked") Fx.Text("YEETED HOME", q + new V2(FriendOnMyRight ? -120 : 120, 0), 34, RGB.Orange, 1.6);
        if (EnemyOnMyScreen) Mode = Mode.duelHome; else ReleaseToFree();
        LogEvent($"came home ({reason})");
    }

    // MARK: networking

    public void SendHello()
    {
        var h = new Hello { id = Id, name = Name, screens = MyScreens.Select(r => r.AsArray).ToArray(), friendOnMyRight = FriendOnMyRight, color = Color, version = 1, app = AppVersion };
        Net?.Send(new Msg { hello = h });
        Net?.Send(new Msg { fx = new FxEvent { kind = FxKind.hello, dmg = SideStamp, owner = Id, text = FriendOnMyRight ? "R" : "L" } });
    }

    public void SetFriendSide(bool right, double? stamp = null)
    {
        if (FriendOnMyRight != right) LogEvent($"friend side -> {(right ? "RIGHT" : "LEFT")}");
        FriendOnMyRight = right;
        SideStamp = stamp ?? DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;
        Me.Facing = right ? 1 : -1;
        if (Mode == Mode.away && !(Peer?.IsBot ?? true)) ComeHome("side change");
        SendHello();
    }

    public void Receive(Msg m, bool fromBot = false)
    {
        if (!fromBot && Bot != null) return;
        var now = Platform.Now;
        if (m.hello is Hello h)
        {
            var isNew = Peer?.Id != h.id;
            Peer = new PeerInfo { Id = h.id, Name = h.name, Screens = (h.screens ?? Array.Empty<double[]>()).Select(Rect.FromArray).ToArray(), Color = h.color, IsBot = fromBot };
            HelloReceivedAt = now;
            if (isNew)
            {
                LogEvent($"peer hello: {h.name} [{h.id}] screens={h.screens?.Length ?? 0}");
                if (!fromBot)
                {
                    OnPeerApp?.Invoke(h.app ?? "1.0", h.name);
                    var c = ScreenCenter(Platform.MouseLocation(), Id);
                    Fx.AddBanner($"{h.name.ToUpperInvariant()} HAS JOINED", $"Push your cursor off the {(FriendOnMyRight ? "right" : "left")} edge to invade", RGB.Cyan, c, 3.2);
                    SfxAt(Sfx.fanfare, Id, c, 0.4f);
                    SendHello();
                }
            }
        }
        if (m.s != null) Remote.Receive(m.s, now);
        if (m.hit != null) TakeHit(m.hit);
        if (m.fx is FxEvent e)
        {
            if (e.kind == FxKind.hello)
            {
                var theirRight = e.text == "R";
                if (theirRight == FriendOnMyRight)
                {
                    var theirStamp = e.dmg;
                    if (theirStamp > SideStamp || (theirStamp == SideStamp && string.CompareOrdinal(e.owner, Id) < 0)) SetFriendSide(!theirRight, theirStamp);
                }
            }
            else HandleFx(e, false);
        }
        if (m.bye == true)
        {
            LogEvent("peer said bye");
            Remote.State = null; Peer = null;
            if (Mode == Mode.away) ComeHome("peer quit");
        }
    }

    // MARK: combat

    public void TakeHit(HitEvent h)
    {
        var now = Platform.Now;
        if (Me.Dead || now < Me.InvulnUntil) return;
        var blocked = Me.Blocking;
        var dmg = h.dmg * (blocked ? 0.3 : 1);
        Me.Hp = Math.Max(0, Me.Hp - dmg);
        KnockVel = KnockVel + new V2(h.kx, h.ky) * (blocked ? 0.45 : 1);
        LastKnockAt = now;
        MyCos.HurtFlash = 1;
        Stats.HitsTaken++;
        var e = new FxEvent { kind = FxKind.hit, x = h.x, y = h.y, dmg = dmg, crit = h.crit, stab = h.stab, blocked = blocked, weapon = h.weapon, owner = h.owner, text = Name };
        Link?.Send(new Msg { fx = e });
        HandleFx(e, true);
        if (Me.Hp <= 0) Die(h.weapon, new V2(h.x, h.y));
    }

    public void Die(int killerWeapon, V2 p)
    {
        var now = Platform.Now;
        Me.Die(now); Me.Blocking = false;
        EnemyKills++; Stats.Deaths++; Streak = 0;
        var e = new FxEvent { kind = FxKind.died, x = Me.Hand.X, y = Me.Hand.Y, weapon = killerWeapon, owner = MyOwner, text = Name };
        Link?.Send(new Msg { fx = e });
        HandleFx(e, true);
    }

    public void Respawn()
    {
        var now = Platform.Now;
        var choices = WeaponSpec.AllKinds.Where(k => k != Me.Weapon).ToList();
        M.Shuffle(choices);
        Me.Weapon = choices[0];
        if (Mode == Mode.away)
        {
            var spawn = ClampToScreens(HomeAnchor, MyScreens);
            Me.Respawn(spawn, now); VirtualHand = spawn;
            if (EnemyOnMyScreen) Mode = Mode.duelHome; else ReleaseToFree();
        }
        else
        {
            var scr = MyScreens.FirstOrDefault(s => s.Inset(-2, -2).Contains(Me.Hand));
            if (scr.W == 0 && MyScreens.Length > 0) scr = MyScreens[0];
            var spawn = new V2(M.Clamp(Me.Hand.X, scr.MinX + 80, scr.MaxX - 80), scr.MidY);
            Me.Respawn(spawn, now); VirtualHand = spawn;
            if (Mode == Mode.free) Platform.Release(spawn);
        }
        KnockVel = V2.Zero;
        SfxAt(Sfx.respawn, MyOwner, Me.Hand, 0.6f);
        Fx.Text($"NOW WIELDING {Me.Spec.Name.ToUpperInvariant()}", Me.Hand + new V2(0, 60), 22, RGB.Cyan, 1.8, 60);
        LogEvent($"respawned with {Me.Spec.Name}");
    }

    // MARK: fx dispatch (visuals only on the machine that owns that screen)

    public void HandleFx(FxEvent e, bool fromMe)
    {
        var now = Platform.Now;
        var local = e.owner == Id;
        var p = new V2(e.x, e.y);
        float vol = local ? 1 : 0.3f;
        switch (e.kind)
        {
            case FxKind.hit:
            {
                if (!fromMe) Stats.HitsDealt++;
                var wk = WeaponSpec.KindOf(e.weapon);
                SfxAt(e.blocked ? ClashSound(wk, fromMe ? Me.Weapon : RemoteWeapon) : HitSound(wk), e.owner, p, vol);
                if (fromMe && !e.blocked && e.dmg >= 12) SpeakOuch();
                CountCombo(e, fromMe, p, now);
                if (!local) break;
                var dir = new V2(M.Rnd(-1, 1), 1).Norm;
                if (e.blocked)
                {
                    Fx.Sparks(p, 22, 700, RGB.White);
                    Fx.Text("BLOCKED", p + new V2(0, 30), 26, RGB.Cyan, 0.9);
                    Fx.AddRing(p, 10, 60, RGB.Cyan, 0.3);
                    break;
                }
                var big = e.crit || e.dmg >= 18;
                Fx.Pixels(p, dir, big ? 46 : 22, RGB.PaletteColor(fromMe ? Color : EnemyColor));
                Fx.Sparks(p, big ? 26 : 12, 800, RGB.Yellow);
                switch (wk)
                {
                    case WeaponKind.baguette: Fx.Crumbs(p, 26); break;
                    case WeaponKind.trout: Fx.Bubbles(p, 18); break;
                    case WeaponKind.plasma: Fx.Sparks(p, 30, 1200, RGB.Cyan); break;
                    case WeaponKind.noodle: Fx.AddRing(p, 20, 110, RGB.Yellow, 0.45, 7); break;
                    case WeaponKind.spatula: Fx.Stars(p, 8); break;
                }
                Fx.AddRing(p, 8, big ? 90 : 55, RGB.White, 0.28);
                Fx.Text($"-{(int)Math.Round(e.dmg)}", p + new V2(M.Rnd(-20, 20), 22), big ? 46 : 32, big ? RGB.Red : RGB.White, 1.0);
                var spec = WeaponSpec.Of(wk);
                string word = e.crit ? M.Pick(Jokes.CritWords) : e.stab ? M.Pick(Jokes.StabWords) : M.Coin() ? M.Pick(spec.Verbs) : M.Pick(Jokes.HitWords);
                var crowd = Fx.Texts.Count(t => t.P.Dist(p) < 160);
                if (crowd < 2 || e.crit) Fx.Text(word, p + new V2(M.Rnd(-40, 40), 70), e.crit ? 40 : 28, e.crit ? RGB.Orange : RGB.Yellow, 1.3, 160);
                Fx.Shake = Math.Max(Fx.Shake, big ? 16 : 7);
                Fx.Flash = big ? 0.5 : 0.25; Fx.FlashAt = p;
                break;
            }
            case FxKind.parried:
                Stats.Parries++;
                SfxAt(Sfx.parry, e.owner, p, vol);
                if (!local) break;
                Fx.Sparks(p, 40, 1000, RGB.White);
                Fx.AddRing(p, 10, 130, RGB.Cyan, 0.4, 6);
                Fx.Text(M.Pick(Jokes.ParryWords), p + new V2(0, 50), 40, RGB.Cyan, 1.3);
                Fx.Shake = Math.Max(Fx.Shake, 10);
                Speak("Denied!", "Ralph", e.owner);
                break;
            case FxKind.died:
            {
                var wk = WeaponSpec.KindOf(e.weapon);
                var spec = WeaponSpec.Of(wk);
                var victim = fromMe ? Name : (string.IsNullOrEmpty(e.text) ? PeerName : e.text);
                var killer = fromMe ? PeerName : Name;
                var l = $"{victim} {M.Pick(spec.KillLines)}";
                var deathLine = ".!?".Contains(l[^1]) ? l : l + ".";
                Fx.AddFeed(new KillFeedEntry { Killer = killer, KillerColor = fromMe ? EnemyColor : Color, Weapon = spec.Name.ToLowerInvariant(), Line = deathLine, IDied = fromMe, Time = now });
                if (!fromMe)
                {
                    MyKills++; Stats.Kills++;
                    Streak = (now - LastKillAt < 12) ? Streak + 1 : 1;
                    LastKillAt = now;
                }
                SfxAt(Sfx.death, e.owner, p, local ? 0.9f : 0.5f);
                if (local)
                {
                    Fx.Confetti(p, 70);
                    Fx.Pixels(p, new V2(0, 1), 60, RGB.White);
                    Fx.Shake = 24; Fx.Flash = 0.7; Fx.FlashAt = p;
                }
                if (!FirstBloodDone) { FirstBloodDone = true; Announce("First blood!", e.owner, p); }
                else if (!fromMe && Streak >= 3) Announce(M.Pick(new[] { "Cursor-cide!", "Unstoppable!", "Somebody stop them!" }), e.owner, p);
                else if (!fromMe && Streak == 2) Announce("Double click!", e.owner, p);
                else Speak(fromMe ? "Your cursor has died." : $"{victim} has been uninstalled.", "Bad News", e.owner);
                CheckChampion(p, e.owner);
                break;
            }
            case FxKind.taunt:
                Speak(e.text, TauntVoice(fromMe ? Color : EnemyColor), e.owner, 0.52f);
                SfxAt(Sfx.honk, e.owner, p, vol * 0.5f);
                break;
            case FxKind.fled:
            {
                if (fromMe) break;
                var c = ScreenCenter(Platform.MouseLocation(), Id);
                Fx.AddBanner($"{e.text.ToUpperInvariant()} {M.Pick(Jokes.FleeLines).ToUpperInvariant()}", "+0 points for bravery", RGB.Orange, c, 2.6);
                Speak("Coward!", "Ralph", Id);
                break;
            }
            case FxKind.crossed:
                SfxAt(Sfx.portal, Id, p, 0.6f);
                break;
            case FxKind.kicked:
            {
                if (fromMe) break;
                var c = ScreenCenter(p, Id);
                Fx.AddBanner($"{e.text.ToUpperInvariant()} GOT KNOCKED ONTO YOUR SCREEN", "they did not consent to this", RGB.Orange, c, 2.2);
                break;
            }
            case FxKind.hello: break;
        }
    }

    void CheckChampion(V2 p, string owner)
    {
        const int winTo = 5;
        if (MyKills < winTo && EnemyKills < winTo) return;
        var iWon = MyKills >= winTo;
        var winner = iWon ? Name : PeerName;
        var c = ScreenCenter(owner == Id ? p : Platform.MouseLocation(), Id);
        Fx.AddBanner($"{winner.ToUpperInvariant()} IS CHAMPION OF THE DESKTOP", $"{MyKills} – {EnemyKills} • scores reset", RGB.Yellow, c, 4.5);
        Fx.Confetti(new V2(c.X, c.Y - 300), 220, 2.5);
        SfxAt(Sfx.fanfare, Id, c, 1);
        Speak(iWon ? "Flawless click-tory" : "You have been defeated. Please restart your computer.", iWon ? "Good News" : "Bad News", Id);
        ChampionUntil = Platform.Now + 4.5;
        MyKills = 0; EnemyKills = 0; FirstBloodDone = false;
    }

    public static Sfx HitSound(WeaponKind w) => w switch
    {
        WeaponKind.longsword => Sfx.swordHit, WeaponKind.baguette => Sfx.bread, WeaponKind.trout => Sfx.meatSlap,
        WeaponKind.noodle => Sfx.squeak, WeaponKind.plasma => Sfx.saberHit, _ => Sfx.spatula,
    };

    // MARK: combos

    public const double ComboWindow = 2.5;
    public const int ComboLength = 7;
    public int MyCombo, TheirCombo, FullCombos;
    public double MyComboAt, TheirComboAt;
    public bool FullComboReady => MyCombo == ComboLength - 1 && Platform.Now - MyComboAt < ComboWindow;

    public void CountCombo(FxEvent e, bool fromMe, V2 p, double now)
    {
        if (fromMe)
        {
            if (e.blocked) { TheirCombo = 0; return; }
            MyCombo = 0;
            TheirCombo = now - TheirComboAt > ComboWindow ? 1 : TheirCombo + 1;
            TheirComboAt = now;
            ComboStep(TheirCombo, false, e, p);
            if (TheirCombo >= ComboLength) TheirCombo = 0;
        }
        else
        {
            if (e.blocked) { MyCombo = 0; return; }
            TheirCombo = 0;
            MyCombo = now - MyComboAt > ComboWindow ? 1 : MyCombo + 1;
            MyComboAt = now;
            ComboStep(MyCombo, true, e, p);
            if (MyCombo >= ComboLength) { MyCombo = 0; FullCombos++; }
        }
    }

    void ComboStep(int n, bool mine, FxEvent e, V2 p)
    {
        var full = n >= ComboLength;
        var steps = new[] { Sfx.combo1, Sfx.combo2, Sfx.combo3, Sfx.combo4, Sfx.combo5, Sfx.combo6 };
        var s = full ? Sfx.comboFull : steps[Math.Min(n, 6) - 1];
        SfxAt(s, e.owner, p, full ? 1 : (mine ? 0.85f : 0.6f));
        if (full) LogEvent(mine ? "FULL COMBO!" : "got full-comboed");
        if (e.owner != Id) return;
        var who = mine ? RGB.PaletteColor(Color) : RGB.PaletteColor(EnemyColor);
        Fx.Texts.RemoveAll(t => t.Text.EndsWith("HIT COMBO"));
        if (full)
        {
            var c = ScreenCenter(p, Id);
            Fx.AddBanner("FULL COMBO!", mine ? $"{ComboLength} hits. Double damage." : $"{Remote.State?.name ?? PeerName} is cooking you", RGB.Orange, c, 2.2);
            Fx.Confetti(p, 90);
            Fx.AddRing(p, 20, 260, RGB.Orange, 0.6, 10);
            Fx.Shake = Math.Max(Fx.Shake, 22);
        }
        else if (n >= 2)
            Fx.Text($"{n} HIT COMBO", p + new V2(0, 150), 20 + n * 4, n >= 5 ? RGB.Orange : who, 1.2, 60);
    }

    public static Sfx SwingSound(WeaponKind w) => w switch
    {
        WeaponKind.longsword => Sfx.swordSwing, WeaponKind.plasma => Sfx.saberSwing, WeaponKind.noodle => Sfx.squeakSmall,
        WeaponKind.trout => Sfx.fishFlap, _ => Sfx.whoosh,
    };

    public static Sfx ClashSound(WeaponKind a, WeaponKind b)
    {
        bool has(WeaponKind k) => a == k || b == k;
        if (has(WeaponKind.noodle)) return Sfx.squeak;
        if (has(WeaponKind.trout)) return Sfx.meatSlap;
        if (has(WeaponKind.plasma)) return Sfx.saberClash;
        if (has(WeaponKind.baguette)) return Sfx.bread;
        if ((a == WeaponKind.longsword || a == WeaponKind.spatula) && (b == WeaponKind.longsword || b == WeaponKind.spatula)) return Sfx.swordClash;
        return Sfx.clang;
    }

    public WeaponKind RemoteWeapon => WeaponSpec.KindOf(Remote.State?.weapon ?? 0);

    // Mac voice names, mapped to Windows voices by the sound sink.
    public static string TauntVoice(int c) => new[] { "Fred", "Junior", "Zarvox", "Albert", "Trinoids", "Whisper" }[((c % 6) + 6) % 6];

    void Announce(string s, string owner, V2 p)
    {
        if (owner == Id) Fx.AddBanner(s.ToUpperInvariant(), "", RGB.Red, ScreenCenter(p, Id), 1.8);
        Speak(s, "Ralph", owner);
    }

    double lastOuch;
    void SpeakOuch()
    {
        var now = Platform.Now;
        if (now - lastOuch <= 2.5) return;
        lastOuch = now;
        Speak(M.Pick(new[] { "Ow!", "Ouch!", "Hey!", "Rude!", "My pixels!", "Not the face!" }), TauntVoice(Color), MyOwner, 0.6f);
    }

    void Speak(string s, string voice, string owner, float rate = 0.5f)
    {
        if (!Announcer || owner != Id) return;
        Sound?.Say(s, voice, rate);
    }

    public void SfxAt(Sfx s, string owner, V2 p, float vol)
    {
        if (Sound == null) return;
        var u = owner == Id ? MyUnion : PeerUnion;
        var pan = (float)((p.X - u.MidX) / Math.Max(u.Width / 2, 1));
        if (owner != Id) pan = FriendOnMyRight ? 0.9f : -0.9f;
        Sound.Play(s, vol, M.Clamp(pan, -1f, 1f));
    }

    void LogEvent(string s) => Log?.Invoke(s);

    // MARK: - frame

    public void Tick()
    {
        var now = Platform.Now;
        var dt = M.Clamp(now - LastFrameNow, 1.0 / 400, 1.0 / 20);
        LastFrameNow = now;

        Bot?.Tick(dt, now);
        if (Net != null && now - LastHello > 1.0) { LastHello = now; SendHello(); }
        if (Peer != null && !Peer.IsBot && now - HelloReceivedAt > 6 && !(Net?.Connected ?? false)) { LogEvent("peer timed out"); Peer = null; }

        V2 target; var startHand = Me.Hand;
        if (Me.Dead) { target = Me.Hand; PendingDelta = V2.Zero; }
        else if (Mode == Mode.free)
        {
            target = Platform.MouseLocation();
            var push = Platform.TakeEdgePush(FriendOnMyRight);
            var u = MyUnion;
            var atEdge = FriendOnMyRight ? target.X >= u.MaxX - 3 : target.X <= u.MinX + 3;
            if (CanCross && push > 28 && atEdge && !EnemyOnMyScreen)
            {
                CrossToPeer(target);
                target = VirtualHand; startHand = Me.Hand;
            }
        }
        else
        {
            target = VirtualHand + PendingDelta;
            PendingDelta = V2.Zero;
            target = target + KnockVel * dt;
            KnockVel = KnockVel * Math.Exp(-7.5 * dt);
            if (KnockVel.Len < 5) KnockVel = V2.Zero;

            if (Mode == Mode.duelHome)
            {
                var u = MyUnion;
                var pastEdge = FriendOnMyRight ? target.X > u.MaxX + 2 : target.X < u.MinX - 2;
                if (pastEdge && CanCross)
                {
                    var edgeX = FriendOnMyRight ? u.MaxX : u.MinX;
                    var t = target;
                    if (MyScreens.Any(s => (FriendOnMyRight ? s.MaxX : s.MinX) == edgeX && t.Y >= s.MinY && t.Y <= s.MaxY))
                    {
                        CrossToPeer(target);
                        target = VirtualHand; startHand = Me.Hand;
                    }
                }
                if (Mode == Mode.duelHome) target = ClampToScreens(target, MyScreens);
            }
            else if (Mode == Mode.away)
            {
                var o = PeerUnion;
                var back = FriendOnMyRight ? target.X < o.MinX - 2 : target.X > o.MaxX + 2;
                if (back)
                {
                    Me.Hand = target;
                    ComeHome(now - LastKnockAt < 0.6 ? "knocked" : "walked");
                    target = VirtualHand; startHand = Me.Hand;
                }
                else target = ClampToScreens(target, Peer?.Screens ?? Array.Empty<Rect>());
            }
            VirtualHand = target;
        }

        Remote.Smooth(dt);
        V2? enemyHand = EnemySameSpace && !(Remote.State?.dead ?? true) ? Remote.Hand : null;
        var n = Math.Max(1, (int)Math.Ceiling(dt / (1.0 / 240)));
        var sdt = dt / n;
        for (int i = 1; i <= n; i++)
        {
            var hnd = Me.Dead ? Me.Hand : startHand.Lerp(target, (double)i / n);
            Me.Step(sdt, hnd, enemyHand, now);
            if (EnemySameSpace) CombatStep(now);
        }

        switch (Mode)
        {
            case Mode.free:
                if (EnemyOnMyScreen && now > GraceUntil && !Me.Dead) EnterDuelHome();
                break;
            case Mode.duelHome:
                if (EnemyOnMyScreen) EnemyGoneSince = null;
                else
                {
                    EnemyGoneSince ??= now;
                    if (now - EnemyGoneSince.Value > 0.35 && !Me.Dead) { EnemyGoneSince = null; ReleaseToFree(); }
                }
                break;
            case Mode.away:
                if (!(Net?.Connected ?? false) || Peer == null) ComeHome("connection lost");
                break;
        }

        if (Me.Dead && now - Me.DeathTime > 3.3) Respawn();
        if (TauntUntil < now) TauntText = null;

        if (now - LastSend > 1.0 / 90) { LastSend = now; Link?.Send(new Msg { s = MakeState(now) }); }

        MyCos.Update(Me.Hand, Me.Hilt, Me.Tip, dt, now, Me.Dead);
        if (Remote.Fresh(now)) Remote.Cosmetics.Update(Remote.Hand, Remote.Hilt, Remote.Tip, dt, now, Remote.State?.dead ?? false);
        if (MyCos.TipSpeed > 1900 && now - MyCos.SwingWhooshAt > 0.28 && Mode != Mode.free && !Me.Dead)
        {
            MyCos.SwingWhooshAt = now;
            var sw = SwingSound(Me.Weapon);
            float b = sw == Sfx.squeakSmall ? 0.35f : (sw == Sfx.saberSwing ? 0.8f : 0.7f);
            SfxAt(sw, MyOwner, Me.Tip, Math.Min(1f, (float)(MyCos.TipSpeed / 4000)) * (MyOwner == Id ? b : b * 0.35f));
        }
        WeaponAudio(now);
        Fx.Update(dt, now);
    }

    void WeaponAudio(double now)
    {
        var fighting = Mode != Mode.free && !Me.Dead;
        WeaponKind? ready = fighting ? Me.Weapon : null;
        if (ready != ReadyWeapon)
        {
            if (ready is WeaponKind w)
            {
                if (w == WeaponKind.longsword) SfxAt(Sfx.swordDraw, MyOwner, Me.Hand, 0.55f);
                if (w == WeaponKind.plasma) SfxAt(Sfx.saberIgnite, MyOwner, Me.Hand, 0.75f);
            }
            else if (ReadyWeapon == WeaponKind.plasma) SfxAt(Sfx.saberOff, MyOwner, Me.Hand, 0.5f);
            ReadyWeapon = ready;
        }
        if (Sound == null) return;
        var mineOn = ready == WeaponKind.plasma;
        var sp = (float)MyCos.TipSpeed;
        Sound.Hum(0, mineOn ? 0.16f + Math.Min(0.5f, sp / 6000) : 0, 1 + Math.Min(0.22f, sp / 14000));
        var theirsOn = Remote.Fresh(now) && RemoteWeapon == WeaponKind.plasma && !(Remote.State?.dead ?? true) && EnemyOnMyScreen;
        var tsp = (float)Remote.Cosmetics.TipSpeed;
        Sound.Hum(1, theirsOn ? 0.08f + Math.Min(0.3f, tsp / 8000) : 0, 0.96f + Math.Min(0.2f, tsp / 14000));
    }

    void CombatStep(double now)
    {
        var rs = Remote.State;
        if (rs == null || rs.dead) return;
        if (now > HitCooldownUntil && !rs.invuln && Combat.TestHit(Me, Remote.Hand, Remote.Vel, now) is HitResult h)
        {
            HitCooldownUntil = now + 0.32;
            var finisher = FullComboReady;
            Link?.Send(new Msg { hit = new HitEvent { dmg = h.Dmg * (finisher ? 2 : 1), crit = h.Crit || finisher, stab = h.Stab, x = h.Point.X, y = h.Point.Y,
                kx = h.Knock.X, ky = h.Knock.Y, weapon = (int)Me.Weapon, owner = MyOwner } });
            LogEvent($"HIT {rs.name} for {h.Dmg}{(h.Crit ? " CRIT" : "")}{(h.Stab ? " STAB" : "")} rel={(int)h.Rel}");
        }
        if (now > ClashCooldownUntil && Combat.TestClash(Me, Remote.Hilt, Remote.Tip, Remote.TipVel, now) is ClashResult c)
        {
            ClashCooldownUntil = now + 0.13;
            Me.Bounce(c.Normal, Math.Min(900, c.Rel * 0.5));
            Stats.Clashes++;
            var mine = MyOwner == Id;
            var w = Me.Weapon;
            SfxAt(ClashSound(w, WeaponSpec.KindOf(rs.weapon)), MyOwner, c.Point, mine ? Math.Min(1f, (float)(c.Rel / 2500) + 0.3f) : 0.25f);
            if (mine)
            {
                Fx.Sparks(c.Point, 18 + (int)Math.Min(30, c.Rel / 100), 600 + Math.Min(900, c.Rel * 0.3), w == WeaponKind.plasma ? RGB.Cyan : RGB.Yellow);
                Fx.AddRing(c.Point, 4, 34, RGB.White, 0.18, 3);
                if (c.Rel > 2200 && !Fx.Texts.Any(t => t.P.Dist(c.Point) < 200)) Fx.Text(M.Pick(Jokes.ClashWords), c.Point + new V2(0, 30), 22, RGB.White, 0.6, 120);
                Fx.Shake = Math.Max(Fx.Shake, 3);
            }
            if (rs.blocking && rs.blockAge < 0.28 && Me.TipVel.Len > 300)
            {
                Me.StunUntil = now + 0.95;
                var e = new FxEvent { kind = FxKind.parried, x = c.Point.X, y = c.Point.Y, owner = MyOwner, text = rs.name };
                Link?.Send(new Msg { fx = e });
                HandleFx(e, true);
                LogEvent($"got PARRIED by {rs.name}");
            }
        }
    }

    public FighterState MakeState(double now) => new()
    {
        owner = MyOwner, hx = Wire.Safe(Me.Hand.X), hy = Wire.Safe(Me.Hand.Y), ix = Wire.Safe(Me.Hilt.X), iy = Wire.Safe(Me.Hilt.Y),
        tx = Wire.Safe(Me.Tip.X), ty = Wire.Safe(Me.Tip.Y), vx = Wire.Safe(Me.HandVel.X), vy = Wire.Safe(Me.HandVel.Y),
        tvx = Wire.Safe(Me.TipVel.X), tvy = Wire.Safe(Me.TipVel.Y), hp = Me.Hp, weapon = (int)Me.Weapon, dead = Me.Dead, blocking = Me.Blocking,
        blockAge = Me.Blocking ? now - Me.BlockStart : 99, lunging = Me.Lunging(now), stunned = Me.Stunned(now),
        invuln = now < Me.InvulnUntil, taunt = TauntText, name = Name, color = Color,
    };

    /// Does this screen need a full repaint this frame (fight, effects, enemy nearby)?
    public bool NeedsFullRedraw(Rect screen)
    {
        if (Mode != Mode.free || EnemyOnMyScreen || Fx.IsBusy || Me.Dead) return true;
        var rs = Remote.State;
        if (rs != null && Remote.Fresh(Platform.Now) && rs.owner == Peer?.Id)
        {
            var o = PeerUnion;
            var dist = FriendOnMyRight ? rs.hx - o.MinX : o.MaxX - rs.hx;
            if (dist < 420) return true;
        }
        return TauntText != null;
    }

    /// Bounding box of my idle cursor-and-weapon (null if hidden/off-screen).
    public Rect? FighterBounds(Rect screen)
    {
        if (!ShowIdleSword || MyOwner != Id) return null;
        var r = Rect.Around(Me.Hand).UnionPoint(Me.Hilt).UnionPoint(Me.Tip);
        foreach (var t in MyCos.Trail) r = r.UnionPoint(t.tip).UnionPoint(t.hilt);
        r = r.Inset(-48, -48);
        r = new Rect(Math.Floor(r.MinX / 2) * 2, Math.Floor(r.MinY / 2) * 2, Math.Ceiling(r.Width / 2) * 2, Math.Ceiling(r.Height / 2) * 2);
        return r.Intersects(screen) ? r : null;
    }
}
