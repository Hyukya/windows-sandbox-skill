using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class SbxNative
{
    // ---------------- structs ----------------
    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT { public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)]
    public struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)]
    public struct HARDWAREINPUT { public uint uMsg; public ushort wParamL; public ushort wParamH; }
    [StructLayout(LayoutKind.Explicit)]
    public struct InputUnion { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; [FieldOffset(0)] public HARDWAREINPUT hi; }
    [StructLayout(LayoutKind.Sequential)]
    public struct INPUT { public uint type; public InputUnion U; }
    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X; public int Y; }
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }

    public const uint INPUT_MOUSE = 0, INPUT_KEYBOARD = 1;
    public const uint KEYEVENTF_EXTENDEDKEY = 0x1, KEYEVENTF_KEYUP = 0x2, KEYEVENTF_UNICODE = 0x4;
    public const uint MOUSEEVENTF_LEFTDOWN = 0x2, MOUSEEVENTF_LEFTUP = 0x4, MOUSEEVENTF_RIGHTDOWN = 0x8, MOUSEEVENTF_RIGHTUP = 0x10,
                      MOUSEEVENTF_MIDDLEDOWN = 0x20, MOUSEEVENTF_MIDDLEUP = 0x40, MOUSEEVENTF_XDOWN = 0x80, MOUSEEVENTF_XUP = 0x100,
                      MOUSEEVENTF_WHEEL = 0x800, MOUSEEVENTF_HWHEEL = 0x1000;

    // ---------------- imports ----------------
    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] inputs, int cb);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] static extern short VkKeyScan(char ch);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr v);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hgt, bool repaint);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder sb, int max);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder sb, int max);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);

    // ---------------- helpers ----------------
    public static int InputSize() { return Marshal.SizeOf(typeof(INPUT)); }

    public static void MakeDpiAware()
    {
        try { if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return; } catch { }
        try { SetProcessDPIAware(); } catch { }
    }

    static uint Send(List<INPUT> list)
    {
        if (list.Count == 0) return 0;
        uint r = SendInput((uint)list.Count, list.ToArray(), InputSize());
        if (r != list.Count) throw new Exception("SendInput sent " + r + "/" + list.Count + " events (Win32 error " + Marshal.GetLastWin32Error() + "). Target may be elevated or on the secure desktop.");
        return r;
    }

    static INPUT Mouse(uint flags, uint data)
    {
        INPUT i = new INPUT(); i.type = INPUT_MOUSE; i.U.mi.dwFlags = flags; i.U.mi.mouseData = data; return i;
    }

    static INPUT Key(ushort vk, ushort scan, uint flags)
    {
        INPUT i = new INPUT(); i.type = INPUT_KEYBOARD; i.U.ki.wVk = vk; i.U.ki.wScan = scan; i.U.ki.dwFlags = flags; return i;
    }

    static bool IsExtended(ushort vk)
    {
        switch (vk)
        {
            case 0x21: case 0x22: case 0x23: case 0x24: case 0x25: case 0x26: case 0x27: case 0x28: // pgup..down
            case 0x2D: case 0x2E: // insert delete
            case 0x5B: case 0x5C: case 0x5D: // lwin rwin apps
            case 0x6F: case 0x90: case 0xA3: case 0xA5: case 0x2C: // divide numlock rctrl ralt printscreen
                return true;
        }
        return false;
    }

    public static void MouseButton(string button, bool down)
    {
        uint f; uint data = 0;
        switch ((button ?? "left").ToLowerInvariant())
        {
            case "right": f = down ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_RIGHTUP; break;
            case "middle": f = down ? MOUSEEVENTF_MIDDLEDOWN : MOUSEEVENTF_MIDDLEUP; break;
            case "x1": f = down ? MOUSEEVENTF_XDOWN : MOUSEEVENTF_XUP; data = 1; break;
            case "x2": f = down ? MOUSEEVENTF_XDOWN : MOUSEEVENTF_XUP; data = 2; break;
            default: f = down ? MOUSEEVENTF_LEFTDOWN : MOUSEEVENTF_LEFTUP; break;
        }
        Send(new List<INPUT> { Mouse(f, data) });
    }

    public static void Wheel(int clicks, bool horizontal)
    {
        Send(new List<INPUT> { Mouse(horizontal ? MOUSEEVENTF_HWHEEL : MOUSEEVENTF_WHEEL, unchecked((uint)(clicks * 120))) });
    }

    public static void KeyEvent(ushort vk, bool down)
    {
        uint f = down ? 0 : KEYEVENTF_KEYUP;
        if (IsExtended(vk)) f |= KEYEVENTF_EXTENDEDKEY;
        Send(new List<INPUT> { Key(vk, 0, f) });
    }

    public static void Chord(ushort[] vks)
    {
        var l = new List<INPUT>();
        foreach (var vk in vks) l.Add(Key(vk, 0, IsExtended(vk) ? KEYEVENTF_EXTENDEDKEY : 0));
        for (int i = vks.Length - 1; i >= 0; i--) l.Add(Key(vks[i], 0, KEYEVENTF_KEYUP | (IsExtended(vks[i]) ? KEYEVENTF_EXTENDEDKEY : 0)));
        Send(l);
    }

    // Returns vk in low byte, shift state in high byte (VkKeyScan semantics); -1 if none.
    public static short CharToVk(char c) { return VkKeyScan(c); }

    public static void TypeText(string text, int delayMs)
    {
        var batch = new List<INPUT>();
        foreach (char c in text)
        {
            if (c == '\r') continue;
            if (c == '\n') { batch.Add(Key(0x0D, 0, 0)); batch.Add(Key(0x0D, 0, KEYEVENTF_KEYUP)); }
            else if (c == '\t') { batch.Add(Key(0x09, 0, 0)); batch.Add(Key(0x09, 0, KEYEVENTF_KEYUP)); }
            else { batch.Add(Key(0, c, KEYEVENTF_UNICODE)); batch.Add(Key(0, c, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP)); }
            if (delayMs > 0 || batch.Count >= 200) { Send(batch); batch.Clear(); if (delayMs > 0) System.Threading.Thread.Sleep(delayMs); }
        }
        Send(batch);
    }

    public static string WindowText(IntPtr h)
    {
        int n = GetWindowTextLength(h); var sb = new StringBuilder(n + 2); GetWindowText(h, sb, sb.Capacity); return sb.ToString();
    }
    public static string ClassOf(IntPtr h) { var sb = new StringBuilder(256); GetClassName(h, sb, 256); return sb.ToString(); }

    // SetWindowDisplayAffinity value of a window: 0 none, 1 WDA_MONITOR (black in captures),
    // 0x11 WDA_EXCLUDEFROMCAPTURE (missing from captures). 0 when it cannot be read.
    [DllImport("user32.dll")] static extern bool GetWindowDisplayAffinity(IntPtr h, out uint affinity);
    public static uint DisplayAffinity(IntPtr h) { uint a; return GetWindowDisplayAffinity(h, out a) ? a : 0; }

    public static IntPtr[] TopWindows(bool includeHidden)
    {
        var list = new List<IntPtr>();
        EnumWindows((h, l) => {
            if (includeHidden || (IsWindowVisible(h) && GetWindow(h, 4) == IntPtr.Zero /*no owner*/ && GetWindowTextLength(h) > 0)) list.Add(h);
            return true;
        }, IntPtr.Zero);
        return list.ToArray();
    }

    public static bool Focus(IntPtr h)
    {
        if (IsIconic(h)) ShowWindow(h, 9); // SW_RESTORE
        IntPtr fg = GetForegroundWindow();
        uint dummy;
        uint fgThread = GetWindowThreadProcessId(fg, out dummy);
        uint me = GetCurrentThreadId();
        // Alt tap unlocks SetForegroundWindow restrictions
        try { Chord(new ushort[] { 0x12 }); } catch { }
        bool attached = fgThread != 0 && fgThread != me && AttachThreadInput(me, fgThread, true);
        BringWindowToTop(h);
        bool ok = SetForegroundWindow(h);
        if (attached) AttachThreadInput(me, fgThread, false);
        return ok || GetForegroundWindow() == h;
    }

    // ---------------- fallback input: hit-testing, integrity, window messages ----------------
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT p);
    [DllImport("user32.dll")] static extern IntPtr ChildWindowFromPointEx(IntPtr parent, POINT clientPt, uint flags);
    [DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr h, ref POINT p);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr h, uint flags);
    [DllImport("user32.dll")] public static extern bool IsWindowEnabled(IntPtr h);
    [DllImport("user32.dll")] public static extern bool GetClipCursor(out RECT r);
    [DllImport("user32.dll", EntryPoint = "GetClassLongPtrW")] static extern IntPtr GetClassLongPtr(IntPtr h, int index);
    [DllImport("user32.dll", SetLastError = true, EntryPoint = "PostMessageW")] static extern bool PostMsg(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr p, uint access, out IntPtr tok);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool GetTokenInformation(IntPtr tok, int cls, IntPtr buf, int len, out int ret);
    [DllImport("advapi32.dll")] static extern IntPtr GetSidSubAuthority(IntPtr sid, uint n);
    [DllImport("advapi32.dll")] static extern IntPtr GetSidSubAuthorityCount(IntPtr sid);

    // Window under a screen point, descending into disabled children too (WindowFromPoint stops at
    // their parent), so callers can tell "the control is disabled" from "it is someone else's window".
    public static IntPtr WindowAt(int x, int y)
    {
        POINT p; p.X = x; p.Y = y;
        IntPtr h = WindowFromPoint(p);
        for (int i = 0; h != IntPtr.Zero && i < 16; i++)
        {
            POINT c = p; ScreenToClient(h, ref c);
            IntPtr ch = ChildWindowFromPointEx(h, c, 0x1 | 0x4); // CWP_SKIPINVISIBLE | CWP_SKIPTRANSPARENT
            if (ch == IntPtr.Zero || ch == h) break;
            h = ch;
        }
        return h;
    }

    // Mandatory integrity RID of a process (0x2000 medium, 0x3000 high, 0x4000 system); pid 0 = this
    // process; -1 when it cannot be read. UIPI drops SendInput, posted messages and UIA calls from a
    // lower level to a higher one, silently for SendInput.
    public static int IntegrityOf(int pid)
    {
        IntPtr proc = pid == 0 ? GetCurrentProcess() : OpenProcess(0x1000 /*QUERY_LIMITED_INFORMATION*/, false, pid);
        if (proc == IntPtr.Zero) return -1;
        IntPtr tok = IntPtr.Zero, buf = IntPtr.Zero;
        try
        {
            if (!OpenProcessToken(proc, 0x8 /*TOKEN_QUERY*/, out tok)) return -1;
            int len; GetTokenInformation(tok, 25 /*TokenIntegrityLevel*/, IntPtr.Zero, 0, out len);
            if (len <= 0) return -1;
            buf = Marshal.AllocHGlobal(len);
            if (!GetTokenInformation(tok, 25, buf, len, out len)) return -1;
            IntPtr sid = Marshal.ReadIntPtr(buf);
            int n = Marshal.ReadByte(GetSidSubAuthorityCount(sid));
            return Marshal.ReadInt32(GetSidSubAuthority(sid, (uint)(n - 1)));
        }
        finally
        {
            if (buf != IntPtr.Zero) Marshal.FreeHGlobal(buf);
            if (tok != IntPtr.Zero) CloseHandle(tok);
            if (pid != 0) CloseHandle(proc);
        }
    }

    static IntPtr LParam(int x, int y) { return new IntPtr((int)((uint)(ushort)(short)x | ((uint)(ushort)(short)y << 16))); }

    static void Post(IntPtr h, uint msg, uint w, IntPtr l)
    {
        if (!PostMsg(h, msg, new IntPtr((long)w), l))
            throw new Exception("PostMessage(0x" + msg.ToString("X") + ") failed (Win32 error " + Marshal.GetLastWin32Error() + "; 5 = blocked by UIPI: the window belongs to a more elevated process).");
    }

    // button -> { down msg, MK_ flag, xbutton data }
    static uint[] ButtonMsg(string button)
    {
        switch ((button ?? "left").ToLowerInvariant())
        {
            case "right": return new uint[] { 0x204, 0x0002, 0 };
            case "middle": return new uint[] { 0x207, 0x0010, 0 };
            case "x1": return new uint[] { 0x20B, 0x0020, 1 };
            case "x2": return new uint[] { 0x20B, 0x0040, 2 };
            default: return new uint[] { 0x201, 0x0001, 0 };
        }
    }

    // MK_ flags for held modifier VKs (ctrl/shift); other modifiers have no MK_ flag.
    public static uint ModFlags(ushort[] vks)
    {
        uint f = 0;
        foreach (var v in vks) { if (v == 0x11 || v == 0xA2 || v == 0xA3) f |= 0x0008; if (v == 0x10 || v == 0xA0 || v == 0xA1) f |= 0x0004; }
        return f;
    }

    // Click by posting mouse messages straight to a window (screen coordinates). No cursor, no
    // SendInput: works when injected input is blocked or filtered, when the cursor is clipped, and on
    // windows that are covered. Does not work across UIPI (more elevated target).
    public static void MessageClick(IntPtr h, int sx, int sy, string button, int count, uint mods)
    {
        POINT c; c.X = sx; c.Y = sy; ScreenToClient(h, ref c);
        IntPtr lp = LParam(c.X, c.Y);
        uint[] b = ButtonMsg(button);
        uint xw = b[2] << 16;
        bool dbl = ((long)GetClassLongPtr(h, -26 /*GCL_STYLE*/) & 0x8 /*CS_DBLCLKS*/) != 0;
        Post(h, 0x200 /*WM_MOUSEMOVE*/, mods, lp);
        for (int i = 0; i < Math.Max(1, count); i++)
        {
            uint down = (i % 2 == 1 && dbl) ? b[0] + 2 : b[0]; // second press of a pair -> *BUTTONDBLCLK
            Post(h, down, xw | b[1] | mods, lp);
            System.Threading.Thread.Sleep(15);
            Post(h, b[0] + 1, xw | mods, lp);
            if (i < count - 1) System.Threading.Thread.Sleep(40);
        }
    }

    // BM_CLICK on a Button-class control: the documented programmatic click (BN_CLICKED to the parent).
    public static void ButtonClick(IntPtr h) { Post(h, 0x00F5 /*BM_CLICK*/, 0, IntPtr.Zero); }

    public static void MessageDrag(IntPtr h, int x1, int y1, int x2, int y2, string button, int steps, int durationMs, uint mods)
    {
        uint[] b = ButtonMsg(button); uint xw = b[2] << 16;
        POINT a; a.X = x1; a.Y = y1; ScreenToClient(h, ref a);
        POINT z; z.X = x2; z.Y = y2; ScreenToClient(h, ref z);
        steps = Math.Max(1, steps);
        Post(h, 0x200, mods, LParam(a.X, a.Y));
        Post(h, b[0], xw | b[1] | mods, LParam(a.X, a.Y));
        for (int i = 1; i <= steps; i++)
        {
            Post(h, 0x200, b[1] | mods, LParam(a.X + (z.X - a.X) * i / steps, a.Y + (z.Y - a.Y) * i / steps));
            if (durationMs > 0) System.Threading.Thread.Sleep(Math.Max(1, durationMs / steps));
        }
        Post(h, b[0] + 1, xw | mods, LParam(z.X, z.Y));
    }

    // WM_MOUSEWHEEL / WM_MOUSEHWHEEL carry screen coordinates.
    public static void MessageWheel(IntPtr h, int sx, int sy, int clicks, bool horizontal, uint mods)
    {
        uint w = ((uint)(ushort)(short)(clicks * 120) << 16) | mods;
        Post(h, horizontal ? 0x20Eu : 0x20Au, w, LParam(sx, sy));
    }

    // Hand a process's resident pages back to the OS (they fault back in on use). pid 0 = this process.
    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll", EntryPoint = "K32EmptyWorkingSet")] static extern bool EmptyWorkingSet(IntPtr h);
    public static bool TrimWorkingSet(int pid)
    {
        if (pid == 0) return EmptyWorkingSet(GetCurrentProcess());
        IntPtr h = OpenProcess(0x0100 | 0x0400, false, pid); // PROCESS_SET_QUOTA | PROCESS_QUERY_INFORMATION
        if (h == IntPtr.Zero) return false;
        try { return EmptyWorkingSet(h); } finally { CloseHandle(h); }
    }
}
