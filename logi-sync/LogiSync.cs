// version: 3
// Keeps a Logitech BLE mouse and keyboard on the same computer.
// Whichever device leaves this computer right after use, the other is sent to the same computer (matched by host name).
// The M585 Easy-Switch button can't be diverted (switches anyway), so departures are detected instead.
// C# 5 only: Windows PowerShell 5.1 Add-Type compiles this.
using System;
using System.IO;
using System.Text;
using System.Threading;
using System.Collections.Generic;
using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class LsNative {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern SafeFileHandle CreateFile(string n, uint a, uint s, IntPtr sa, uint c, uint f, IntPtr t);
    [DllImport("hid.dll")] public static extern bool HidD_GetPreparsedData(SafeFileHandle h, out IntPtr p);
    [DllImport("hid.dll")] public static extern bool HidD_FreePreparsedData(IntPtr p);
    [DllImport("hid.dll")] public static extern int HidP_GetCaps(IntPtr p, out Caps c);
    [StructLayout(LayoutKind.Sequential)]
    public struct Caps {
        public ushort Usage, UsagePage, In, Out, Feat;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 17)] public ushort[] R;
        public ushort a, b, c, d, e, f, g, h, i, j;
    }
    [StructLayout(LayoutKind.Sequential)] public struct DevPropKey { public Guid fmtid; public uint pid; }
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)] public static extern int CM_Locate_DevNodeW(out uint inst, string id, uint flags);
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)] public static extern int CM_Get_DevNode_PropertyW(uint inst, ref DevPropKey key, out uint type, byte[] buf, ref uint size, uint flags);
    [StructLayout(LayoutKind.Sequential)] public struct LastInput { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] public static extern bool GetLastInputInfo(ref LastInput li);
    [StructLayout(LayoutKind.Sequential)] public struct Pt { public int X, Y; }
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out Pt p);
}

// Per-device "last used" times via Raw Input (no keystroke contents, no hooks): tells keyboard use from
// clicks, and the M585 from the touchpad. Needs a hidden message-only window with its own message loop.
public static class LsRaw {
    public static long LastKey, LastMouse; // UTC ticks
    public static bool Ok;
    public static string Error = "";
    static string kbPid, mPid;
    static bool started;
    static readonly ManualResetEvent ready = new ManualResetEvent(false);
    static readonly Dictionary<IntPtr, int> kinds = new Dictionary<IntPtr, int>(); // 0 other, 1 keyboard, 2 mouse
    delegate IntPtr WndProc(IntPtr h, uint msg, IntPtr w, IntPtr l);
    static WndProc proc; // field keeps the callback alive

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct WndClassEx { public uint cbSize, style; public IntPtr lpfnWndProc; public int cbClsExtra, cbWndExtra; public IntPtr hInstance, hIcon, hCursor, hbrBackground; public string lpszMenuName, lpszClassName; public IntPtr hIconSm; }
    [StructLayout(LayoutKind.Sequential)] struct RawDev { public ushort UsagePage, Usage; public uint Flags; public IntPtr Target; }
    [StructLayout(LayoutKind.Sequential)] struct RawHeader { public uint Type, Size; public IntPtr Device, wParam; }
    [StructLayout(LayoutKind.Sequential)] struct Msg { public IntPtr h; public uint msg; public IntPtr w, l; public uint time; public int x, y; }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern ushort RegisterClassExW(ref WndClassEx wc);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateWindowExW(uint ex, string cls, string name, uint style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr inst, IntPtr param);
    [DllImport("user32.dll")] static extern IntPtr DefWindowProcW(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern int GetMessageW(out Msg m, IntPtr h, uint min, uint max);
    [DllImport("user32.dll")] static extern IntPtr DispatchMessageW(ref Msg m);
    [DllImport("user32.dll", SetLastError = true)] static extern bool RegisterRawInputDevices(RawDev[] devs, uint n, uint size);
    [DllImport("user32.dll")] static extern uint GetRawInputData(IntPtr raw, uint cmd, out RawHeader data, ref uint size, uint headerSize);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern uint GetRawInputDeviceInfoW(IntPtr dev, uint cmd, IntPtr data, ref uint size);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandleW(string name);

    // pids like "pid&b366": matched against raw input device names.
    public static void Start(string keyboardPid, string mousePid) {
        if (started) return;
        started = true; kbPid = keyboardPid; mPid = mousePid;
        var t = new Thread(Loop); t.IsBackground = true; t.Start();
        ready.WaitOne(3000);
    }

    static void Loop() {
        try {
            proc = Wnd;
            var wc = new WndClassEx();
            wc.cbSize = (uint)Marshal.SizeOf(typeof(WndClassEx));
            wc.lpfnWndProc = Marshal.GetFunctionPointerForDelegate(proc);
            wc.hInstance = GetModuleHandleW(null);
            wc.lpszClassName = "LogiSyncRawInput";
            if (RegisterClassExW(ref wc) == 0) throw new Exception("RegisterClassEx failed");
            IntPtr hwnd = CreateWindowExW(0, wc.lpszClassName, "", 0, 0, 0, 0, 0, new IntPtr(-3), IntPtr.Zero, wc.hInstance, IntPtr.Zero); // HWND_MESSAGE
            if (hwnd == IntPtr.Zero) throw new Exception("CreateWindowEx failed");
            var devs = new RawDev[] {
                new RawDev { UsagePage = 1, Usage = 6, Flags = 0x100, Target = hwnd }, // keyboard, RIDEV_INPUTSINK
                new RawDev { UsagePage = 1, Usage = 2, Flags = 0x100, Target = hwnd }  // mouse
            };
            if (!RegisterRawInputDevices(devs, 2, (uint)Marshal.SizeOf(typeof(RawDev)))) throw new Exception("RegisterRawInputDevices err " + Marshal.GetLastWin32Error());
            Ok = true; ready.Set();
            Msg m;
            while (GetMessageW(out m, IntPtr.Zero, 0, 0) > 0) DispatchMessageW(ref m);
        } catch (Exception e) { Error = e.Message; }
        Ok = false; ready.Set();
    }

    static IntPtr Wnd(IntPtr h, uint msg, IntPtr w, IntPtr l) {
        if (msg == 0x00FF) { // WM_INPUT
            uint hs = (uint)Marshal.SizeOf(typeof(RawHeader)), size = hs; RawHeader hdr;
            if (GetRawInputData(l, 0x10000005, out hdr, ref size, hs) != uint.MaxValue) { // RID_HEADER
                int k = Kind(hdr.Device);
                if (k == 1) Interlocked.Exchange(ref LastKey, DateTime.UtcNow.Ticks);
                else if (k == 2) Interlocked.Exchange(ref LastMouse, DateTime.UtcNow.Ticks);
            }
        }
        return DefWindowProcW(h, msg, w, l);
    }

    static int Kind(IntPtr dev) {
        if (dev == IntPtr.Zero) return 0; // injected input
        int k;
        if (kinds.TryGetValue(dev, out k)) return k;
        uint size = 0; string name = "";
        GetRawInputDeviceInfoW(dev, 0x20000007, IntPtr.Zero, ref size); // RIDI_DEVICENAME
        if (size > 0) {
            IntPtr buf = Marshal.AllocHGlobal((int)size * 2);
            try { if (GetRawInputDeviceInfoW(dev, 0x20000007, buf, ref size) != uint.MaxValue) name = (Marshal.PtrToStringUni(buf) ?? "").ToLowerInvariant(); }
            finally { Marshal.FreeHGlobal(buf); }
        }
        k = name.Contains(kbPid) ? 1 : name.Contains(mPid) ? 2 : 0;
        if (kinds.Count > 200) kinds.Clear(); // handles change on reconnect
        kinds[dev] = k;
        return k;
    }

    public static double KeyAge() { return (DateTime.UtcNow.Ticks - Interlocked.Read(ref LastKey)) / (double)TimeSpan.TicksPerSecond; }
    public static double MouseAge() { return (DateTime.UtcNow.Ticks - Interlocked.Read(ref LastMouse)) / (double)TimeSpan.TicksPerSecond; }
}

public class LsDev {
    public string Label, HidId, BtId;
    public byte ChIdx, InfoIdx;
    public string[] Hosts = new string[0]; // null = unpaired channel
    public int Cur = -1;
    public bool Ready, Here; // Ready = host names loaded (once); Here = connected to this computer now
    FileStream fs;
    BlockingCollection<byte[]> replies;

    public static string HidPath(string id) { return @"\\?\" + id.Replace('\\', '#') + "#{4d1e55b2-f16f-11cf-88cb-001111000030}"; }

    // True when this HID collection is the HID++ long-report channel (vendor page FF43, usage 0202).
    public static bool IsHidpp(string id) {
        var h = LsNative.CreateFile(HidPath(id), 0, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
        if (h.IsInvalid) return false;
        try {
            IntPtr p;
            if (!LsNative.HidD_GetPreparsedData(h, out p)) return false;
            LsNative.Caps c; LsNative.HidP_GetCaps(p, out c); LsNative.HidD_FreePreparsedData(p);
            return c.UsagePage == 0xFF43 && c.Usage == 0x0202 && c.Out >= 20;
        } finally { h.Close(); }
    }

    // 1 connected here, 0 paired but elsewhere, -1 pairing gone (re-paired/removed).
    public static int State(string btId) {
        uint inst;
        if (LsNative.CM_Locate_DevNodeW(out inst, btId, 0) != 0) return -1;
        var key = new LsNative.DevPropKey { fmtid = new Guid("83da6326-97a6-4088-9453-a1923f573b29"), pid = 15 };
        uint type; uint size = 1; var buf = new byte[1];
        return LsNative.CM_Get_DevNode_PropertyW(inst, ref key, out type, buf, ref size, 0) == 0 && buf[0] != 0 ? 1 : 0;
    }

    public string Pid() { int i = HidId.ToUpperInvariant().IndexOf("PID&"); return HidId.Substring(i, 8).ToLowerInvariant(); }

    public void Open() {
        Close();
        var h = LsNative.CreateFile(HidPath(HidId), 0xC0000000, 3, IntPtr.Zero, 3, 0x40000000, IntPtr.Zero);
        if (h.IsInvalid) throw new Exception("open failed, err " + Marshal.GetLastWin32Error());
        fs = new FileStream(h, FileAccess.ReadWrite, 64, true);
        replies = new BlockingCollection<byte[]>();
        var s = fs; var q = replies;
        var t = new Thread(() => {
            var b = new byte[64];
            try {
                while (true) {
                    int n = s.Read(b, 0, 64);
                    if (n < 4) continue;
                    var c = new byte[20]; Array.Copy(b, c, Math.Min(n, 20));
                    if (c[2] == 0xFF || (c[3] & 0x0F) != 0) q.Add(c); // skip device notifications
                }
            } catch { }
        });
        t.IsBackground = true; t.Start();
    }

    public void Close() {
        if (fs != null) { try { fs.Close(); } catch { } fs = null; }
    }

    byte[] Req(byte feat, int fn, byte[] p, bool wait) {
        var r = new byte[20]; r[0] = 0x11; r[1] = 0xFF; r[2] = feat; r[3] = (byte)((fn << 4) | 0x0A);
        if (p != null) Array.Copy(p, 0, r, 4, Math.Min(p.Length, 16));
        byte[] junk; while (replies.TryTake(out junk)) { }
        fs.Write(r, 0, 20); fs.Flush();
        if (!wait) return null;
        var end = DateTime.UtcNow.AddMilliseconds(1500);
        while (true) {
            int left = (int)(end - DateTime.UtcNow).TotalMilliseconds;
            byte[] b;
            if (left <= 0 || !replies.TryTake(out b, left)) throw new Exception(Label + ": no reply feat " + feat + " fn " + fn);
            if (b[2] == feat && b[3] == r[3]) return b;
            if (b[2] == 0xFF && b[3] == feat && b[4] == r[3]) throw new Exception(Label + ": error " + b[5] + " feat " + feat + " fn " + fn);
        }
    }

    byte Feature(int id) { return Req(0, 0, new byte[] { (byte)(id >> 8), (byte)id }, true)[4]; }

    public void Init() {
        Open();
        ChIdx = Feature(0x1814); InfoIdx = Feature(0x1815);
        if (ChIdx == 0 || InfoIdx == 0) throw new Exception(Label + ": no Easy-Switch support");
        var hi = Req(ChIdx, 0, null, true);
        int count = hi[4]; Cur = hi[5];
        Hosts = new string[count];
        for (int h = 0; h < count; h++) {
            var r = Req(InfoIdx, 1, new byte[] { (byte)h }, true);
            if (r[5] == 0) continue;
            int len = r[8]; var sb = new StringBuilder();
            for (int off = 0; off < len; off += 14) {
                var nm = Req(InfoIdx, 3, new byte[] { (byte)h, (byte)off }, true);
                sb.Append(Encoding.UTF8.GetString(nm, 6, Math.Min(14, len - off)));
            }
            Hosts[h] = sb.ToString().TrimEnd('\0');
        }
        Close();
        Ready = true;
    }

    // Open only for the command: no traffic while the device is reconnecting.
    public void SwitchTo(int ch) {
        Open();
        try { Req(ChIdx, 1, new byte[] { (byte)ch }, false); } finally { Close(); }
    }

    public int Find(string name) {
        for (int i = 0; i < Hosts.Length; i++) if (Hosts[i] != null && string.Equals(Hosts[i], name, StringComparison.OrdinalIgnoreCase)) return i;
        return -1;
    }

    public string Describe() {
        var parts = new List<string>();
        for (int i = 0; i < Hosts.Length; i++) parts.Add((i + 1) + "=" + (Hosts[i] ?? "-") + (i == Cur ? "*" : ""));
        return Label + " [" + string.Join(", ", parts.ToArray()) + "]";
    }
}

public static class LogiSync {
    static string logPath;

    public static void Log(string msg) {
        try {
            var fi = new FileInfo(logPath);
            if (fi.Exists && fi.Length > 1000000) File.Delete(logPath);
            File.AppendAllText(logPath, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff") + " " + msg + Environment.NewLine);
        } catch { }
    }


    static bool TryInit(LsDev d) {
        try { d.Init(); Log("ready " + d.Describe()); return true; }
        catch (Exception e) { d.Close(); Log("init failed " + d.Label + ": " + e.Message); return false; }
    }

    static void Send(LsDev d, int ch) {
        try { d.SwitchTo(ch); Log(" " + d.Label + " -> " + (ch + 1) + " " + d.Hosts[ch]); }
        catch (Exception ex) { Log(" switch failed: " + ex.Message); }
    }

    // gone just left this computer; if it was in use, send other to the same computer. Returns other's channel or -1.
    static int Follow(LsDev gone, LsDev other, bool recentUse) {
        if (!other.Ready || !other.Here) { Log(" " + other.Label + " not here, ignore"); return -1; }
        if (!recentUse) { Log(" not just used, likely sleep, ignore"); return -1; }
        var dest = new List<string>();
        for (int i = 0; i < gone.Hosts.Length; i++) if (gone.Hosts[i] != null && i != gone.Cur) dest.Add(gone.Hosts[i]);
        if (dest.Count != 1) { Log(" " + gone.Label + " has " + dest.Count + " other computers, can't tell which, ignore"); return -1; }
        int t = other.Find(dest[0]);
        if (t < 0 || t == other.Cur) { Log(" " + other.Label + " has no channel for " + dest[0]); return -1; }
        Send(other, t);
        return t;
    }

    public static void Run(LsDev m, LsDev k, string log, int keyWindowSec, int mouseWindowSec) {
        logPath = log;
        Log("start on " + Environment.MachineName);
        bool mPrev = false, kPrev = false;
        LsDev moved = null, trigger = null; int movedTo = -1, tries = 0;
        DateTime mHereAt = DateTime.MinValue, kHereAt = DateTime.MinValue;
        DateTime movedAt = DateTime.MinValue, lastKeyish = DateTime.MinValue, lastMove = DateTime.MinValue, mRetry = DateTime.MinValue, kRetry = DateTime.MinValue;
        DateTime mSeen = DateTime.UtcNow, kSeen = DateTime.UtcNow;
        var li = new LsNative.LastInput { cbSize = 8 }; uint prevTick = 0; LsNative.Pt prevPos; LsNative.GetCursorPos(out prevPos);
        LsRaw.Start(k.Pid(), m.Pid());
        Log(LsRaw.Ok ? "per-device input tracking on" : "per-device input tracking failed (" + LsRaw.Error + "), using cursor heuristic");
        try {
            while (true) {
                var now = DateTime.UtcNow;
                int ms = LsDev.State(m.BtId), ks = LsDev.State(k.BtId);
                bool mc = ms == 1, kc = ks == 1;

                // Pairing gone for a minute = device was re-paired with new IDs: exit so the launcher looks it up again.
                if (ms >= 0) mSeen = now; if (ks >= 0) kSeen = now;
                if ((now - mSeen).TotalSeconds > 60 || (now - kSeen).TotalSeconds > 60) throw new Exception("device pairing gone (re-paired?), looking it up again");

                // Fallback only (Raw Input failed): cursor movement = mouse use, other input without movement = typing.
                LsNative.GetLastInputInfo(ref li); LsNative.Pt pos; LsNative.GetCursorPos(out pos);
                if (pos.X != prevPos.X || pos.Y != prevPos.Y) lastMove = now; else if (li.dwTime != prevTick) lastKeyish = now;
                prevTick = li.dwTime; prevPos = pos;
                double keyAge = LsRaw.Ok ? LsRaw.KeyAge() : (now - lastKeyish).TotalSeconds;
                double mouseAge = LsRaw.Ok ? LsRaw.MouseAge() : (now - lastMove).TotalSeconds;

                m.Here = mc; k.Here = kc;
                if (mc && !mPrev) { Log("mouse here"); mHereAt = now; }
                if (kc && !kPrev) { Log("keyboard here"); kHereAt = now; }

                // Host names never change: read once, retry until the device answers.
                if (mc && !m.Ready && now >= mRetry && !TryInit(m)) mRetry = now.AddSeconds(3);
                if (kc && !k.Ready && now >= kRetry && !TryInit(k)) kRetry = now.AddSeconds(3);

                // The device we just sent away leaves too; ignore only that one departure.
                now = DateTime.UtcNow;
                bool recent = (now - movedAt).TotalSeconds < 5;
                if (kPrev && !kc) {
                    bool ours = recent && moved == k;
                    Log("keyboard left" + (ours ? " (moved by us)" : " (last typed " + keyAge.ToString("0.0") + "s ago)"));
                    if (ours) moved = null;
                    else if ((now - kHereAt).TotalSeconds < 0.5) Log(" just arrived, connection blip, ignore");
                    else if (k.Ready && (movedTo = Follow(k, m, keyAge <= keyWindowSec)) >= 0) { moved = m; trigger = k; movedAt = now; tries = 1; }
                }
                if (mPrev && !mc) {
                    bool ours = recent && moved == m;
                    Log("mouse left" + (ours ? " (moved by us)" : " (last used " + mouseAge.ToString("0.0") + "s ago)"));
                    if (ours) moved = null;
                    else if ((now - mHereAt).TotalSeconds < 0.5) Log(" just arrived, connection blip, ignore");
                    else if (m.Ready && (movedTo = Follow(m, k, mouseAge <= mouseWindowSec)) >= 0) { moved = k; trigger = m; movedAt = now; tries = 1; }
                }

                // A device busy sending input (fast typing) can drop the switch command: resend if it hasn't left.
                if (moved != null && trigger.Here) { Log(" " + trigger.Label + " came back, cancel"); moved = null; }
                if (moved != null && moved.Here && (now - movedAt).TotalSeconds > 1) {
                    if (tries < 4) { tries++; Log(" " + moved.Label + " still here, resend " + tries); Send(moved, movedTo); movedAt = now; }
                    else { Log(" " + moved.Label + " never left, give up"); moved = null; }
                }

                mPrev = mc; kPrev = kc;
                Thread.Sleep(100);
            }
        } finally { Log("stop"); }
    }
}
