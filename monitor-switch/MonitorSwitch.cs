// Resident hotkey + watcher for one monitor shared by two PCs, over DDC/CI.
// Page Up switches the monitor's input instantly (toggle 17/18, or a fixed input). A watcher reads the input every
// second, so it also sees switches made from the other PC or the monitor's own buttons:
//   - input is not this PC's: windows on that monitor move to another screen, and it is parked at a corner of the desktop
//     (touching it at one point, so the cursor cannot cross) while another screen becomes primary.
//   - input is this PC's again: windows go back where they were and the usual layout returns.
// The monitor stays attached to Windows throughout: detaching it stops DDC/CI and leaves no signal for a PC switching back.
// Loaded in memory by monitor-switch.ps1 (Smart App Control blocks self-built unsigned .exe files).
// Args: [position: 1 = rightmost DDC monitor] [input Page Up always sets, 0 = toggle 17/18]
//       [this PC's input, e.g. 17; omit to learn it on the first press]. "status" prints the monitor's input and exits.
// The monitor found by position is remembered by hardware ID in monitor.txt; delete that file to pick again.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class MonitorSwitch
{
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
    [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct PM { public IntPtr h; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string d; }
    [StructLayout(LayoutKind.Sequential)] struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam, lParam; public uint time; public int x, y; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct MONITORINFOEX { public int cb; public RECT mon, work; public uint flags; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dev; }
    [StructLayout(LayoutKind.Sequential)] struct WINDOWPLACEMENT { public int length, flags, showCmd; public POINT min, max; public RECT normal; }
    // Display config structs (wingdi.h): path 72 bytes, mode 64 bytes. Source modes (type 1) hold the desktop position at 28/32.
    [StructLayout(LayoutKind.Sequential)] struct LUID { public uint lo; public int hi; }
    [StructLayout(LayoutKind.Sequential)] struct PATH
    {
        public LUID sAdapter; public uint sId, sModeIdx, sStatus;
        public LUID tAdapter; public uint tId, tModeIdx, tech, rot, scale, rateN, rateD, scan; public int tAvail; public uint tStatus;
        public uint flags;
    }
    [StructLayout(LayoutKind.Explicit, Size = 64)] struct MODE
    {
        [FieldOffset(0)] public uint type; [FieldOffset(4)] public uint id; [FieldOffset(8)] public LUID adapter;
        [FieldOffset(16)] public ulong u0; [FieldOffset(24)] public ulong u1; [FieldOffset(32)] public ulong u2;
        [FieldOffset(40)] public ulong u3; [FieldOffset(48)] public ulong u4; [FieldOffset(56)] public ulong u5;
        [FieldOffset(28)] public int x; [FieldOffset(32)] public int y;
    }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct TARGET_NAME
    {
        public uint type, size; public LUID adapter; public uint id, flags, tech; public ushort edidMaker, edidProduct; public uint connector;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string friendly; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string path;
    }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct SOURCE_NAME { public uint type, size; public LUID adapter; public uint id; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string gdi; }

    delegate bool EnumProc(IntPtr hMon, IntPtr hdc, ref RECT r, IntPtr p);
    delegate bool EnumWinProc(IntPtr h, IntPtr p);
    [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, EnumProc cb, IntPtr p);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool GetMonitorInfo(IntPtr h, ref MONITORINFOEX mi);
    [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr hWnd, int id, uint mods, uint vk);
    [DllImport("user32.dll")] static extern int GetMessage(out MSG m, IntPtr hWnd, uint min, uint max);
    [DllImport("user32.dll")] static extern int GetDisplayConfigBufferSizes(uint flags, out uint nPaths, out uint nModes);
    [DllImport("user32.dll")] static extern int QueryDisplayConfig(uint flags, ref uint nPaths, [Out] PATH[] paths, ref uint nModes, [Out] MODE[] modes, IntPtr topo);
    [DllImport("user32.dll")] static extern int SetDisplayConfig(uint nPaths, PATH[] paths, uint nModes, MODE[] modes, uint flags);
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(ref SOURCE_NAME req);
    [DllImport("user32.dll", EntryPoint = "DisplayConfigGetDeviceInfo")] static extern int DisplayConfigGetTargetName(ref TARGET_NAME req);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumWinProc cb, IntPtr p);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] static extern int GetWindowLong(IntPtr h, int i);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool GetWindowPlacement(IntPtr h, ref WINDOWPLACEMENT wp);
    [DllImport("user32.dll")] static extern bool SetWindowPlacement(IntPtr h, ref WINDOWPLACEMENT wp);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out int val, int size);
    [DllImport("dxva2.dll")] static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr h, out uint n);
    [DllImport("dxva2.dll", CharSet = CharSet.Unicode)] static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr h, uint n, [Out] PM[] a);
    [DllImport("dxva2.dll", CharSet = CharSet.Unicode)] static extern bool DestroyPhysicalMonitors(uint n, PM[] a);
    [DllImport("dxva2.dll")] static extern bool GetVCPFeatureAndVCPFeatureReply(IntPtr h, byte code, IntPtr t, out uint cur, out uint max);
    [DllImport("dxva2.dll")] static extern bool SetVCPFeature(IntPtr h, byte code, uint val);

    const uint MOD_NOREPEAT = 0x4000, VK_PRIOR = 0x21, WM_HOTKEY = 0x312;
    const uint QDC_ONLY_ACTIVE_PATHS = 2, IDX_INVALID = 0xFFFFFFFF;
    const uint SDC_USE_SUPPLIED = 0x20, SDC_APPLY = 0x80, SDC_SAVE = 0x200, SDC_ALLOW_CHANGES = 0x400;
    const int SW_SHOWNOACTIVATE = 4, SW_SHOWMINNOACTIVE = 7, SW_SHOWNA = 8;
    const int WPF_RESTORETOMAXIMIZED = 2, WPF_ASYNCWINDOWPLACEMENT = 4;
    const uint SWP_NOZORDER = 0x4, SWP_NOACTIVATE = 0x10, SWP_ASYNCWINDOWPOS = 0x4000;

    static readonly string Dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "monitor-switch");
    static readonly string OursFile = Path.Combine(Dir, "ours.txt");       // this PC's input
    static readonly string MonitorFile = Path.Combine(Dir, "monitor.txt"); // hardware ID of the shared monitor, chosen once
    static readonly string LayoutFile = Path.Combine(Dir, "layout.txt"); // usual display positions, kept while the monitor is parked
    static readonly string PrimaryFile = Path.Combine(Dir, "primary.txt"); // per set of screens: the primary while parked

    static int position = 1; static uint fixedInput, ours;
    static string targetDev;                 // GDI name of the shared monitor, e.g. \\.\DISPLAY2
    static int presses; static readonly AutoResetEvent wake = new AutoResetEvent(false);
    static bool away;   // away: the monitor shows the other PC
    static readonly Dictionary<IntPtr, WINDOWPLACEMENT> moved = new Dictionary<IntPtr, WINDOWPLACEMENT>();

    public static int Main(string[] args)
    {
        bool status = args.Length > 0 && args[0] == "status";
        if (!status)
        {
            if (args.Length > 0) position = int.Parse(args[0]);
            if (args.Length > 1) fixedInput = uint.Parse(args[1]);
            if (args.Length > 2 && uint.Parse(args[2]) != 0) SetOurs(uint.Parse(args[2]));
        }
        try { uint.TryParse(File.ReadAllText(OursFile).Trim(), out ours); } catch { }
        if (status)
        {
            uint input = 0;
            bool ok = UseTarget(delegate (Mon m, uint cur) { input = cur; });
            Console.WriteLine(ok ? targetDev + " input " + input + ", this PC " + ours + ", parked: " + File.Exists(LayoutFile) : "no DDC/CI monitor");
            return 0;
        }
        // Caught directly (not via Logi Options+, which lags after Easy-Switch); fails if another copy owns it.
        if (!RegisterHotKey(IntPtr.Zero, 1, MOD_NOREPEAT, VK_PRIOR)) { Log("Page Up already registered by another program"); return 1; }
        Log("started, position " + position + (fixedInput != 0 ? ", fixed input " + fixedInput : "") + ", this PC " + ours);
        // All DDC/CI and window work runs on the watcher thread; this one only catches the hotkey, so it never lags.
        var t = new Thread(Watch); t.IsBackground = true; t.Start();
        MSG msg;
        while (GetMessage(out msg, IntPtr.Zero, 0, 0) > 0)
            if (msg.message == WM_HOTKEY) { Interlocked.Increment(ref presses); wake.Set(); }
        return 0;
    }

    static void SetOurs(uint v) { ours = v; Directory.CreateDirectory(Dir); File.WriteAllText(OursFile, v.ToString()); }

    static void Watch()
    {
        try { SetThreadDpiAwarenessContext(new IntPtr(-4)); } catch { } // per-monitor v2: real pixel coordinates
        away = File.Exists(LayoutFile); // an earlier run stopped while away: the first read undoes it
        int tick = 0;
        while (true)
        {
            bool pressed = wake.WaitOne(250) && Interlocked.Exchange(ref presses, 0) > 0;
            try
            {
                if (pressed) Press();
                else if (tick % 4 == 0) Poll();
                if (away && tick % 4 == 2) Sweep(); // windows that open on the monitor while away
            }
            catch (Exception e) { Log(e.ToString()); }
            tick++;
        }
    }

    // ---- DDC/CI ----

    struct Mon { public IntPtr h; public string dev; public int left; }
    delegate void TargetAction(Mon m, uint cur);

    // Finds the shared monitor (cached by name; else the position-th monitor answering DDC/CI, rightmost first),
    // reads its input and runs act. Monitor handles are released every call (long-running process).
    static bool UseTarget(TargetAction act)
    {
        var owned = new List<PM[]>();
        var mons = new List<Mon>();
        try
        {
            EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr hm, IntPtr hdc, ref RECT r, IntPtr p) =>
            {
                var mi = new MONITORINFOEX { cb = Marshal.SizeOf(typeof(MONITORINFOEX)) };
                GetMonitorInfo(hm, ref mi);
                uint n;
                GetNumberOfPhysicalMonitorsFromHMONITOR(hm, out n);
                var arr = new PM[n];
                GetPhysicalMonitorsFromHMONITOR(hm, n, arr);
                owned.Add(arr);
                foreach (var m in arr) mons.Add(new Mon { h = m.h, dev = mi.dev, left = r.L });
                return true;
            }, IntPtr.Zero);
            mons.Sort((a, b) => b.left.CompareTo(a.left));
            uint cur, max;
            if (targetDev != null)
                foreach (var m in mons)
                    if (m.dev == targetDev && GetVCPFeatureAndVCPFeatureReply(m.h, 0x60, IntPtr.Zero, out cur, out max)) { act(m, cur & 0xFF); return true; }
            targetDev = null;
            // Known monitor: found by its hardware ID wherever it sits. Never fall back to position (it may be parked
            // at the far left, and "rightmost" would then be some other monitor).
            string saved = File.Exists(MonitorFile) ? File.ReadAllText(MonitorFile).Trim() : null;
            if (!string.IsNullOrEmpty(saved))
            {
                string dev;
                if (!MonitorIds().TryGetValue(saved, out dev)) return false;
                foreach (var m in mons)
                    if (m.dev == dev && GetVCPFeatureAndVCPFeatureReply(m.h, 0x60, IntPtr.Zero, out cur, out max)) { targetDev = dev; act(m, cur & 0xFF); return true; }
                return false;
            }
            int seen = 0;
            foreach (var m in mons)
            {
                if (!GetVCPFeatureAndVCPFeatureReply(m.h, 0x60, IntPtr.Zero, out cur, out max)) continue; // no DDC/CI (laptop panel)
                if (++seen < position) continue;
                targetDev = m.dev;
                foreach (var kv in MonitorIds())
                    if (kv.Value == m.dev) { Directory.CreateDirectory(Dir); File.WriteAllText(MonitorFile, kv.Key); Log("shared monitor: " + kv.Key); }
                act(m, cur & 0xFF);
                return true;
            }
            return false;
        }
        finally { foreach (var arr in owned) DestroyPhysicalMonitors((uint)arr.Length, arr); }
    }

    static void Press()
    {
        var sw = Stopwatch.StartNew();
        uint from = 0, to = 0; bool ok = false;
        if (!UseTarget(delegate (Mon m, uint cur)
        {
            if (ours == 0) SetOurs(cur); // first press ever: the monitor is showing this PC
            from = cur; to = fixedInput != 0 ? fixedInput : (cur == 17 ? 18u : 17u);
            ok = SetVCPFeature(m.h, 0x60, to);
        })) { Log("press: no DDC/CI monitor at position " + position); return; }
        Log("press: input " + from + " -> " + to + (ok ? "" : " (DDC set failed)") + " in " + sw.ElapsedMilliseconds + " ms");
        if (ok) Apply(to != ours);
    }

    static void Poll()
    {
        uint input = 0;
        if (!UseTarget(delegate (Mon m, uint cur) { input = cur; }) || ours == 0) return;
        // Only known inputs count (odd values can show up in standby); one read decides.
        if (input != 17 && input != 18 && input != fixedInput && input != ours) return;
        bool isAway = input != ours;
        if (isAway == away) return;
        Log("input is now " + input + (isAway ? " (other PC)" : " (this PC)"));
        Apply(isAway);
    }

    static void Apply(bool goAway)
    {
        if (goAway == away) return;
        var sw = Stopwatch.StartNew();
        away = goAway;
        if (goAway) Hide(); else Show();
        Log((goAway ? "hid monitor" : "restored monitor") + " in " + sw.ElapsedMilliseconds + " ms");
    }

    // ---- desktop ----

    struct Disp { public string dev; public RECT mon, work; }

    static List<Disp> Displays()
    {
        var ds = new List<Disp>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr hm, IntPtr hdc, ref RECT r, IntPtr p) =>
        {
            var mi = new MONITORINFOEX { cb = Marshal.SizeOf(typeof(MONITORINFOEX)) };
            if (GetMonitorInfo(hm, ref mi)) ds.Add(new Disp { dev = mi.dev, mon = mi.mon, work = mi.work });
            return true;
        }, IntPtr.Zero);
        return ds;
    }

    // h = the shared monitor, off = workspace origin (primary work area), t = where windows and the primary go while
    // parked: the current primary if it isn't the monitor, else the screen remembered for this set of screens, else the largest.
    static bool Layout(out Disp h, out Disp t, out POINT off, out List<Disp> ds)
    {
        ds = Displays(); h = new Disp(); t = new Disp(); off = new POINT();
        bool hasH = false, hasT = false, primIsH = false; long best = -1;
        foreach (var d in ds)
        {
            bool prim = d.mon.L == 0 && d.mon.T == 0;
            if (prim) { off.X = d.work.L; off.Y = d.work.T; }
            if (d.dev == targetDev) { h = d; hasH = true; primIsH = prim; continue; }
            long area = (long)(d.mon.R - d.mon.L) * (d.mon.B - d.mon.T);
            if (prim) best = long.MaxValue; // the current primary wins
            else if (area <= best) continue;
            else best = area;
            t = d; hasT = true;
        }
        if (hasH && primIsH)
        {
            string pref = RememberedPrimary();
            foreach (var d in ds) if (d.dev == pref && d.dev != targetDev) t = d;
        }
        return hasH && hasT;
    }

    // Which screen was primary while parked, per set of screens (sorted hardware IDs), in PrimaryFile.
    static string ScreensKey(Dictionary<string, string> ids)
    {
        var k = new List<string>(ids.Keys); k.Sort(StringComparer.Ordinal);
        return string.Join("|", k.ToArray());
    }

    static string RememberedPrimary()
    {
        if (!File.Exists(PrimaryFile)) return null;
        var ids = MonitorIds(); string key = ScreensKey(ids) + "\t", dev;
        foreach (var line in File.ReadAllLines(PrimaryFile))
            if (line.StartsWith(key, StringComparison.Ordinal) && ids.TryGetValue(line.Substring(key.Length), out dev)) return dev;
        return null;
    }

    static void RememberPrimary(string dev)
    {
        var ids = MonitorIds(); string id = null;
        foreach (var kv in ids) if (kv.Value == dev) id = kv.Key;
        if (id == null) return;
        string key = ScreensKey(ids) + "\t";
        var lines = new List<string>();
        if (File.Exists(PrimaryFile)) foreach (var l in File.ReadAllLines(PrimaryFile)) if (!l.StartsWith(key, StringComparison.Ordinal)) lines.Add(l);
        lines.Add(key + id);
        Directory.CreateDirectory(Dir); File.WriteAllLines(PrimaryFile, lines.ToArray());
    }

    static void Hide()
    {
        Disp h, t; POINT off; List<Disp> ds;
        if (!Layout(out h, out t, out off, out ds)) { Log("hide: no other screen"); return; }
        if (Park(h.dev, t.dev)) Thread.Sleep(300); // let the new layout settle before measuring windows
        Sweep();
    }

    static void Show()
    {
        // Windows first, while the layout still matches the coordinates they were saved in; then the primary.
        Disp h, t; POINT off; List<Disp> ds;
        if (Layout(out h, out t, out off, out ds))
        {
            int n = 0;
            foreach (var w in TopWindows())
            {
                WINDOWPLACEMENT orig;
                if (!moved.TryGetValue(w, out orig) || !Inside(t.mon, WindowCenter(w, off))) continue; // left alone if the user moved it
                Place(w, orig, orig.normal, h);
                n++;
            }
            if (n > 0) Log("moved " + n + " window(s) back");
            if (File.Exists(LayoutFile)) RememberPrimary(t.dev); // keeps a primary the user picked while parked
        }
        moved.Clear();
        if (File.Exists(LayoutFile))
        {
            var usual = new Dictionary<string, POINT>();
            foreach (var line in File.ReadAllLines(LayoutFile))
            {
                var f = line.Split(' ');
                if (f.Length == 3) usual[f[0]] = new POINT { X = int.Parse(f[1]), Y = int.Parse(f[2]) };
            }
            if (SetPositions(usual)) Log("layout restored");
            File.Delete(LayoutFile);
        }
    }

    // Moves every window on the shared monitor to the other screen, remembering where it was.
    static void Sweep()
    {
        Disp h, t; POINT off; List<Disp> ds;
        if (!Layout(out h, out t, out off, out ds)) return;
        int n = 0;
        foreach (var w in TopWindows())
        {
            if (!Inside(h.mon, WindowCenter(w, off))) continue;
            var wp = Placement(w);
            if (!moved.ContainsKey(w)) moved[w] = wp;
            var r = Fit(Shift(wp.normal, off.X, off.Y), h.work, t.work);
            Place(w, wp, Shift(r, -off.X, -off.Y), t);
            n++;
        }
        if (n > 0) Log("moved " + n + " window(s) off the monitor");
    }

    // Sets a window's restore rectangle without activating it; a maximized window is re-maximized on dest.
    static void Place(IntPtr w, WINDOWPLACEMENT wp, RECT normal, Disp dest)
    {
        bool iconic = IsIconic(w), max = !iconic && IsZoomed(w);
        var np = wp;
        np.length = Marshal.SizeOf(typeof(WINDOWPLACEMENT));
        np.normal = normal;
        np.flags = (wp.flags & WPF_RESTORETOMAXIMIZED) | WPF_ASYNCWINDOWPLACEMENT;
        np.showCmd = iconic ? SW_SHOWMINNOACTIVE : max ? SW_SHOWNA : SW_SHOWNOACTIVATE;
        SetWindowPlacement(w, ref np);
        if (max) SetWindowPos(w, IntPtr.Zero, dest.work.L, dest.work.T, dest.work.R - dest.work.L, dest.work.B - dest.work.T, SWP_NOZORDER | SWP_NOACTIVATE | SWP_ASYNCWINDOWPOS);
    }

    static WINDOWPLACEMENT Placement(IntPtr w)
    {
        var wp = new WINDOWPLACEMENT { length = Marshal.SizeOf(typeof(WINDOWPLACEMENT)) };
        GetWindowPlacement(w, ref wp);
        return wp;
    }

    // Minimized windows count by their restore rectangle (workspace coordinates, hence off).
    static POINT WindowCenter(IntPtr w, POINT off)
    {
        RECT r;
        if (IsIconic(w)) r = Shift(Placement(w).normal, off.X, off.Y); else GetWindowRect(w, out r);
        return new POINT { X = (r.L + r.R) / 2, Y = (r.T + r.B) / 2 };
    }

    // Visible, unowned app windows (no tool windows, cloaked UWP shells, desktop or taskbars).
    static List<IntPtr> TopWindows()
    {
        var list = new List<IntPtr>();
        var cls = new StringBuilder(64);
        EnumWindows((h, p) =>
        {
            if (!IsWindowVisible(h) || GetWindow(h, 4) != IntPtr.Zero || (GetWindowLong(h, -20) & 0x80) != 0) return true;
            int cloaked;
            if (DwmGetWindowAttribute(h, 14, out cloaked, 4) == 0 && cloaked != 0) return true;
            cls.Length = 0; GetClassName(h, cls, 64);
            string c = cls.ToString();
            if (c == "Progman" || c == "WorkerW" || c == "Shell_TrayWnd" || c == "Shell_SecondaryTrayWnd") return true;
            list.Add(h);
            return true;
        }, IntPtr.Zero);
        return list;
    }

    // Parks the shared monitor: toScreen becomes primary (0,0) and the monitor moves to the top-left corner of the
    // rest of the desktop, touching it at one point only, so the cursor has no edge to cross. Usual positions go to LayoutFile.
    static bool Park(string monitor, string toScreen)
    {
        var cur = Positions();
        if (!cur.ContainsKey(monitor) || !cur.ContainsKey(toScreen)) { Log("park: display not found"); return false; }
        if (!File.Exists(LayoutFile))
        {
            var sb = new StringBuilder();
            foreach (var kv in cur) sb.AppendLine(kv.Key + " " + kv.Value.L + " " + kv.Value.T);
            Directory.CreateDirectory(Dir); File.WriteAllText(LayoutFile, sb.ToString());
        }
        int dx = cur[toScreen].L, dy = cur[toScreen].T, minX = int.MaxValue, minY = int.MaxValue;
        var want = new Dictionary<string, POINT>();
        foreach (var kv in cur)
        {
            if (kv.Key == monitor) continue;
            var p = new POINT { X = kv.Value.L - dx, Y = kv.Value.T - dy };
            want[kv.Key] = p; minX = Math.Min(minX, p.X); minY = Math.Min(minY, p.Y);
        }
        var m = cur[monitor];
        want[monitor] = new POINT { X = minX - (m.R - m.L), Y = minY - (m.B - m.T) };
        bool ok = SetPositions(want);
        Log(ok ? "parked " + monitor : "park failed");
        return ok;
    }

    // Desktop rectangle of each active display, by GDI name.
    static Dictionary<string, RECT> Positions()
    {
        var r = new Dictionary<string, RECT>();
        PATH[] paths; MODE[] modes;
        if (!Query(out paths, out modes)) return r;
        for (int i = 0; i < paths.Length; i++)
        {
            uint si = paths[i].sModeIdx;
            if (si == IDX_INVALID || si >= modes.Length) continue;
            var m = modes[si];
            int w = (int)(m.u0 & 0xFFFFFFFF), h = (int)(m.u0 >> 32); // source mode: width, height
            r[SourceName(paths[i])] = new RECT { L = m.x, T = m.y, R = m.x + w, B = m.y + h };
        }
        return r;
    }

    // Moves displays (positions only: no mode change, nothing detached). Saved to Windows' display database,
    // otherwise Windows re-applies the old layout when the monitor changes input.
    static bool SetPositions(Dictionary<string, POINT> want)
    {
        PATH[] paths; MODE[] modes;
        if (!Query(out paths, out modes)) return false;
        for (int i = 0; i < paths.Length; i++)
        {
            uint si = paths[i].sModeIdx; POINT p;
            if (si == IDX_INVALID || si >= modes.Length || !want.TryGetValue(SourceName(paths[i]), out p)) continue;
            modes[si].x = p.X; modes[si].y = p.Y;
        }
        int rc = SetDisplayConfig((uint)paths.Length, paths, (uint)modes.Length, modes, SDC_APPLY | SDC_USE_SUPPLIED | SDC_ALLOW_CHANGES | SDC_SAVE);
        if (rc != 0) Log("layout change failed: " + rc);
        return rc == 0;
    }

    static bool Query(out PATH[] paths, out MODE[] modes)
    {
        uint np, nm; paths = null; modes = null;
        if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, out np, out nm) != 0) return false;
        paths = new PATH[np]; modes = new MODE[nm];
        if (QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, ref np, paths, ref nm, modes, IntPtr.Zero) != 0) return false;
        Array.Resize(ref paths, (int)np); Array.Resize(ref modes, (int)nm);
        return true;
    }

    // Active displays: monitor hardware ID (device path, stable per monitor and port) -> GDI name.
    static Dictionary<string, string> MonitorIds()
    {
        var r = new Dictionary<string, string>();
        PATH[] paths; MODE[] modes;
        if (!Query(out paths, out modes)) return r;
        foreach (var p in paths)
        {
            var req = new TARGET_NAME { type = 2, size = (uint)Marshal.SizeOf(typeof(TARGET_NAME)), adapter = p.tAdapter, id = p.tId };
            if (DisplayConfigGetTargetName(ref req) == 0 && !string.IsNullOrEmpty(req.path)) r[req.path] = SourceName(p);
        }
        return r;
    }

    static string SourceName(PATH p)
    {
        var req = new SOURCE_NAME { type = 1, size = (uint)Marshal.SizeOf(typeof(SOURCE_NAME)), adapter = p.sAdapter, id = p.sId };
        return DisplayConfigGetDeviceInfo(ref req) == 0 ? req.gdi : "";
    }

    static RECT Shift(RECT r, int dx, int dy) { return new RECT { L = r.L + dx, T = r.T + dy, R = r.R + dx, B = r.B + dy }; }
    static bool Inside(RECT r, POINT p) { return p.X >= r.L && p.X < r.R && p.Y >= r.T && p.Y < r.B; }
    static bool Same(RECT a, RECT b) { return a.L == b.L && a.T == b.T && a.R == b.R && a.B == b.B; }

    // Same offset within the work area, clamped so it fits the destination.
    static RECT Fit(RECT r, RECT from, RECT to)
    {
        int w = Math.Min(r.R - r.L, to.R - to.L), h = Math.Min(r.B - r.T, to.B - to.T);
        int x = Math.Max(to.L, Math.Min(to.L + (r.L - from.L), to.R - w));
        int y = Math.Max(to.T, Math.Min(to.T + (r.T - from.T), to.B - h));
        return new RECT { L = x, T = y, R = x + w, B = y + h };
    }

    static void Log(string s)
    {
        try
        {
            Directory.CreateDirectory(Dir);
            string log = Path.Combine(Dir, "monitor-switch.log");
            var fi = new FileInfo(log);
            if (fi.Exists && fi.Length > 1000000) { File.Copy(log, log + ".old", true); File.Delete(log); } // past 1 MB: keep one older log
            File.AppendAllText(log, DateTime.Now.ToString("s") + " " + s + Environment.NewLine);
        }
        catch { }
    }
}
