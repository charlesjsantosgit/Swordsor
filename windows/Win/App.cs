// Swordsor for Windows: tray app + per-monitor overlays + the shared game core. Cross-plays with the Mac app.
using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32;
using static Swordsor.Win.Native;

namespace Swordsor.Win;

static class App
{
    public static System.Drawing.Icon Icon;
    public static string Version = "0";
    static readonly List<string> logLines = new();
    static StreamWriter logFile;

    static WinPlatform platform;
    static Game game;
    static WinAudio audio;
    static LanLink lan;
    static ComboLink combo;
    static OnlineLink online;
    static LinkSession linkSession;
    static JoinLink pendingLink;
    static Settings settings;
    static readonly List<Overlay> overlays = new();
    static readonly Renderer renderer = new();
    static NotifyIcon tray;
    static bool quitting;
    static int modalDepth;
    static System.Windows.Forms.Timer modalTimer;
    static readonly HashSet<string> peerUpdateChecked = new();
    static bool updating;
    static double lastTopmost;

    [STAThread]
    static int Main(string[] args)
    {
        Version = (System.Reflection.Assembly.GetExecutingAssembly().GetName().Version ?? new Version(0, 0, 0)).ToString(3);
        Game.AppVersion = Version;
        if (args.Contains("--version")) { AttachConsoleOut(); Console.WriteLine(Version); return 0; }
        var url = args.FirstOrDefault(a => a.StartsWith("swordsor:", StringComparison.OrdinalIgnoreCase));

        using var mutex = new Mutex(true, @"Local\Swordsor-" + Environment.UserName, out var first);
        if (!first && !args.Contains("--selftest-win"))
        {
            if (url != null) ForwardToRunning(url);
            else if (!args.Contains("--updated"))
                MessageBox.Show("Swordsor is already running. Look for the ⚔ sword icon in the tray (bottom-right, maybe under the ^ arrow).", "Swordsor");
            return 0;
        }

        Application.SetHighDpiMode(HighDpiMode.PerMonitorV2);
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Application.ThreadException += (_, e) => Crash(e.Exception);
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Crash(e.ExceptionObject as Exception);
        AppDomain.CurrentDomain.ProcessExit += (_, _) => WinPlatform.RestoreCursors();
        MainQueue.OnError = e => Log("error: " + e);
        try { Icon = new System.Drawing.Icon(System.Reflection.Assembly.GetExecutingAssembly().GetManifestResourceStream("Swordsor.ico")); } catch { Icon = System.Drawing.SystemIcons.Application; }

        OpenLog();
        CleanupOldExe();
        RegisterProtocol();
        if (args.Contains("--selftest-win")) return SelfCheck.Run(args);

        Start();
        if (url != null) MainQueue.After(1.0, () => OpenUrl(url));
        if (!settings.SeenIntro) { settings.SeenIntro = true; settings.Save(); MainQueue.After(0.8, ShowHelp); }
        if (args.Contains("--updated")) MainQueue.After(1.0, () => Banner($"UPDATED TO {Version}", "Sharper than ever."));
        Loop();
        Shutdown();
        return 0;
    }

    // MARK: setup

    public static void Start(bool network = true, bool withTray = true, bool withAudio = true)
    {
        settings = Settings.Load();
        platform = new WinPlatform { Log = s => Log(s) };
        var id = RandomNumberGenerator8();
        var name = settings.Name ?? FirstName();
        if (settings.Color < 0) { settings.Color = Random.Shared.Next(Palette.Colors.Length); settings.Save(); }
        game = new Game(platform, id, name, settings.Color, settings.FriendOnRight)
        {
            ShowIdleSword = settings.IdleSword, Announcer = settings.Announcer, Log = s => Log(s),
        };
        if (withAudio)
        {
            audio = new WinAudio { Log = s => Log(s) };
            audio.Enabled = settings.Sound;
            game.Sound = audio;
            Log($"audio: {audio.Status}, voices: {string.Join(", ", audio.Voices)}");
        }
        if (network)
        {
            lan = new LanLink(id) { Log = s => Log("net: " + s) };
            combo = new ComboLink(lan) { Log = s => Log(s) };
            combo.OnMessage = m => game.Receive(m);
            game.Net = combo;
        }
        game.OnPeerApp = (theirs, who) =>
        {
            if (!UpdateFeed.IsNewer(theirs, Version) || !peerUpdateChecked.Add(theirs)) return;
            Log($"{who} has Swordsor {theirs}; checking for an update");
            CheckForUpdates(false);
        };

        platform.OnDelta = (dx, dy) => MainQueue.Post(() => game.MouseDelta(dx, dy));
        platform.OnLeftDown = () => MainQueue.Post(game.LeftDown);
        platform.OnRightDown = () => MainQueue.Post(game.RightDown);
        platform.OnRightUp = () => MainQueue.Post(game.RightUp);
        platform.OnTaunt = () => MainQueue.Post(game.Taunt);
        platform.OnEsc = () => MainQueue.Post(() => { if (game.Bot != null) TogglePractice(); else game.Flee(); });
        platform.StartHooks();
        BuildOverlays();
        SystemEvents.DisplaySettingsChanged += (_, _) => MainQueue.Post(() => { platform.RefreshScreens(); BuildOverlays(); game.SendHello(); });
        SystemEvents.SessionSwitch += (_, _) => MainQueue.Post(() => { if (platform.Captured) game.Flee(); platform.EmergencyRelease(); });

        if (withTray)
        {
            tray = new NotifyIcon { Icon = Icon, Text = "Swordsor", Visible = true, ContextMenuStrip = new ContextMenuStrip() };
            tray.ContextMenuStrip.Opening += (_, e) => { e.Cancel = false; BuildMenu(tray.ContextMenuStrip); };
            tray.MouseClick += (_, e) =>
            {
                if (e.Button != MouseButtons.Left) return;
                typeof(NotifyIcon).GetMethod("ShowContextMenu", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)?.Invoke(tray, null);
            };
            ipc = new IpcWindow();
        }
        Log($"Swordsor {Version} started as {name} on {string.Join(", ", NetUtil.LocalIPs())}; screens {string.Join(" ", platform.Monitors.Select(m => $"[{m.Px.Width}x{m.Px.Height}@{m.Px.Left},{m.Px.Top}]"))} scale {platform.Scale:0.##}");
        if (settings.AutoUpdate) MainQueue.After(8, () => { if (Now() - settings.LastUpdateCheck > 20 * 3600) CheckForUpdates(false); });
    }

    public static Game Game => game;
    public static WinPlatform Platform => platform;
    public static IReadOnlyList<Overlay> Overlays => overlays;
    public static WinAudio Audio => audio;

    static string RandomNumberGenerator8() => Random.Shared.Next().ToString("x8");
    static double Now() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;

    static string FirstName()
    {
        try
        {
            // "Charles Santos" from the Windows account's display name, if there is one
            var sb = new System.Text.StringBuilder(256); uint len = 256;
            if (GetUserNameEx(3, sb, ref len)) { var f = sb.ToString().Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault(); if (!string.IsNullOrWhiteSpace(f)) return f; }
        }
        catch { }
        var u = Environment.UserName;
        return string.IsNullOrWhiteSpace(u) ? "Player" : char.ToUpper(u[0]) + u[1..];
    }

    [DllImport("secur32.dll", CharSet = CharSet.Unicode)] static extern bool GetUserNameEx(int format, System.Text.StringBuilder name, ref uint size);

    static void BuildOverlays()
    {
        foreach (var o in overlays) o.Dispose();
        overlays.Clear();
        foreach (var m in platform.Monitors) overlays.Add(new Overlay(m));
    }

    // MARK: loop

    static void Loop()
    {
        timeBeginPeriod(1);
        var next = MainQueue.Now;
        while (!quitting)
        {
            Application.DoEvents();
            Frame();
            next += 1.0 / 120;
            var wait = next - MainQueue.Now;
            if (wait < -0.1) next = MainQueue.Now;
            if (wait > 0.0005) MsgWaitForMultipleObjectsEx(0, null, (uint)Math.Max(1, wait * 1000), QS_ALLINPUT, MWMO_INPUTAVAILABLE);
        }
        timeEndPeriod(1);
    }

    public static void Frame()
    {
        MainQueue.Drain();
        platform.Heartbeat();
        platform.FacingRight = game.FriendOnMyRight;
        game.Tick();
        var now = MainQueue.Now;
        foreach (var o in overlays) { try { o.Render(game, renderer, platform, now); } catch (Exception e) { Log("render: " + e.Message); } }
        if (now - lastTopmost > 1.5) { lastTopmost = now; foreach (var o in overlays) o.ReassertTopmost(); }
    }

    /// Runs a modal dialog while keeping the game (and your friend's view of you) alive.
    public static T Modal<T>(Func<T> show)
    {
        modalDepth++;
        if (modalTimer == null) { modalTimer = new System.Windows.Forms.Timer { Interval = 10 }; modalTimer.Tick += (_, _) => { if (modalDepth > 0) Frame(); }; }
        modalTimer.Start();
        try { return show(); }
        finally { if (--modalDepth == 0) modalTimer.Stop(); }
    }

    static void Alert(string title, string text) => Modal(() => MessageBox.Show(text, title, MessageBoxButtons.OK, MessageBoxIcon.Information));

    public static void Banner(string t, string sub, RGB? color = null)
    {
        var m = platform.Monitors.FirstOrDefault(x => x.Primary) ?? platform.Monitors[0];
        game.Fx.AddBanner(t, sub, color ?? RGB.Cyan, new V2(m.Pt.MidX, m.Pt.MidY + 120), 3.5);
    }

    static void Shutdown()
    {
        try { lan?.Close(); online?.Close(); linkSession?.Close(); } catch { }
        platform?.Dispose();
        WinPlatform.RestoreCursors();
        foreach (var o in overlays) o.Dispose();
        audio?.Dispose();
        if (tray != null) { tray.Visible = false; tray.Dispose(); }
        logFile?.Flush();
    }

    public static void Quit() => quitting = true;

    static void Crash(Exception e)
    {
        WinPlatform.RestoreCursors();
        platform?.EmergencyRelease();
        Log("CRASH: " + e);
        logFile?.Flush();
    }

    // MARK: tray menu

    static void BuildMenu(ContextMenuStrip menu)
    {
        menu.Items.Clear();
        ToolStripMenuItem Item(string text, Action a, bool check = false, bool enabled = true)
        {
            var i = new ToolStripMenuItem(text) { Checked = check, Enabled = enabled };
            if (a != null) i.Click += (_, _) => MainQueue.Post(a);
            menu.Items.Add(i);
            return i;
        }
        var g = game;
        string status;
        if (g.Bot != null) status = "🤖 Practicing against Sir Pointsalot";
        else if (online != null && online.Connected) status = $"🌍 Fighting {g.PeerName} over the {(online.Via == "internet" ? "internet" : "network")}";
        else if (online != null && linkSession?.IsHost == true && !online.Punching) status = "🔗 Waiting for your friend to tap your link…";
        else if (online != null && online.Punching) status = $"🌍 Knocking on {g.PeerName}'s router…";
        else if (g.Peer != null && (combo?.Connected ?? false)) status = $"⚔ Connected to {g.PeerName}";
        else status = "🔍 Looking for a friend on this network…";
        Item(status, null, enabled: false);
        if (g.Peer != null || g.Bot != null) Item($"Score: {g.Name} {g.MyKills} – {g.EnemyKills} {g.Remote.State?.name ?? g.PeerName}", null, enabled: false);
        menu.Items.Add(new ToolStripSeparator());
        Item("My friend sits on my…", null, enabled: false);
        Item("    ⬅ Left", () => SetSide(false), !g.FriendOnMyRight);
        Item("    Right ➡", () => SetSide(true), g.FriendOnMyRight);
        menu.Items.Add(new ToolStripSeparator());
        Item(g.Bot == null ? "Practice vs Sir Pointsalot (bot)" : "Stop practice", TogglePractice);
        Item("🔗 Copy a Join Link for a friend…", SendJoinLink);
        Item("🔗 Join a friend's link…", JoinLinkPrompt);
        Item(online == null || linkSession != null ? "🌍 Play Online with Codes…" : "🌍 Online Match…", PlayOnline);
        Item("Connect to IP address…", ConnectIP);
        Item($"Change my name ({g.Name})…", Rename);
        Item("Change my color", () => { g.Color = (g.Color + 1) % Palette.Colors.Length; settings.Color = g.Color; settings.Save(); g.SendHello(); });
        menu.Items.Add(new ToolStripSeparator());
        Item("Sound effects", () => { if (audio != null) { audio.Enabled = !audio.Enabled; settings.Sound = audio.Enabled; settings.Save(); } }, audio?.Enabled ?? false);
        Item("Announcer & taunt voices", () => { g.Announcer = !g.Announcer; settings.Announcer = g.Announcer; settings.Save(); }, g.Announcer);
        Item("Carry sword while working", () => { g.ShowIdleSword = !g.ShowIdleSword; settings.IdleSword = g.ShowIdleSword; settings.Save(); }, g.ShowIdleSword);
        Item("Start with Windows", ToggleStartup, StartsWithWindows());
        menu.Items.Add(new ToolStripSeparator());
        var ips = NetUtil.LocalIPs();
        Item($"My IP: {(ips.Count == 0 ? "?" : string.Join(", ", ips))}", null, enabled: false);
        Item("📦 Copy install commands for a friend", () =>
        {
            SetClipboard($"Install Swordsor:\nWindows (PowerShell):\n{JoinLink.WinInstall}\nMac (Terminal):\n{JoinLink.MacInstall}");
            Banner("INSTALL COMMANDS COPIED", "Paste them to your friend");
        });
        Item("How to play…", ShowHelp);
        Item($"Check for Updates… (you have {Version})", () => CheckForUpdates(true));
        Item("Copy Diagnostics", () => { SetClipboard(Diagnostics()); Banner("DIAGNOSTICS COPIED", "Paste them to whoever is fixing this"); });
        Item("Quit Swordsor", Quit);
    }

    static void SetSide(bool right) { game.SetFriendSide(right); settings.FriendOnRight = right; settings.Save(); }

    static void SetClipboard(string s) { try { Clipboard.SetText(s); } catch (Exception e) { Log("clipboard: " + e.Message); } }

    public static void TogglePractice()
    {
        if (game.Bot != null) { game.StopPractice(); return; }
        if (game.Mode == Mode.away) game.ComeHome("practice");
        var b = new BotLink(game.Id, game.FriendOnMyRight, () => platform.Screens);
        b.OnMessage = m => game.Receive(m, true);
        game.Remote.State = null;
        game.MyKills = 0; game.EnemyKills = 0;
        game.Bot = b;
        game.GraceUntil = 0;
    }

    static void ConnectIP()
    {
        var s = Dialogs.Prompt("Connect to your friend's computer",
            "Type the IP shown in THEIR Swordsor menu (\"My IP\"). Only needed if they aren't found automatically.", "", "Connect");
        if (string.IsNullOrEmpty(s)) return;
        var parts = s.Split(':');
        lan?.Connect(parts[0], parts.Length > 1 && int.TryParse(parts[1], out var p) ? p : LanLink.DefaultPort);
    }

    static void Rename()
    {
        var s = Dialogs.Prompt("What shall your cursor be called?", "Your name shows up above your cursor and in the kill feed.", game.Name, "Knight me");
        if (string.IsNullOrWhiteSpace(s)) return;
        game.Name = s.Length > 18 ? s[..18] : s;
        settings.Name = game.Name; settings.Save(); game.SendHello();
    }

    static void ShowHelp() => Alert("⚔ Swordsor — cursor sword fighting",
        "Your cursor now carries a weapon. Your friend's does too.\n\n" +
        "1. Both of you run Swordsor on the same network. It finds them automatically (or use “Connect to IP”). Far away? Copy a Join Link and send it.\n" +
        "2. In the Swordsor tray menu, tell it which side your friend sits on.\n" +
        "3. Shove your cursor off that edge of your screen. It flies onto THEIR computer (Mac or PC).\n\n" +
        "When an enemy cursor is on your screen, nobody can click anything — your mouse becomes a sword until the intruder leaves or dies. The invader can never click your stuff. Only fight.\n\n" +
        "• Whip the mouse to swing — speed = damage\n• Click: lunge/stab\n• Hold right-click: block (tap it right before a hit to PARRY)\n" +
        "• T or Space: taunt (out loud)\n• Esc: flee like a coward (in practice: stop practicing)\n\n" +
        "Die and your cursor crashes. First to 5 is Champion of the Desktop.\nNo friend handy? “Practice vs Sir Pointsalot” in the tray menu.\n\n" +
        "Windows may ask about the firewall the first time: click Allow so friends can find you.");

    // MARK: online

    static void PlayOnline()
    {
        if (online != null && linkSession == null)
        {
            var leave = Modal(() => MessageBox.Show(online.Connected
                ? $"You're fighting {game.PeerName} {(online.Via == "internet" ? "across the internet" : "on the same network")} ({online.PeerDescription}).\n\nLeave the online match?"
                : "Still knocking on your friend's router… Make sure they pasted YOUR code and pressed Connect too.\n\nLeave the online match?",
                "Online match", MessageBoxButtons.YesNo)) == DialogResult.Yes;
            if (leave) LeaveOnline();
            return;
        }
        LeaveOnline();
        var o = new OnlineLink { Log = s => Log("online: " + s) };
        online = o;
        o.Start(NetUtil.LocalIPs().FirstOrDefault(), (code, err) =>
        {
            if (code == null) { LeaveOnline(); Alert("Can't go online", OnlineErrors.Describe(err)); return; }
            var theirs = Dialogs.OnlineCodes(code, o.NatWarning, c => { var e = OnlineLink.Decode(c) == null ? OnlineError.BadCode : (OnlineLink.Normalize(c) == OnlineLink.Normalize(code) ? OnlineError.OwnCode : OnlineError.None); return e == OnlineError.None ? null : OnlineErrors.Describe(e); });
            if (theirs == null) { LeaveOnline(); return; }
            var ce = o.Connect(theirs);
            if (ce != OnlineError.None) { LeaveOnline(); Alert("Hmm.", OnlineErrors.Describe(ce)); return; }
            ActivateOnline(o, "Waiting for your friend to paste your code");
        });
    }

    static void ActivateOnline(OnlineLink o, string waiting)
    {
        if (game.Bot != null) TogglePractice();
        if (combo != null) combo.Online = o;
        o.OnConnectedVia = via =>
        {
            Banner($"CONNECTED {(via == "internet" ? "ACROSS THE INTERNET" : "(SAME NETWORK)")}", $"Distance is no excuse. Shove your cursor off the {(game.FriendOnMyRight ? "right" : "left")} edge.");
            audio?.Play(Sfx.fanfare, 0.6f, 0);
        };
        if (waiting != null) Banner("KNOCKING ON THEIR ROUTER…", waiting);
        void Watch()
        {
            if (online != o) return;
            if (o.GaveUp)
            {
                var fromLink = linkSession != null;
                Log($"internet link gave up (peer shares our router: {o.PeerSharesRouter})");
                LeaveOnline();
                if (lan?.Connected == true) { Banner("CONNECTED NEARBY", "Over your local network instead of the internet"); return; }
                if (o.PeerSharesRouter)
                    Alert("This network won't let your computers talk",
                        "You're both on the same network, and it blocks devices from reaching each other (normal at school, work and cafés).\n\nTry a phone hotspot on one side.");
                else
                    Alert("Couldn't reach your friend's computer",
                        "Nothing came back after 2½ minutes.\n\n" + (fromLink ? "• Links only work while Swordsor stays open on their side. Ask for a fresh one.\n" : "• Did they paste YOUR code and press Connect?\n") +
                        "• Is Swordsor allowed through the firewall on both sides?\n• Some networks (school, office, some phone carriers) block this. A phone hotspot on one side usually fixes it.");
                return;
            }
            MainQueue.After(1, Watch);
        }
        MainQueue.After(1, Watch);
    }

    static void LeaveOnline()
    {
        linkSession?.Close(); linkSession = null;
        online?.Close(); online = null;
        if (combo != null) combo.Online = null;
    }

    static void SendJoinLink()
    {
        LeaveOnline();
        var s = new LinkSession { Log = m => Log("link: " + m) };
        s.OnJoinerArrived = who => Banner($"{who.ToUpperInvariant()} TAPPED YOUR LINK", "Connecting…");
        linkSession = s; online = s.Online;
        ActivateOnline(s.Online, null);
        s.Host(game.Name, NetUtil.LocalIPs().FirstOrDefault(), (l, err) =>
        {
            if (l == null) { LeaveOnline(); Alert("Can't make a link", OnlineErrors.Describe(err)); return; }
            SetClipboard(l.Message());
            Banner("CHALLENGE LINK COPIED", "Paste it to your friend (Discord, iMessage, WhatsApp…). Keep Swordsor open.");
            tray?.ShowBalloonTip(6000, "Join link copied", "Paste it to your friend. When they click it, you'll fight.", ToolTipIcon.Info);
        });
    }

    static void JoinLinkPrompt()
    {
        string clip = null;
        try { clip = Clipboard.GetText(); } catch { }
        var found = clip == null ? null : System.Text.RegularExpressions.Regex.Match(clip, @"swordsor://join/\S+", System.Text.RegularExpressions.RegexOptions.IgnoreCase).Value;
        var s = Dialogs.Prompt("Join a friend", "Paste the swordsor://join/… link your friend sent you.", found ?? "", "Join");
        if (string.IsNullOrEmpty(s)) return;
        OpenUrl(s);
    }

    public static void OpenUrl(string s)
    {
        Log($"opened URL {(s.Length > 40 ? s[..40] : s)}…");
        if (s.StartsWith("swordsor://ping", StringComparison.OrdinalIgnoreCase))
        {
            try { File.WriteAllText(Path.Combine(Settings.Dir, "pong.txt"), $"pong {Version} pid {Environment.ProcessId} {DateTime.Now}\n"); } catch { }
            return;
        }
        var l = JoinLink.Parse(s);
        if (l == null) { Alert("That link is broken", "It might have been cut off when it was copied. Ask for a fresh one."); return; }
        if (game == null) { pendingLink = l; return; }
        if (linkSession?.IsHost == true && linkSession.Link?.Room == l.Room) { Alert("That's your own link", "Send it to your friend. When THEY click it, you'll fight."); return; }
        LeaveOnline();
        var ls = new LinkSession { Log = m => Log("link: " + m) };
        linkSession = ls; online = ls.Online;
        ActivateOnline(ls.Online, $"Joining {l.HostName}…");
        ls.Join(l, game.Name, NetUtil.LocalIPs().FirstOrDefault(), err =>
        {
            if (err == OnlineError.None) return;
            LeaveOnline(); Alert($"Couldn't join {l.HostName}", OnlineErrors.Describe(err));
        });
    }

    // MARK: single instance + swordsor:// links

    static IpcWindow ipc;
    sealed class IpcWindow : NativeWindow
    {
        public IpcWindow() { CreateHandle(new CreateParams { Caption = "Swordsor-IPC", Parent = HWND_MESSAGE }); }
        protected override void WndProc(ref Message m)
        {
            if (m.Msg == WM_COPYDATA)
            {
                var cds = Marshal.PtrToStructure<COPYDATASTRUCT>(m.LParam);
                var s = Marshal.PtrToStringUni(cds.lpData, cds.cbData / 2);
                MainQueue.Post(() => OpenUrl(s));
                m.Result = (IntPtr)1;
                return;
            }
            base.WndProc(ref m);
        }
    }

    static void ForwardToRunning(string url)
    {
        for (int i = 0; i < 20; i++)
        {
            var h = FindWindowEx(HWND_MESSAGE, IntPtr.Zero, null, "Swordsor-IPC");
            if (h != IntPtr.Zero)
            {
                var p = Marshal.StringToHGlobalUni(url);
                var cds = new COPYDATASTRUCT { dwData = (IntPtr)1, cbData = (url.Length + 1) * 2, lpData = p };
                SendMessage(h, WM_COPYDATA, IntPtr.Zero, ref cds);
                Marshal.FreeHGlobal(p);
                return;
            }
            Thread.Sleep(250);
        }
    }

    static void RegisterProtocol()
    {
        try
        {
            var exe = Environment.ProcessPath;
            using var k = Registry.CurrentUser.CreateSubKey(@"Software\Classes\swordsor");
            k.SetValue("", "URL:Swordsor");
            k.SetValue("URL Protocol", "");
            using (var ic = k.CreateSubKey("DefaultIcon")) ic.SetValue("", $"\"{exe}\",0");
            using var c = k.CreateSubKey(@"shell\open\command");
            c.SetValue("", $"\"{exe}\" \"%1\"");
        }
        catch (Exception e) { Log("couldn't register swordsor:// links: " + e.Message); }
    }

    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    static bool StartsWithWindows() { try { using var k = Registry.CurrentUser.OpenSubKey(RunKey); return k?.GetValue("Swordsor") != null; } catch { return false; } }
    static void ToggleStartup()
    {
        try
        {
            using var k = Registry.CurrentUser.CreateSubKey(RunKey);
            if (k.GetValue("Swordsor") != null) k.DeleteValue("Swordsor"); else k.SetValue("Swordsor", $"\"{Environment.ProcessPath}\"");
        }
        catch (Exception e) { Log("startup: " + e.Message); }
    }

    // MARK: updates — download the new exe, rename the running one aside, swap, relaunch

    static void CleanupOldExe()
    {
        try { var old = Environment.ProcessPath + ".old"; if (File.Exists(old)) File.Delete(old); } catch { }
    }

    static void CheckForUpdates(bool userInitiated)
    {
        if (updating) return;
        updating = true;
        Task.Run(async () =>
        {
            ReleaseInfo info = null; Exception err = null;
            try { info = await UpdateFeed.FetchLatest(Version); } catch (Exception e) { err = e; }
            MainQueue.Post(() =>
            {
                updating = false;
                settings.LastUpdateCheck = Now(); settings.Save();
                if (err != null) { if (userInitiated) Alert("Couldn't check for updates", err.Message); Log("update check failed: " + err.Message); return; }
                if (info == null || !UpdateFeed.IsNewer(info.Version, Version))
                {
                    if (userInitiated) Alert("You're up to date", $"Swordsor {Version} is the sharpest version there is.");
                    return;
                }
                if (!userInitiated && settings.SkippedVersion == info.Version) return;
                OfferUpdate(info);
            });
        });
    }

    static void OfferUpdate(ReleaseInfo info)
    {
        if (game.Mode != Mode.free) { MainQueue.After(20, () => OfferUpdate(info)); return; }    // not mid-fight
        var r = Modal(() => MessageBox.Show($"Swordsor {info.Version} is out (you have {Version}).\n\n{info.Notes}\n\nUpdate now? It takes a few seconds.",
            "Swordsor update", MessageBoxButtons.YesNoCancel, MessageBoxIcon.Information));
        if (r == DialogResult.No) { settings.SkippedVersion = info.Version; settings.Save(); return; }
        if (r != DialogResult.Yes) return;
        InstallUpdate(info);
    }

    static void InstallUpdate(ReleaseInfo info)
    {
        var exe = Environment.ProcessPath;
        var tmp = exe + ".new";
        Banner("DOWNLOADING UPDATE…", $"Swordsor {info.Version}");
        Task.Run(async () =>
        {
            try
            {
                await UpdateFeed.Download(info, tmp);
                var head = new byte[2];
                using (var f = File.OpenRead(tmp)) { f.ReadExactly(head); if (f.Length < 1_000_000 || head[0] != 'M' || head[1] != 'Z') throw new Exception("download isn't a Windows program"); }
                MainQueue.Post(() =>
                {
                    try
                    {
                        var old = exe + ".old";
                        if (File.Exists(old)) File.Delete(old);
                        File.Move(exe, old);
                        File.Move(tmp, exe);
                        Log($"updated to {info.Version}; relaunching");
                        try { lan?.Close(); online?.Close(); } catch { }
                        platform.EmergencyRelease();
                        Process.Start(new ProcessStartInfo(exe, "--updated") { UseShellExecute = false });
                        Quit();
                    }
                    catch (Exception e) { Alert("Update failed", e.Message); }
                });
            }
            catch (Exception e) { MainQueue.Post(() => Alert("Update failed", e.Message)); try { File.Delete(tmp); } catch { } }
        });
    }

    // MARK: logging

    static void OpenLog()
    {
        try
        {
            var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Swordsor");
            Directory.CreateDirectory(dir);
            var path = Path.Combine(dir, "Swordsor.log");
            if (File.Exists(path) && new FileInfo(path).Length > 2_000_000) File.Delete(path);
            logFile = new StreamWriter(path, true) { AutoFlush = true };
        }
        catch { }
    }

    public static void Log(string s)
    {
        var line = $"{DateTime.Now:HH:mm:ss.fff} {s}";
        lock (logLines) { logLines.Add(line); if (logLines.Count > 400) logLines.RemoveRange(0, 100); }
        try { logFile?.WriteLine(line); } catch { }
        if (consoleAttached) Console.WriteLine(line);
    }

    static string Diagnostics()
    {
        var r = new List<string> { $"Swordsor {Version} on {RuntimeInformation.OSDescription}, {game.Name}" };
        r.Add($"IPs: {string.Join(", ", NetUtil.LocalIPs())}");
        r.Add($"screens: {string.Join(" ", platform.Monitors.Select(m => $"[{m.Px}]"))} scale {platform.Scale:0.##} hooks={platform.HooksInstalled} audio={audio?.Status}");
        r.Add($"nearby link: connected={lan?.Connected} peer={lan?.PeerEndpoint} sent={lan?.Sent} recv={lan?.Received}");
        r.Add(online != null
            ? $"internet link: public={online.PublicIP}:{online.PublicPort} connected={online.Connected} punching={online.Punching} via={online.Via} peer={online.PeerDescription} sharesRouter={online.PeerSharesRouter} sent={online.Sent} recv={online.Received} {online.NatWarning}"
            : "internet link: off");
        r.Add($"game: mode={game.Mode} peer={game.Peer?.Name ?? "-"} using={combo?.Active ?? "none"} score={game.MyKills}-{game.EnemyKills}");
        r.Add("--- last log lines");
        lock (logLines) r.AddRange(logLines.TakeLast(120));
        return string.Join("\n", r);
    }

    static bool consoleAttached;
    [DllImport("kernel32.dll")] static extern bool AttachConsole(int pid);
    public static void AttachConsoleOut()
    {
        if (consoleAttached) return;
        AttachConsole(-1);
        var o = new StreamWriter(Console.OpenStandardOutput()) { AutoFlush = true };
        Console.SetOut(o);
        consoleAttached = true;
    }
}
