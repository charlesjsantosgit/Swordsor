// Port of Sources/Bot.swift — "Sir Pointsalot", an in-process opponent that speaks the wire protocol.
namespace Swordsor;

public sealed class BotLink : ILink
{
    public Action<Msg> OnMessage { get; set; }
    public bool Connected => true;

    readonly string ownerId;
    readonly Func<Rect[]> screens;
    readonly bool fromRight;
    public readonly Fighter F;
    public FighterState Player;
    public string Name = "Sir Pointsalot";
    const int color = 1;
    public double Difficulty = 1;

    enum Plan { enter, approach, windup, swing, retreat, block, idle }
    Plan plan = Plan.enter;
    double planUntil;
    V2 goal, swingFrom, swingTo, vel;
    double hitCooldown, clashCooldown, lastHello = -10, lastTaunt, pendingTauntAt = -1;
    bool started;
    double orbitSign = 1;
    public string TauntText; double tauntUntil; double now;

    public BotLink(string ownerId, bool fromRight, Func<Rect[]> screens)
    {
        this.ownerId = ownerId; this.fromRight = fromRight; this.screens = screens;
        var u = Game.Union(screens());
        var start = new V2(fromRight ? u.MaxX + 140 : u.MinX - 140, u.MidY);
        F = new Fighter(start, M.Pick(WeaponSpec.AllKinds)) { Facing = fromRight ? -1 : 1 };
        F.FloorAt = p =>
        {
            var scr = screens();
            foreach (var s in scr) if (p.X >= s.MinX && p.X <= s.MaxX) return s.MinY;
            return Game.Union(scr).MinY;
        };
    }

    public void Send(Msg m)
    {
        if (m.s != null) Player = m.s;
        if (m.hit != null) TakeHit(m.hit);
        if (m.fx is FxEvent e && e.kind == FxKind.taunt && M.Unit() < 0.6) pendingTauntAt = now + 1.2;
    }

    void Emit(Msg m) => OnMessage?.Invoke(m);

    void Taunt()
    {
        var lines = new[] { "Thou art but a touchpad.", "I have slain a thousand screensavers.", "Have at thee, peasant pointer!",
            "My lord, your cursor is showing.", "Hah! A palpable click!", "I was trained by Clippy himself." };
        var t = M.Pick(lines);
        TauntText = t; tauntUntil = now + 3;
        Emit(new Msg { fx = new FxEvent { kind = FxKind.taunt, x = F.Hand.X, y = F.Hand.Y, owner = ownerId, text = t } });
    }

    void TakeHit(HitEvent h)
    {
        if (F.Dead || now < F.InvulnUntil) return;
        var blocked = F.Blocking;
        var dmg = h.dmg * (blocked ? 0.3 : 1);
        F.Hp = Math.Max(0, F.Hp - dmg);
        vel = vel + new V2(h.kx, h.ky) * (blocked ? 0.45 : 1);
        Emit(new Msg { fx = new FxEvent { kind = FxKind.hit, x = h.x, y = h.y, dmg = dmg, crit = h.crit, stab = h.stab, blocked = blocked, weapon = h.weapon, owner = ownerId, text = Name } });
        if (F.Hp <= 0)
        {
            F.Die(now);
            Emit(new Msg { fx = new FxEvent { kind = FxKind.died, x = F.Hand.X, y = F.Hand.Y, weapon = h.weapon, owner = ownerId, text = Name } });
        }
        else if (!blocked && M.Unit() < 0.35) { plan = Plan.retreat; planUntil = now + 0.35; }
    }

    public void Tick(double dt, double now)
    {
        this.now = now;
        if (pendingTauntAt > 0 && now >= pendingTauntAt) { pendingTauntAt = -1; Taunt(); }
        if (now - lastHello > 1)
        {
            lastHello = now;
            Emit(new Msg { hello = new Hello { id = "bot", name = Name, screens = Array.Empty<double[]>(), friendOnMyRight = !fromRight, color = color, version = 1 } });
        }
        var scr = screens();
        var u = Game.Union(scr);
        var P = Player != null ? new V2(Player.hx, Player.hy) : u.Center;
        var playerHere = Player != null && Player.owner == ownerId && !Player.dead;

        if (F.Dead)
        {
            if (now - F.DeathTime > 3.3)
            {
                var ws = WeaponSpec.AllKinds.Where(k => k != F.Weapon).ToList(); M.Shuffle(ws);
                F.Weapon = ws[0];
                F.Respawn(new V2(fromRight ? u.MaxX + 140 : u.MinX - 140, M.Rnd(u.MinY + 200, u.MaxY - 200)), now);
                F.InvulnUntil = 0;
                plan = Plan.enter;
            }
            else { F.Step(dt, F.Hand, null, now); SendState(); return; }
        }

        var L = F.Spec.Length;
        var toP = P - F.Hand;
        var d = toP.Len;
        var pTip = Player != null ? new V2(Player.tx, Player.ty) : P;
        var pTipVel = Player != null ? new V2(Player.tvx, Player.tvy) : V2.Zero;
        double maxSpeed = 900 * Difficulty;

        if (now > planUntil || plan == Plan.enter)
        {
            switch (plan)
            {
                case Plan.enter:
                    goal = new V2(fromRight ? u.MaxX - 260 : u.MinX + 260, M.Clamp(P.Y, u.MinY + 150, u.MaxY - 150));
                    if (F.Hand.Dist(goal) < 40 || (F.Hand.X < u.MaxX - 100 && F.Hand.X > u.MinX + 100))
                    {
                        plan = Plan.approach; planUntil = now + 0.6;
                        if (!started) { started = true; Taunt(); }
                    }
                    break;
                case Plan.approach: case Plan.retreat: case Plan.idle: case Plan.block:
                {
                    F.Blocking = false;
                    if (!playerHere) { plan = Plan.idle; planUntil = now + 0.5; break; }
                    var r = M.Unit();
                    if (d < L * 1.5 && r < 0.62)
                    {
                        plan = Plan.windup; planUntil = now + M.Rnd(0.10, 0.2);
                        orbitSign = M.Coin() ? 1 : -1;
                        var side = toP.Norm.Perp * orbitSign;
                        swingFrom = P - toP.Norm * (L * 0.75) + side * (L * 0.85);
                        swingTo = P + toP.Norm * (L * 0.25) - side * (L * 0.9);
                    }
                    else if (d < L * 1.35 && r < 0.75) { F.StartLunge(now, P); plan = Plan.retreat; planUntil = now + 0.35; }
                    else { plan = Plan.approach; planUntil = now + M.Rnd(0.25, 0.6); }
                    break;
                }
                case Plan.windup: plan = Plan.swing; planUntil = now + 0.16; break;
                case Plan.swing: plan = Plan.retreat; planUntil = now + M.Rnd(0.2, 0.45); break;
            }
            if (now - lastTaunt > 14 && M.Unit() < 0.02) { lastTaunt = now; Taunt(); }
        }

        if (plan != Plan.swing && plan != Plan.block && playerHere && pTipVel.Len > 1800 && pTip.Dist(F.Hand) < L * 1.1 && M.Unit() < 0.04 * Difficulty)
        {
            plan = Plan.block; planUntil = now + 0.45;
            F.Blocking = true; F.BlockStart = now;
        }

        switch (plan)
        {
            case Plan.enter: maxSpeed = 700; break;
            case Plan.approach:
            {
                var side = toP.Norm.Perp * orbitSign;
                double fromSide = P.X > u.MidX ? -1 : 1;
                var approachDir = (toP.Norm * -1).Lerp(new V2(fromSide, 0), 0.5).Norm;
                goal = P + approachDir * (L * 1.05) + side * 40 + new V2(0, 30);
                break;
            }
            case Plan.windup: goal = swingFrom; maxSpeed = 1400; break;
            case Plan.swing: goal = swingTo; maxSpeed = 3400 * Difficulty; break;
            case Plan.retreat:
            {
                var away = P - toP.Norm * (L * 1.7);
                goal = away.Lerp(u.Center, 0.35); maxSpeed = 1000; break;
            }
            case Plan.block: goal = P - toP.Norm * (L * 0.9); break;
            case Plan.idle: goal = new V2(fromRight ? u.MaxX - 300 : u.MinX + 300, u.MidY + Math.Sin(now) * 120); break;
        }

        var want = goal - F.Hand;
        var desired = want.Norm * Math.Min(maxSpeed, want.Len * 9);
        desired = desired + new V2(Math.Sin(now * 7) * 30, Math.Cos(now * 5) * 30);
        double k = plan == Plan.swing ? 30 : 12;
        vel = vel + (desired - vel) * Math.Min(1, k * dt);
        var next = F.Hand + vel * dt;
        if (plan != Plan.enter) next = Game.ClampToScreens(next, scr);

        var n = Math.Max(1, (int)Math.Ceiling(dt / (1.0 / 240)));
        var start = F.Hand;
        for (int i = 1; i <= n; i++)
        {
            F.Step(dt / n, start.Lerp(next, (double)i / n), P, now);
            if (playerHere && Player != null) DoCombat(Player, now);
        }
        if (tauntUntil < now) TauntText = null;
        SendState();
    }

    void DoCombat(FighterState ps, double now)
    {
        if (now > hitCooldown && !ps.invuln && Combat.TestHit(F, new V2(ps.hx, ps.hy), new V2(ps.vx, ps.vy), now) is HitResult h)
        {
            hitCooldown = now + 0.45;
            Emit(new Msg { hit = new HitEvent { dmg = h.Dmg * 0.8 * Difficulty, crit = h.Crit, stab = h.Stab, x = h.Point.X, y = h.Point.Y,
                kx = h.Knock.X, ky = h.Knock.Y, weapon = (int)F.Weapon, owner = ownerId } });
        }
        if (now > clashCooldown && Combat.TestClash(F, new V2(ps.ix, ps.iy), new V2(ps.tx, ps.ty), new V2(ps.tvx, ps.tvy), now) is ClashResult c)
        {
            clashCooldown = now + 0.13;
            F.Bounce(c.Normal, Math.Min(900, c.Rel * 0.5));
            if (ps.blocking && ps.blockAge < 0.28 && F.TipVel.Len > 300)
            {
                F.StunUntil = now + 0.95;
                plan = Plan.retreat; planUntil = now + 0.95;
                Emit(new Msg { fx = new FxEvent { kind = FxKind.parried, x = c.Point.X, y = c.Point.Y, owner = ownerId, text = "you" } });
            }
        }
    }

    void SendState() => Emit(new Msg { s = new FighterState {
        owner = ownerId, hx = F.Hand.X, hy = F.Hand.Y, ix = F.Hilt.X, iy = F.Hilt.Y, tx = F.Tip.X, ty = F.Tip.Y,
        vx = Wire.Safe(F.HandVel.X), vy = Wire.Safe(F.HandVel.Y), tvx = Wire.Safe(F.TipVel.X), tvy = Wire.Safe(F.TipVel.Y),
        hp = F.Hp, weapon = (int)F.Weapon, dead = F.Dead, blocking = F.Blocking, blockAge = F.Blocking ? now - F.BlockStart : 99,
        lunging = F.Lunging(now), stunned = F.Stunned(now), invuln = now < F.InvulnUntil, taunt = TauntText, name = Name, color = color } });
}
