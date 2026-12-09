// Windows side of the Platform: screens in Mac-style points (y up, origin at the primary screen's bottom-left),
// mouse capture via low-level hooks (a visiting cursor can only fight, never click), edge pushes via raw input.
using System.Runtime.InteropServices;
using static Swordsor.Win.Native;

namespace Swordsor.Win;

sealed class Monitor
{
    public System.Drawing.Rectangle Px;   // physical pixels
    public Rect Pt;                        // game points
    public bool Primary;
    public string Name;
}

sealed class WinPlatform : IPlatform, IDisposable
{
    public Monitor[] Monitors = Array.Empty<Monitor>();
    public double Scale = 1;
    System.Drawing.Rectangle primaryPx;
    public Rect[] Screens { get; private set; } = Array.Empty<Rect>();
    public double Now => MainQueue.Now;

    // set by the game thread, read by the hook thread
    volatile bool captured;
    public bool Captured => captured;
    public volatile bool FacingRight = true;
    long heartbeat;                        // Stopwatch ticks of the last game frame
    V2 freePos;
    POINT park;

    // hook-thread → game-thread input
    public Action<double, double> OnDelta;   // dx, dy in points (y down)
    public Action OnLeftDown, OnRightDown, OnRightUp, OnEsc, OnTaunt;
    public Action<string> Log = _ => { };

    readonly object pushLock = new();
    double edgePush, lastPushAt;

    Thread hookThread; uint hookThreadId;
    IntPtr mouseHook, keyHook;
    HookProc mouseProc, keyProc;             // keep delegates alive
    RawSink rawSink;
    public bool HooksInstalled => mouseHook != IntPtr.Zero && keyHook != IntPtr.Zero;
    public int HookEvents, SwallowedMoves;

    public WinPlatform()
    {
        RefreshScreens();
        RestoreCursors();     // in case a previous run died with the cursor hidden
    }

    public void RefreshScreens()
    {
        var all = Screen.AllScreens.OrderByDescending(s => s.Primary).ToArray();
        var prim = all.FirstOrDefault(s => s.Primary) ?? all[0];
        primaryPx = prim.Bounds;
        Scale = DpiScale(prim.Bounds);
        Monitors = all.Select(s => new Monitor { Px = s.Bounds, Pt = PxToPt(s.Bounds), Primary = s.Primary, Name = s.DeviceName }).ToArray();
        Screens = Monitors.Select(m => m.Pt).ToArray();
    }

    static double DpiScale(System.Drawing.Rectangle r)
    {
        try
        {
            var mon = MonitorFromPoint(new POINT(r.Left + r.Width / 2, r.Top + r.Height / 2), 2);
            if (GetDpiForMonitor(mon, 0, out var dx, out _) == 0 && dx > 0) return dx / 96.0;
        }
        catch { }
        return 1;
    }

    public Rect PxToPt(System.Drawing.Rectangle r) =>
        new((r.Left - primaryPx.Left) / Scale, (primaryPx.Bottom - r.Bottom) / Scale, r.Width / Scale, r.Height / Scale);
    public V2 PxToPt(int x, int y) => new((x - primaryPx.Left) / Scale, (primaryPx.Bottom - y) / Scale);
    public (int x, int y) PtToPx(V2 p) => ((int)Math.Round(p.X * Scale + primaryPx.Left), (int)Math.Round(primaryPx.Bottom - p.Y * Scale));
    /// A point-space rect → the pixel rect it covers (rounded outward).
    public System.Drawing.Rectangle PtToPxRect(Rect r)
    {
        int l = (int)Math.Floor(r.MinX * Scale + primaryPx.Left), rr = (int)Math.Ceiling(r.MaxX * Scale + primaryPx.Left);
        int t = (int)Math.Floor(primaryPx.Bottom - r.MaxY * Scale), b = (int)Math.Ceiling(primaryPx.Bottom - r.MinY * Scale);
        return System.Drawing.Rectangle.FromLTRB(l, t, rr, b);
    }

    public V2 MouseLocation()
    {
        if (captured) return freePos;
        return GetCursorPos(out var p) ? PxToPt(p.X, p.Y) : freePos;
    }

    public void Heartbeat() => Interlocked.Exchange(ref heartbeat, System.Diagnostics.Stopwatch.GetTimestamp());

    public void Capture()
    {
        if (captured) return;
        freePos = MouseLocation();
        // park the real (hidden) cursor mid-screen so every swallowed move reads as a clean delta, even toward an edge
        park = new POINT(primaryPx.Left + primaryPx.Width / 2, primaryPx.Top + primaryPx.Height / 2);
        Heartbeat();
        captured = true;
        SetCursorPos(park.X, park.Y);
        HideCursors();
        Log("mouse captured");
    }

    public void Release(V2 warpTo)
    {
        if (!captured) return;
        captured = false;
        var (x, y) = PtToPx(warpTo);
        SetCursorPos(x, y);
        RestoreCursors();
        Log($"mouse released at {x},{y}");
    }

    public void EmergencyRelease()
    {
        if (captured) { captured = false; RestoreCursors(); }
    }

    public double TakeEdgePush(bool facingRight)
    {
        lock (pushLock)
        {
            if (Now - lastPushAt > 0.4) edgePush = 0;
            var v = edgePush;
            if (v > 28) edgePush = 0;
            return v;
        }
    }

    // MARK: cursor hiding (every system cursor swapped for a blank one, restored from the user's scheme)

    static IntPtr blank;
    static readonly uint[] cursorIds = { 32512, 32513, 32514, 32515, 32516, 32642, 32643, 32644, 32645, 32646, 32648, 32649, 32650, 32651 };
    static bool hidden;
    static void HideCursors()
    {
        try
        {
            if (blank == IntPtr.Zero) blank = CreateCursor(IntPtr.Zero, 0, 0, 32, 32, Enumerable.Repeat((byte)0xFF, 128).ToArray(), new byte[128]);
            foreach (var id in cursorIds) SetSystemCursor(CopyIcon(blank), id);
            hidden = true;
        }
        catch { }
    }
    public static void RestoreCursors()
    {
        try { SystemParametersInfo(SPI_SETCURSORS, 0, IntPtr.Zero, 0); hidden = false; } catch { }
    }
    public static bool CursorHidden => hidden;

    // MARK: hooks (own thread + message loop so a slow frame never delays system input)

    public void StartHooks()
    {
        var ready = new ManualResetEventSlim();
        hookThread = new Thread(() =>
        {
            hookThreadId = GetCurrentThreadId();
            mouseProc = MouseHook; keyProc = KeyHook;
            var mod = GetModuleHandle(null);
            mouseHook = SetWindowsHookEx(WH_MOUSE_LL, mouseProc, mod, 0);
            keyHook = SetWindowsHookEx(WH_KEYBOARD_LL, keyProc, mod, 0);
            try { rawSink = new RawSink(this); } catch (Exception e) { Log("raw input unavailable: " + e.Message); }
            ready.Set();
            while (GetMessage(out var msg, IntPtr.Zero, 0, 0) > 0) { TranslateMessage(ref msg); DispatchMessage(ref msg); }
            UnhookWindowsHookEx(mouseHook); UnhookWindowsHookEx(keyHook);
            rawSink?.DestroyHandle();
        }) { IsBackground = true, Name = "input-hooks", Priority = ThreadPriority.Highest };
        hookThread.SetApartmentState(ApartmentState.STA);
        hookThread.Start();
        ready.Wait(3000);
        Log($"hooks: mouse={(mouseHook != IntPtr.Zero)} keyboard={(keyHook != IntPtr.Zero)} raw={(rawSink != null)}");
    }

    /// If the game thread stops ticking while we hold the mouse, give it back. Nobody gets trapped.
    bool StillAlive()
    {
        var age = (System.Diagnostics.Stopwatch.GetTimestamp() - Interlocked.Read(ref heartbeat)) / (double)System.Diagnostics.Stopwatch.Frequency;
        if (age < 2) return true;
        captured = false; RestoreCursors();
        return false;
    }

    IntPtr MouseHook(int code, IntPtr wParam, IntPtr lParam)
    {
        if (code >= 0 && captured && StillAlive())
        {
            HookEvents++;
            var m = Marshal.PtrToStructure<MSLLHOOKSTRUCT>(lParam);
            switch ((int)wParam)
            {
                case WM_MOUSEMOVE:
                    var dx = m.pt.X - park.X; var dy = m.pt.Y - park.Y;
                    if (dx != 0 || dy != 0) { SwallowedMoves++; var s = Scale; OnDelta?.Invoke(dx / s, dy / s); }
                    break;
                case WM_LBUTTONDOWN: OnLeftDown?.Invoke(); break;
                case WM_RBUTTONDOWN: OnRightDown?.Invoke(); break;
                case WM_RBUTTONUP: OnRightUp?.Invoke(); break;
            }
            return (IntPtr)1;      // swallowed: the visiting/defending cursor never clicks anything
        }
        return CallNextHookEx(IntPtr.Zero, code, wParam, lParam);
    }

    static bool Down(int vk) => (GetAsyncKeyState(vk) & 0x8000) != 0;

    IntPtr KeyHook(int code, IntPtr wParam, IntPtr lParam)
    {
        if (code >= 0 && captured && StillAlive())
        {
            var k = Marshal.PtrToStructure<KBDLLHOOKSTRUCT>(lParam);
            var vk = (int)k.vkCode;
            bool modifier = vk is >= 0xA0 and <= 0xA5 or 0x10 or 0x11 or 0x12 or 0x5B or 0x5C or 0x14;
            bool chord = Down(0x11) || Down(0x12) || Down(0x5B) || Down(0x5C);   // Ctrl / Alt / Win still work (Alt+Tab, Ctrl+Alt+Del…)
            if (!modifier && !chord)
            {
                var msg = (int)wParam;
                if (msg is WM_KEYDOWN or WM_SYSKEYDOWN && (k.flags & 0x80) == 0)
                {
                    if (vk == 0x1B) OnEsc?.Invoke();
                    else if (vk == 0x54 || vk == 0x20) OnTaunt?.Invoke();
                }
                return (IntPtr)1;
            }
        }
        return CallNextHookEx(IntPtr.Zero, code, wParam, lParam);
    }

    /// Raw input sees how hard you're shoving against the screen edge (the cursor itself can't go further).
    sealed class RawSink : NativeWindow
    {
        readonly WinPlatform p;
        public RawSink(WinPlatform p)
        {
            this.p = p;
            CreateHandle(new CreateParams { Caption = "Swordsor-Raw", Parent = HWND_MESSAGE });
            var dev = new[] { new RAWINPUTDEVICE { UsagePage = 1, Usage = 2, Flags = RIDEV_INPUTSINK, Target = Handle } };
            if (!RegisterRawInputDevices(dev, 1, (uint)Marshal.SizeOf<RAWINPUTDEVICE>())) throw new Exception("RegisterRawInputDevices failed");
        }
        protected override void WndProc(ref Message m)
        {
            if (m.Msg == WM_INPUT) { try { p.OnRaw(m.LParam); } catch { } }
            base.WndProc(ref m);
        }
    }

    readonly IntPtr rawBuf = Marshal.AllocHGlobal(256);
    void OnRaw(IntPtr hRaw)
    {
        uint size = 256;
        var hs = (uint)Marshal.SizeOf<RAWINPUTHEADER>();
        if (GetRawInputData(hRaw, RID_INPUT, rawBuf, ref size, hs) == unchecked((uint)-1)) return;
        var h = Marshal.PtrToStructure<RAWINPUTHEADER>(rawBuf);
        if (h.Type != 0) return;
        var mouse = Marshal.PtrToStructure<RAWMOUSE>(rawBuf + (int)hs);
        if ((mouse.Flags & 1) != 0 || mouse.LastX == 0) return;      // absolute devices (tablets, remote desktop) can't "push"
        NoteMove(mouse.LastX);
    }

    void NoteMove(double dx)
    {
        lock (pushLock)
        {
            if (captured || Down(0x01) || Down(0x02)) { edgePush = 0; return; }
            if (!GetCursorPos(out var c)) return;
            var p = PxToPt(c.X, c.Y);
            var u = Game.Union(Screens);
            var right = FacingRight;
            var atEdge = right ? p.X >= u.MaxX - 1.5 : p.X <= u.MinX + 0.5;
            if (atEdge && (right ? dx > 0 : dx < 0)) { edgePush += Math.Abs(dx); lastPushAt = Now; }
            else if (!atEdge) edgePush = 0;
        }
    }

    public void Dispose()
    {
        EmergencyRelease();
        if (hookThreadId != 0) PostThreadMessage(hookThreadId, WM_QUIT, IntPtr.Zero, IntPtr.Zero);
    }
}
