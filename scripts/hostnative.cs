using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;

// Host-side helpers for sbx.ps1: find the Windows Sandbox window and capture it from outside the VM.
public static class SbxHost
{
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }

    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr v);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h, ref POINT p);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder sb, int max);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder sb, int max);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out RECT r, int size);
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr l);

    // The guest display inside the sandbox window: the RDP client's "Output Painter Window" (OPContainerClass),
    // else its "Input Capture Window" (IHWindowClass). IntPtr.Zero if neither exists (older/other clients).
    public static IntPtr FindDisplay(IntPtr top)
    {
        IntPtr painter = IntPtr.Zero, input = IntPtr.Zero;
        EnumChildWindows(top, (h, l) => {
            if (!IsWindowVisible(h)) return true;
            string c = ClassOf(h);
            if (c == "OPContainerClass" && painter == IntPtr.Zero) painter = h;
            else if (c == "IHWindowClass" && input == IntPtr.Zero) input = h;
            return true;
        }, IntPtr.Zero);
        return painter != IntPtr.Zero ? painter : input;
    }

    // ---------------- host-side input into the guest ----------------
    // The sandbox client is an RDP client: mouse messages that reach its "Input Capture Window"
    // (IHWindowClass) are forwarded to the guest as RDP input, which the guest treats like a real
    // device. That gets through where in-guest SendInput does not (UIPI with no SYSTEM helper,
    // BlockInput, apps that ignore injected input) and needs no live agent.
    [DllImport("user32.dll", SetLastError = true)] static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, int dx, int dy, int data, UIntPtr extra);

    public static IntPtr FindInputWindow(IntPtr top)
    {
        IntPtr input = IntPtr.Zero;
        EnumChildWindows(top, (h, l) => { if (input == IntPtr.Zero && ClassOf(h) == "IHWindowClass") input = h; return true; }, IntPtr.Zero);
        return input;
    }

    static IntPtr LParam(int x, int y) { return new IntPtr((int)((uint)(ushort)(short)x | ((uint)(ushort)(short)y << 16))); }
    static void Post(IntPtr h, uint m, uint w, IntPtr l)
    {
        if (!PostMessage(h, m, new IntPtr((long)w), l)) throw new Exception("PostMessage(0x" + m.ToString("X") + ") to the sandbox input window failed (Win32 error " + Marshal.GetLastWin32Error() + ")");
    }
    // button -> { WM_xBUTTONDOWN, MK_ flag, xbutton }
    static uint[] Btn(string b)
    {
        switch ((b ?? "left").ToLowerInvariant())
        {
            case "right": return new uint[] { 0x204, 0x2, 0 };
            case "middle": return new uint[] { 0x207, 0x10, 0 };
            case "x1": return new uint[] { 0x20B, 0x20, 1 };
            case "x2": return new uint[] { 0x20B, 0x40, 2 };
            default: return new uint[] { 0x201, 0x1, 0 };
        }
    }

    // (cx, cy) are client coordinates of the input window. down/up: "click" | "down" | "up" | "move".
    public static void PostMouse(IntPtr input, int cx, int cy, string button, string what, int count)
    {
        uint[] b = Btn(button); uint xw = b[2] << 16; IntPtr lp = LParam(cx, cy);
        Post(input, 0x200, 0, lp); System.Threading.Thread.Sleep(30);
        if (what == "move") return;
        for (int i = 0; i < Math.Max(1, count); i++)
        {
            // plain presses: the RDP client builds double-clicks from timing and ignores *BUTTONDBLCLK
            if (what != "up") { Post(input, b[0], xw | b[1], lp); System.Threading.Thread.Sleep(40); }
            if (what != "down") { Post(input, b[0] + 1, xw, lp); }
            if (i < count - 1) System.Threading.Thread.Sleep(60);
        }
    }

    public static void PostDrag(IntPtr input, int x1, int y1, int x2, int y2, string button, int steps, int durationMs)
    {
        uint[] b = Btn(button); uint xw = b[2] << 16; steps = Math.Max(1, steps);
        Post(input, 0x200, 0, LParam(x1, y1)); System.Threading.Thread.Sleep(30);
        Post(input, b[0], xw | b[1], LParam(x1, y1)); System.Threading.Thread.Sleep(60);
        for (int i = 1; i <= steps; i++)
        {
            Post(input, 0x200, b[1], LParam(x1 + (x2 - x1) * i / steps, y1 + (y2 - y1) * i / steps));
            System.Threading.Thread.Sleep(Math.Max(5, durationMs / steps));
        }
        Post(input, b[0] + 1, xw, LParam(x2, y2));
    }

    // Real host mouse input at host screen (sx, sy) with the sandbox window in front; the user's
    // cursor is put back afterwards. Last resort: it briefly takes over the host mouse.
    public static void HostInputClick(int sx, int sy, string button, int count)
    {
        uint dn, up, data = 0;
        switch ((button ?? "left").ToLowerInvariant())
        {
            case "right": dn = 0x8; up = 0x10; break;
            case "middle": dn = 0x20; up = 0x40; break;
            case "x1": dn = 0x80; up = 0x100; data = 1; break;
            case "x2": dn = 0x80; up = 0x100; data = 2; break;
            default: dn = 0x2; up = 0x4; break;
        }
        POINT old; GetCursorPos(out old);
        try
        {
            SetCursorPos(sx, sy); System.Threading.Thread.Sleep(60);
            for (int i = 0; i < Math.Max(1, count); i++)
            {
                mouse_event(dn, 0, 0, (int)data, UIntPtr.Zero); System.Threading.Thread.Sleep(40);
                mouse_event(up, 0, 0, (int)data, UIntPtr.Zero); System.Threading.Thread.Sleep(60);
            }
            System.Threading.Thread.Sleep(60);
        }
        finally { SetCursorPos(old.X, old.Y); }
    }

    public static void MakeDpiAware()
    {
        try { if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return; } catch { }
        try { SetProcessDPIAware(); } catch { }
    }

    public static string WindowText(IntPtr h) { int n = GetWindowTextLength(h); var sb = new StringBuilder(n + 2); GetWindowText(h, sb, sb.Capacity); return sb.ToString(); }
    public static string ClassOf(IntPtr h) { var sb = new StringBuilder(256); GetClassName(h, sb, 256); return sb.ToString(); }
    public static uint PidOf(IntPtr h) { uint pid; GetWindowThreadProcessId(h, out pid); return pid; }

    // visible, unowned top-level windows of the given processes
    public static IntPtr[] WindowsOf(int[] pids)
    {
        var set = new HashSet<uint>(); foreach (var p in pids) set.Add((uint)p);
        var list = new List<IntPtr>();
        EnumWindows((h, l) => {
            if (IsWindowVisible(h) && GetWindow(h, 4) == IntPtr.Zero && set.Contains(PidOf(h))) list.Add(h);
            return true;
        }, IntPtr.Zero);
        return list.ToArray();
    }

    // visible frame without the invisible resize borders (DWMWA_EXTENDED_FRAME_BOUNDS), falls back to GetWindowRect
    public static RECT FrameRect(IntPtr h)
    {
        RECT r;
        if (DwmGetWindowAttribute(h, 9, out r, Marshal.SizeOf(typeof(RECT))) == 0 && r.Right > r.Left) return r;
        GetWindowRect(h, out r); return r;
    }

    public static RECT ClientScreenRect(IntPtr h)
    {
        RECT c; GetClientRect(h, out c);
        POINT p = new POINT(); ClientToScreen(h, ref p);
        RECT r; r.Left = p.X; r.Top = p.Y; r.Right = p.X + c.Right; r.Bottom = p.Y + c.Bottom; return r;
    }

    public static void Activate(IntPtr h)
    {
        if (IsIconic(h)) ShowWindow(h, 9); // SW_RESTORE
        keybd_event(0x12, 0, 0, UIntPtr.Zero); keybd_event(0x12, 0, 2, UIntPtr.Zero); // Alt tap unlocks SetForegroundWindow
        BringWindowToTop(h); SetForegroundWindow(h);
    }

    // Renders the whole window (incl. frame) with PrintWindow(PW_RENDERFULLCONTENT). Works while occluded/off-screen,
    // not while minimized. Returned bitmap's origin = GetWindowRect(h).TopLeft.
    public static Bitmap CapturePrint(IntPtr h)
    {
        RECT r; GetWindowRect(h, out r);
        int w = r.Right - r.Left, hh = r.Bottom - r.Top;
        if (w <= 0 || hh <= 0) throw new Exception("window has no area");
        var bmp = new Bitmap(w, hh, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(bmp))
        {
            IntPtr hdc = g.GetHdc();
            bool ok;
            try { ok = PrintWindow(h, hdc, 2); } finally { g.ReleaseHdc(hdc); }
            if (!ok) { bmp.Dispose(); throw new Exception("PrintWindow failed"); }
        }
        return bmp;
    }

    public static Bitmap CaptureScreen(int x, int y, int w, int h)
    {
        var bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(x, y, 0, 0, new Size(w, h));
        return bmp;
    }

    public static Bitmap Crop(Bitmap src, int x, int y, int w, int h)
    {
        x = Math.Max(0, x); y = Math.Max(0, y);
        w = Math.Min(w, src.Width - x); h = Math.Min(h, src.Height - y);
        if (w <= 0 || h <= 0) throw new Exception("crop outside the captured image");
        return src.Clone(new Rectangle(x, y, w, h), src.PixelFormat);
    }

    // true if (almost) every sampled pixel has the same color - typical of a failed/blank capture
    public static bool LooksBlank(Bitmap b)
    {
        int stepX = Math.Max(1, b.Width / 40), stepY = Math.Max(1, b.Height / 40);
        int first = b.GetPixel(b.Width / 2, b.Height / 2).ToArgb() & 0xFFFFFF;
        int same = 0, total = 0;
        for (int y = stepY / 2; y < b.Height; y += stepY)
            for (int x = stepX / 2; x < b.Width; x += stepX)
            {
                total++;
                if ((b.GetPixel(x, y).ToArgb() & 0xFFFFFF) == first) same++;
            }
        return total > 0 && same >= total * 0.995;
    }
}
