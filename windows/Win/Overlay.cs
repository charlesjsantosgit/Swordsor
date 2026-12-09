// One click-through, always-on-top layered window per monitor, painted with Skia straight into a DIB and pushed
// with UpdateLayeredWindow. While idle it shrinks to a box around your cursor's sword; during a fight it covers the screen.
using SkiaSharp;
using static Swordsor.Win.Native;

namespace Swordsor.Win;

sealed class Overlay : NativeWindow, IDisposable
{
    public readonly Monitor Mon;
    readonly IntPtr memDC, dib, oldBmp, bits;
    readonly int stride, capW, capH;
    bool visible;
    System.Drawing.Rectangle lastRect;
    bool lastFull;
    double lastFullDraw;
    public int Frames;

    public Overlay(Monitor m)
    {
        Mon = m;
        CreateHandle(new CreateParams
        {
            Caption = "Swordsor",
            Style = unchecked((int)0x80000000),          // WS_POPUP
            ExStyle = WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
            X = m.Px.Left, Y = m.Px.Top, Width = 1, Height = 1,
        });
        capW = Math.Max(1, m.Px.Width); capH = Math.Max(1, m.Px.Height);
        stride = capW * 4;
        var bmi = new BITMAPINFOHEADER { biSize = 40, biWidth = capW, biHeight = -capH, biPlanes = 1, biBitCount = 32 };
        var screen = GetDC(IntPtr.Zero);
        memDC = CreateCompatibleDC(screen);
        dib = CreateDIBSection(screen, ref bmi, 0, out bits, IntPtr.Zero, 0);
        ReleaseDC(IntPtr.Zero, screen);
        oldBmp = SelectObject(memDC, dib);
    }

    protected override void WndProc(ref Message m)
    {
        const int WM_NCHITTEST = 0x84, WM_DPICHANGED = 0x02E0, WM_MOUSEACTIVATE = 0x21;
        if (m.Msg == WM_NCHITTEST) { m.Result = (IntPtr)(-1); return; }   // HTTRANSPARENT
        if (m.Msg == WM_MOUSEACTIVATE) { m.Result = (IntPtr)3; return; }  // MA_NOACTIVATE
        if (m.Msg == WM_DPICHANGED) return;                                // we place ourselves in pixels every frame
        base.WndProc(ref m);
    }

    /// Paints this monitor's part of the game. Returns true if it drew.
    public bool Render(Game g, Renderer r, WinPlatform p, double now)
    {
        var full = g.NeedsFullRedraw(Mon.Pt);
        System.Drawing.Rectangle px;
        if (full)
        {
            // a full-screen layered update is ~8 MB of pixels: 60 fps is plenty for effects
            if (lastFull && now - lastFullDraw < 1.0 / 62) return false;
            lastFullDraw = now;
            px = Mon.Px;
        }
        else
        {
            var b = g.FighterBounds(Mon.Pt);
            if (b is not Rect box) { Hide(); lastFull = false; return false; }
            px = System.Drawing.Rectangle.Intersect(p.PtToPxRect(box), Mon.Px);
            if (px.Width <= 0 || px.Height <= 0) { Hide(); lastFull = false; return false; }
        }
        lastFull = full;
        var w = Math.Min(px.Width, capW); var h = Math.Min(px.Height, capH);
        var info = new SKImageInfo(w, h, SKColorType.Bgra8888, SKAlphaType.Premul);
        using (var surf = SKSurface.Create(info, bits, stride))
        {
            var c = surf.Canvas;
            c.Clear(SKColors.Transparent);
            var view = p.PxToPt(px);
            r.Draw(c, view, Mon.Pt, g, (float)p.Scale);
            c.Flush();
        }
        var dst = new POINT(px.Left, px.Top); var size = new SIZE(w, h); var src = new POINT(0, 0);
        var blend = new BLENDFUNCTION { BlendOp = 0, SourceConstantAlpha = 255, AlphaFormat = 1 };
        UpdateLayeredWindow(Handle, IntPtr.Zero, ref dst, ref size, memDC, ref src, 0, ref blend, ULW_ALPHA);
        if (!visible)
        {
            SetWindowPos(Handle, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
            visible = true;
        }
        lastRect = px;
        Frames++;
        return true;
    }

    public void Hide()
    {
        if (!visible) return;
        SetWindowPos(Handle, IntPtr.Zero, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_HIDEWINDOW | 0x4 /*NOZORDER*/);
        visible = false;
    }

    /// The taskbar and other topmost windows can climb above us; put us back on top now and then.
    public void ReassertTopmost()
    {
        if (visible) SetWindowPos(Handle, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    }

    public void Dispose()
    {
        SelectObject(memDC, oldBmp); DeleteObject(dib); DeleteDC(memDC);
        DestroyHandle();
    }
}
