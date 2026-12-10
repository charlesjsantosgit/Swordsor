// `Swordsor.exe --selftest-win <outdir>`: drives the REAL Windows build with synthetic input on a real desktop
// (used on a Windows CI runner) and writes report.txt + screenshots. Exit code 0 = everything passed.
using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32;
using static Swordsor.Win.Native;

namespace Swordsor.Win;

static class SelfCheck
{
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr extra; }
    [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort vk, scan; public uint flags, time; public IntPtr extra; }
    [StructLayout(LayoutKind.Explicit)] struct INPUTUNION { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public INPUTUNION u; }
    [DllImport("user32.dll")] static extern uint SendInput(uint n, INPUT[] inputs, int size);

    static void Move(int dx, int dy)
    {
        var i = new INPUT { type = 0, u = new INPUTUNION { mi = new MOUSEINPUT { dx = dx, dy = dy, dwFlags = 0x0001 } } };
        SendInput(1, new[] { i }, Marshal.SizeOf<INPUT>());
    }
    static void Click(uint down, uint up)
    {
        var a = new INPUT { type = 0, u = new INPUTUNION { mi = new MOUSEINPUT { dwFlags = down } } };
        var b = new INPUT { type = 0, u = new INPUTUNION { mi = new MOUSEINPUT { dwFlags = up } } };
        SendInput(2, new[] { a, b }, Marshal.SizeOf<INPUT>());
    }
    static void Key(ushort vk)
    {
        var a = new INPUT { type = 1, u = new INPUTUNION { ki = new KEYBDINPUT { vk = vk } } };
        var b = new INPUT { type = 1, u = new INPUTUNION { ki = new KEYBDINPUT { vk = vk, flags = 2 } } };
        SendInput(2, new[] { a, b }, Marshal.SizeOf<INPUT>());
    }

    static readonly List<string> lines = new();
    static int fails;
    static void Check(bool ok, string what)
    {
        var l = (ok ? "  ✅ " : "  ❌ ") + what;
        lines.Add(l); Console.WriteLine(l); App.Log(l);
        if (!ok) fails++;
    }
    static void Note(string s) { lines.Add("     " + s); Console.WriteLine("     " + s); App.Log(s); }

    /// Pumps frames (and the Windows message queue) for a while, like the real loop.
    static void Run(double seconds, Func<bool> until = null)
    {
        var end = MainQueue.Now + seconds;
        while (MainQueue.Now < end)
        {
            Application.DoEvents();
            App.Frame();
            if (until != null && until()) return;
            Thread.Sleep(8);
        }
    }

    static void Shot(string dir, string name)
    {
        try
        {
            var b = SystemInformation.VirtualScreen;
            using var bmp = new System.Drawing.Bitmap(b.Width, b.Height);
            using (var g = System.Drawing.Graphics.FromImage(bmp)) g.CopyFromScreen(b.Left, b.Top, 0, 0, b.Size);
            bmp.Save(Path.Combine(dir, name), System.Drawing.Imaging.ImageFormat.Png);
            Note("screenshot " + name);
        }
        catch (Exception e) { Note($"screenshot {name} failed: {e.Message}"); }
    }

    public static int Run(string[] args)
    {
        App.AttachConsoleOut();
        var i = Array.IndexOf(args, "--selftest-win");
        var dir = i + 1 < args.Length && !args[i + 1].StartsWith("-") ? args[i + 1] : Path.Combine(Path.GetTempPath(), "swordsor-selftest");
        Directory.CreateDirectory(dir);
        Console.WriteLine($"Swordsor {App.Version} Windows self-check → {dir}");
        var sw = Stopwatch.StartNew();
        try { Body(dir); }
        catch (Exception e) { Check(false, "crashed: " + e); }
        finally
        {
            WinPlatform.RestoreCursors();
            App.Platform?.EmergencyRelease();
        }
        lines.Add(fails == 0 ? "ALL GOOD ⚔️" : $"{fails} FAILED");
        Console.WriteLine(lines[^1] + $" ({sw.Elapsed.TotalSeconds:0.0}s)");
        File.WriteAllLines(Path.Combine(dir, "report.txt"), lines);
        Environment.Exit(fails == 0 ? 0 : 1);
        return 0;
    }

    static void Body(string dir)
    {
        App.Start(network: true, withTray: true, withAudio: true);
        var p = App.Platform; var g = App.Game;

        lines.Add("startup");
        Check(p.Monitors.Length > 0, $"found {p.Monitors.Length} monitor(s): {string.Join(" ", p.Monitors.Select(m => $"{m.Px.Width}x{m.Px.Height}"))}, scale {p.Scale:0.##}");
        var u = Game.Union(p.Screens);
        Check(Math.Abs(p.Screens[0].MinX) < 0.01 && Math.Abs(p.Screens[0].MinY) < 0.01, $"primary screen sits at the origin in points ({p.Screens[0].MinX},{p.Screens[0].MinY} {p.Screens[0].W}x{p.Screens[0].H})");
        Check(p.HooksInstalled, "low-level mouse + keyboard hooks installed");
        var ips = NetUtil.LocalIPs();
        Check(ips.Count > 0, $"found a local IP to show friends ({ips.Count} address(es), even inside a VM)");
        Check(App.Overlays.Count == p.Monitors.Length, $"{App.Overlays.Count} overlay window(s)");
        var a = App.Audio;
        Check(a != null && a.Bank.FromFile.Count >= 17, $"sound bank: {a?.Bank.FromFile.Count} recorded clips");
        Note($"audio output: {a?.Status}");
        Note($"voices: {(a == null ? "-" : string.Join(", ", a.Voices))}");
        using (var k = Registry.CurrentUser.OpenSubKey(@"Software\Classes\swordsor\shell\open\command"))
            Check((k?.GetValue("") as string)?.Contains(Environment.ProcessPath ?? "?", StringComparison.OrdinalIgnoreCase) == true, "swordsor:// links registered to this exe");

        // coordinate round trip
        var mid = new V2(u.MidX, u.MidY);
        var (px, py) = p.PtToPx(mid);
        var back = p.PxToPt(px, py);
        Check(Math.Abs(back.X - mid.X) < 1 && Math.Abs(back.Y - mid.Y) < 1, $"points ↔ pixels round trip ({mid.X:0},{mid.Y:0}) → ({px},{py}) → ({back.X:0},{back.Y:0})");
        SetCursorPos(px, py);
        Run(0.3);
        var ml = p.MouseLocation();
        Check(Math.Abs(ml.X - mid.X) < 2 && Math.Abs(ml.Y - mid.Y) < 2, $"mouse location reads back in points ({ml.X:0},{ml.Y:0})");

        lines.Add("idle sword follows the cursor");
        Run(1.0);
        var frames0 = App.Overlays.Sum(o => o.Frames);
        Check(frames0 > 0, $"overlay painted {frames0} frame(s) while idle");
        Shot(dir, "1-idle-sword.png");

        lines.Add("edge push (raw input)");
        g.SetFriendSide(true);
        var (ex, ey) = p.PtToPx(new V2(u.MaxX - 0.5, u.MidY));
        SetCursorPos(ex, ey);
        Run(0.2);
        double push = 0;
        for (int n = 0; n < 12; n++) { Move(4, 0); Run(0.02); push = Math.Max(push, p.TakeEdgePush(true)); }
        Check(push > 10, $"shoving against the right edge registers ({push:0} px of push)");
        SetCursorPos(px, py); Run(0.6);

        lines.Add("practice: Sir Pointsalot invades, the mouse becomes a sword");
        App.TogglePractice();
        Check(g.Bot != null, "practice started");
        Run(12, () => p.Captured);
        Check(p.Captured, "mouse captured once the bot was on my screen");
        Check(WinPlatform.CursorHidden, "system cursor hidden while fighting");
        Shot(dir, "2-practice-captured.png");
        if (p.Captured)
        {
            var before = g.Me.Hand;
            GetCursorPos(out var parkBefore);
            var swallowed0 = p.SwallowedMoves;
            for (int n = 0; n < 30; n++) { Move(n % 2 == 0 ? 25 : -18, n % 3 == 0 ? -10 : 8); Run(0.016); }
            GetCursorPos(out var parkAfter);
            Check(p.SwallowedMoves - swallowed0 >= 20, $"real mouse moves were swallowed ({p.SwallowedMoves - swallowed0}) and fed to the sword");
            Check(Math.Abs(parkAfter.X - parkBefore.X) < 3 && Math.Abs(parkAfter.Y - parkBefore.Y) < 3, $"the real cursor stayed parked ({parkBefore.X},{parkBefore.Y}) → ({parkAfter.X},{parkAfter.Y}), so nothing underneath gets touched");
            Check((g.Me.Hand - before).Len > 5, $"the sword moved ({before.X:0},{before.Y:0}) → ({g.Me.Hand.X:0},{g.Me.Hand.Y:0})");

            // A click must never reach the desktop: open a window and click it while captured.
            using var probe = new Form { Text = "click-probe", StartPosition = FormStartPosition.Manual, Bounds = new System.Drawing.Rectangle(parkBefore.X - 150, parkBefore.Y - 100, 300, 200), TopMost = true, ShowInTaskbar = false };
            int clicks = 0; probe.MouseDown += (_, _) => clicks++;
            probe.Show(); Run(0.3);
            Click(0x0002, 0x0004);   // left down/up
            Run(0.3);
            Check(clicks == 0, "a click while fighting did NOT reach the window under the cursor");
            probe.Close();

            var t0 = MainQueue.Now; Run(6);   // let the duel play out a bit
            Note($"duel: hits dealt {g.Stats.HitsDealt}, taken {g.Stats.HitsTaken}, score {g.MyKills}-{g.EnemyKills}");
            Shot(dir, "3-practice-duel.png");

            Key(0x1B);                       // Esc
            Run(2, () => g.Bot == null && !p.Captured);
            Check(g.Bot == null, "Esc stopped practice");
            Check(!p.Captured, "mouse given back after practice");
            Check(!WinPlatform.CursorHidden, "system cursor restored");
        }
        else Run(1);

        lines.Add("after the fight");
        int clicks2 = 0;
        GetCursorPos(out var cp);
        using (var probe2 = new Form { Text = "click-probe-2", StartPosition = FormStartPosition.Manual, Bounds = new System.Drawing.Rectangle(cp.X - 150, cp.Y - 100, 300, 200), TopMost = true, ShowInTaskbar = false })
        {
            probe2.MouseDown += (_, _) => clicks2++;
            probe2.Show(); Run(0.4);
            SetCursorPos(cp.X, cp.Y); Run(0.1);
            Click(0x0002, 0x0004);
            Run(0.4);
        }
        Check(clicks2 == 1, "clicks work normally again once the fight is over");

        // Watchdog: if the game freezes mid-capture the hooks hand the mouse back by themselves.
        lines.Add("freeze watchdog");
        p.Capture();
        Check(p.Captured, "captured on purpose");
        Thread.Sleep(2300);              // no frames → no heartbeat
        Move(5, 0); Thread.Sleep(100);
        Check(!p.Captured, "a frozen game releases the mouse by itself after 2 s");
        WinPlatform.RestoreCursors();

        lines.Add("internet");
        var o = new OnlineLink { Log = s => App.Log("online: " + s) };
        string code = null; var err = OnlineError.None; bool done = false;
        o.Start(NetUtil.LocalIPs().FirstOrDefault(), (c, e) => { code = c; err = e; done = true; });
        Run(10, () => done);
        Check(code != null && OnlineLink.Decode(code) != null, code != null ? $"got an online code from STUN ({code.Length} chars, decodes)" : $"online code failed: {err}");
        o.Close();

        lines.Add("join link via swordsor:// URL (second instance → running one)");
        App.OpenUrl("swordsor://ping");
        var pong = Path.Combine(Settings.Dir, "pong.txt");
        Check(File.Exists(pong) && File.ReadAllText(pong).Contains(App.Version), "swordsor://ping reached the app");

        var shots = App.Overlays.Sum(x => x.Frames);
        Note($"overlay frames total: {shots}, hook events {p.HookEvents}");
    }
}
