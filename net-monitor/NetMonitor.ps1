<#
NetMonitor.ps1 - tray app: always-on internet monitor. One file, PowerShell 7 (.NET 10+), C# compiled in memory
(Smart App Control blocks self-built .exe files, not this).

  - Pings 1.1.1.1 / 8.8.8.8 / 9.9.9.9 every 15 s; rechecks at once on network changes and wake from sleep.
  - Outage = 2 failed checks in a row. Logs start/end/length + cause (no network / router unreachable / ISP).
    Sleep time is never counted as an outage. Popup when the internet drops and when it comes back.
  - Speed test (Cloudflare) every 30 min (menu: 15/30/60/off) and right after an outage.
  - Icon: signal bars (green good, yellow slow ping, red offline, blue testing). Left-click: status card with
    ping (last hour) and download speed (last 24 h). Right-click: test now, interval, logs, report, start with Windows.
  - Logs (CSV) in OneDrive\net-monitor: outages.csv, speed.csv, ping.csv (1/min), events.log. report.ps1 summarizes.

Usage:
  pwsh -File NetMonitor.ps1 install     start with Windows (Startup shortcut) + start now
  pwsh -File NetMonitor.ps1 uninstall   stop + remove from startup
  pwsh -File NetMonitor.ps1 quit        stop the running copy
  (no argument = run the tray app)
#>
param([string]$Command = '')

if ($PSVersionTable.PSEdition -eq 'Desktop') {   # needs PowerShell 7 (.NET 10+)
  & pwsh.exe -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath $Command; exit $LASTEXITCODE
}
if ($Command -match 'install') {
  # Stop the old script-based monitor (net-monitor.ps1) if it is running.
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object CommandLine -match 'net-monitor\.ps1' |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
}

Add-Type -CompilerOptions '/nowarn:WFO5001,CS1998' -ReferencedAssemblies @(
  'System.Windows.Forms', 'System.Windows.Forms.Primitives', 'System.Drawing', 'System.Drawing.Primitives', 'System.Drawing.Common',
  'System.ComponentModel.Primitives', 'System.ComponentModel.TypeConverter', 'Microsoft.Win32.SystemEvents', 'System.Net.Ping',
  'System.Net.NetworkInformation', 'System.Net.Http', 'System.Net.Primitives', 'System.Collections', 'System.Linq',
  'System.Text.Json', 'System.Diagnostics.Process', 'System.Text.RegularExpressions', 'System.Threading', 'System.Console',
  'System.Runtime.InteropServices', 'System.Memory', 'System.Collections.Concurrent', 'System.Threading.Thread',
  'System.ComponentModel', 'System.Runtime', 'System.Threading.ThreadPool', 'System.Private.Windows.Core', 'System.Private.Windows.GdiPlus') -TypeDefinition @'
#nullable enable
using System;
using System.Buffers;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Win32;

namespace NetMon {

public static class Program {
  public static readonly string DataDir = Path.Combine(
    Environment.GetEnvironmentVariable("OneDrive") ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "net-monitor");
  public static string Script = "";
  const string MutexName = @"Local\NetMonitorTray", QuitEvent = @"Local\NetMonitorTray.Quit";

  public static int Run(string cmd, string script) {
    Script = script; Directory.CreateDirectory(DataDir);
    switch ((cmd ?? "").TrimStart('-').ToLowerInvariant()) {
      case "install": Quit(); Startup.Set(true); Launch(); Thread.Sleep(500); Console.WriteLine("NetMonitor running; starts with Windows. Logs: " + DataDir); return 0;
      case "uninstall": Quit(); Startup.Set(false); Console.WriteLine("NetMonitor stopped and removed from startup."); return 0;
      case "quit": return Quit() ? 0 : 1;
      case "preview": Preview(Path.Combine(Path.GetTempPath(), "netmon-card.png")); return 0;   // dev: render the card to a PNG
      case "": break;
      default: Console.Error.WriteLine("usage: NetMonitor.ps1 [install|uninstall|quit]"); return 2;
    }
    using var mutex = new Mutex(true, MutexName, out bool first);
    if (!first) return 0;
    using var quit = new EventWaitHandle(false, EventResetMode.AutoReset, QuitEvent);
    int rc = 0;
    var t = new Thread(() => {
      try {
        Application.SetHighDpiMode(HighDpiMode.PerMonitorV2);
        Application.EnableVisualStyles();
        Application.SetColorMode(SystemColorMode.System);
        Application.Run(new TrayApp(quit));
      } catch (Exception e) { Log.Event("fatal: " + e); rc = 1; }
    });
    t.SetApartmentState(ApartmentState.STA); t.Start(); t.Join();
    return rc;
  }

  static void Preview(string png) {
    var t = new Thread(() => {
      Application.SetHighDpiMode(HighDpiMode.PerMonitorV2); Application.SetColorMode(SystemColorMode.System);
      var m = new Monitor(new Config()); m.LoadHistory();
      var now = DateTime.Now; var r = new Random(1);
      for (int i = 240; i >= 0; i--) m.PingHist.Add((now.AddSeconds(-15 * i), i is > 100 and < 104 ? null : 25 + r.Next(30)));
      m.PingMs = 31; m.GatewayMs = 2;
      using var c = new Card(m); c.ShowNear(new Point(Screen.PrimaryScreen!.WorkingArea.Right - 100, Screen.PrimaryScreen.WorkingArea.Bottom));
      using var bmp = new Bitmap(c.Width, c.Height); c.DrawToBitmap(bmp, new Rectangle(0, 0, c.Width, c.Height)); bmp.Save(png);
      Console.WriteLine(png);
    });
    t.SetApartmentState(ApartmentState.STA); t.Start(); t.Join();
  }

  // Ask the running copy to exit; wait until it has.
  static bool Quit() {
    if (!EventWaitHandle.TryOpenExisting(QuitEvent, out var ev)) return false;
    using (ev) ev.Set();
    for (int i = 0; i < 50; i++) {
      if (!Mutex.TryOpenExisting(MutexName, out var m)) return true;
      m.Dispose(); Thread.Sleep(100);
    }
    return true;
  }

  public static string Pwsh() {
    var alias = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), @"Microsoft\WindowsApps\pwsh.exe");
    return File.Exists(alias) ? alias : Environment.ProcessPath!;   // the alias survives Store updates
  }
  public static string Conhost => Path.Combine(Environment.SystemDirectory, "conhost.exe");
  public static string LaunchArgs => $"--headless \"{Pwsh()}\" -NoProfile -ExecutionPolicy Bypass -File \"{Script}\"";
  // Start through Explorer so the app is not a child of this console (closing it, or a job object, would take it down).
  static void Launch() => Process.Start(new ProcessStartInfo("explorer.exe", $"\"{Startup.Lnk}\"") { UseShellExecute = false });
}

static class Startup {
  public static string Lnk => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Startup), "NetMonitor.lnk");
  public static bool On => File.Exists(Lnk);
  public static void Set(bool on) {
    if (!on) { if (File.Exists(Lnk)) File.Delete(Lnk); return; }
    var t = Type.GetTypeFromProgID("WScript.Shell")!; var sh = Activator.CreateInstance(t)!;
    var lnk = t.InvokeMember("CreateShortcut", System.Reflection.BindingFlags.InvokeMethod, null, sh, new object[] { Lnk })!;
    var lt = lnk.GetType();
    void P(string n, object v) => lt.InvokeMember(n, System.Reflection.BindingFlags.SetProperty, null, lnk, new[] { v });
    P("TargetPath", Program.Conhost); P("Arguments", Program.LaunchArgs); P("WindowStyle", 7);
    P("WorkingDirectory", Path.GetDirectoryName(Program.Script)!); P("Description", "Net Monitor tray");
    lt.InvokeMember("Save", System.Reflection.BindingFlags.InvokeMethod, null, lnk, null);
    Marshal.FinalReleaseComObject(lnk); Marshal.FinalReleaseComObject(sh);
  }
}

static class Log {
  static readonly object Gate = new();
  public static void Append(string file, string line) {
    lock (Gate) { try { File.AppendAllText(Path.Combine(Program.DataDir, file), line + "\r\n"); } catch { } }
  }
  public static void Header(string file, string header) {
    var p = Path.Combine(Program.DataDir, file);
    if (!File.Exists(p)) Append(file, header);
  }
  public static void Event(string msg) => Append("events.log", $"{DateTime.Now:yyyy-MM-dd HH:mm:ss}  {msg}");
  public static string T(DateTime d) => d.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);
}

public sealed class Config {
  public int SpeedMinutes { get; set; } = 30;
  public int DownMB { get; set; } = 25;
  public int UpMB { get; set; } = 10;
  public bool Notify { get; set; } = true;
  static string PathFor => Path.Combine(Program.DataDir, "config.json");
  public static Config Load() { try { return JsonSerializer.Deserialize<Config>(File.ReadAllText(PathFor)) ?? new(); } catch { return new(); } }
  public void Save() { try { File.WriteAllText(PathFor, JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true })); } catch { } }
}

public record SpeedResult(DateTime Time, double? Down, double? Up, int? Ping, string Ssid, string Signal, string Error);
public record Outage(DateTime Start, DateTime End, string Cause) { public double Minutes => (End - Start).TotalMinutes; }

// ============================================================ monitor (background, async)
public sealed class Monitor {
  public const int CheckSeconds = 15;
  public bool Online = true, Testing;
  public int? PingMs, GatewayMs;
  public DateTime? OutageStart;
  public string OutageCause = "", Ssid = "", Signal = "";
  public readonly List<(DateTime T, int? Ms)> PingHist = new();
  public readonly List<SpeedResult> Speeds = new();
  public readonly List<Outage> Outages = new();
  public readonly object Gate = new();
  public event Action? Changed;
  public event Action<string, string, bool>? Notice;   // title, text, bad news

  readonly Config cfg;
  readonly SemaphoreSlim wake = new(0, 1);
  readonly CancellationTokenSource cts = new();
  readonly Ping pinger = new();
  volatile bool resumed, forceSpeed;
  DateTime lastSpeed = DateTime.MinValue;
  static readonly IPAddress[] Targets = { IPAddress.Parse("1.1.1.1"), IPAddress.Parse("8.8.8.8"), IPAddress.Parse("9.9.9.9") };
  static readonly HttpClient Http = new(new SocketsHttpHandler { PooledConnectionLifetime = TimeSpan.FromMinutes(2), UseCookies = false }) {
    Timeout = TimeSpan.FromSeconds(90), DefaultRequestHeaders = { { "User-Agent", "net-monitor" } } };

  public Monitor(Config c) { cfg = c; }

  public void Start() {
    Log.Header("outages.csv", "start,end,seconds,cause");
    Log.Header("speed.csv", "time,down_mbps,up_mbps,ping_ms,ssid,signal,error");
    Log.Header("ping.csv", "time,ping_ms,gateway_ms,ok");
    LoadHistory();
    NetworkChange.NetworkAddressChanged += (_, _) => Poke();
    NetworkChange.NetworkAvailabilityChanged += (_, _) => Poke();
    SystemEvents.PowerModeChanged += (_, e) => { if (e.Mode == PowerModes.Resume) { resumed = true; Poke(); } };
    Log.Event($"tray monitor started (pid {Environment.ProcessId})");
    _ = Task.Run(Loop);
  }
  public void Stop() { cts.Cancel(); Log.Event("tray monitor stopped"); }
  public void Poke() { try { if (wake.CurrentCount == 0) wake.Release(); } catch (SemaphoreFullException) { } }
  public void TestNow() { forceSpeed = true; Poke(); }

  async Task Loop() {
    var ct = cts.Token; var last = DateTime.Now; var lastPingLog = DateTime.MinValue; var firstFail = DateTime.Now; int fails = 0;
    while (!ct.IsCancellationRequested) {
      try {
        var now = DateTime.Now;
        if (resumed || (now - last).TotalSeconds > CheckSeconds * 4) {   // PC was asleep: not an outage
          if (!Online && OutageStart is DateTime s) CloseOutage(s, last, "(closed at sleep)");
          else Log.Event($"resumed after {(now - last).TotalMinutes:0} min (sleep/off)");
          resumed = false; fails = 0;
          await Task.Delay(8000, ct); now = DateTime.Now;   // let Wi-Fi reconnect
        }
        last = now;
        int? ms = await PingInternet();
        if (ms is null) {
          if (++fails == 1) firstFail = now;
          if (fails == 2 && Online) {
            var cause = await Diagnose();
            lock (Gate) { Online = false; OutageStart = firstFail; OutageCause = cause; }
            Log.Event($"OUTAGE started {firstFail:HH:mm:ss} - {cause}");
            Notice?.Invoke("Internet down", cause, true);
          }
        } else {
          fails = 0;
          if (!Online && OutageStart is DateTime s) {
            var o = CloseOutage(s, now, "");
            Notice?.Invoke("Internet back", $"Down {Fmt(o.Minutes)} - {o.Cause}", false);
            forceSpeed = true;
          }
        }
        lock (Gate) {
          PingMs = ms; PingHist.Add((now, ms));
          PingHist.RemoveAll(p => (now - p.T).TotalMinutes > 60);
        }
        if ((now - lastPingLog).TotalSeconds >= 59) {
          var gw = Gateway(); GatewayMs = gw is null ? null : await PingOnce(gw, 1000);
          Log.Append("ping.csv", $"{Log.T(now)},{ms},{GatewayMs},{(ms is null ? 0 : 1)}");
          lastPingLog = now;
        }
        Changed?.Invoke();
        bool due = cfg.SpeedMinutes > 0 && (now - lastSpeed).TotalMinutes >= cfg.SpeedMinutes;
        if (Online && ms is not null && (forceSpeed || due)) { forceSpeed = false; await SpeedTest(ct); last = DateTime.Now; }
      } catch (OperationCanceledException) when (ct.IsCancellationRequested) { break; }
      catch (Exception e) { Log.Event("loop error: " + e.Message); }
      try { await wake.WaitAsync(TimeSpan.FromSeconds(fails > 0 ? 7 : CheckSeconds), ct); } catch (OperationCanceledException) { break; }
    }
  }

  Outage CloseOutage(DateTime start, DateTime end, string note) {
    var o = new Outage(start, end, OutageCause);
    Log.Append("outages.csv", $"{Log.T(start)},{Log.T(end)},{(int)(end - start).TotalSeconds},{OutageCause}");
    Log.Event($"outage ended after {(int)(end - start).TotalSeconds} s {note}".TrimEnd());
    lock (Gate) { Online = true; OutageStart = null; Outages.Add(o); }
    return o;
  }

  async Task<int?> PingInternet() {
    foreach (var t in Targets) { var ms = await PingOnce(t, 2000); if (ms is not null) return ms; }
    return null;
  }
  async Task<int?> PingOnce(IPAddress a, int timeout) {
    try { var r = await pinger.SendPingAsync(a, timeout); return r.Status == IPStatus.Success ? (int)r.RoundtripTime : null; }
    catch { return null; }
  }
  static IPAddress? Gateway() {
    try {
      return NetworkInterface.GetAllNetworkInterfaces()
        .Where(n => n.OperationalStatus == OperationalStatus.Up && n.NetworkInterfaceType is not (NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel))
        .SelectMany(n => n.GetIPProperties().GatewayAddresses).Select(g => g.Address)
        .FirstOrDefault(a => a.AddressFamily == AddressFamily.InterNetwork && !a.Equals(IPAddress.Any));
    } catch { return null; }
  }
  async Task<string> Diagnose() {
    var gw = Gateway();
    if (gw is null) return "no network (Wi-Fi/adapter down)";
    return await PingOnce(gw, 1000) is not null ? "ISP/internet (router reachable)" : "local (router unreachable)";
  }

  // ---------------------------------------------------------- speed test
  async Task SpeedTest(CancellationToken ct) {
    lock (Gate) Testing = true; Changed?.Invoke();
    double? down = null, up = null; var err = new StringBuilder();
    try { down = await Download(cfg.DownMB * 1_000_000L, ct); } catch (Exception e) when (!ct.IsCancellationRequested) { err.Append("down: ").Append(e.Message).Append(';'); }
    try { up = await Upload(cfg.UpMB * 1_000_000L, ct); } catch (Exception e) when (!ct.IsCancellationRequested) { err.Append("up: ").Append(e.Message).Append(';'); }
    var (ssid, sig) = await Wifi();
    var r = new SpeedResult(DateTime.Now, down is null ? null : Math.Round(down.Value, 1), up is null ? null : Math.Round(up.Value, 1), PingMs, ssid, sig,
      err.ToString().Replace(',', ' ').Replace('\n', ' '));
    Log.Append("speed.csv", $"{Log.T(r.Time)},{r.Down?.ToString(CultureInfo.InvariantCulture)},{r.Up?.ToString(CultureInfo.InvariantCulture)},{r.Ping},\"{ssid.Replace("\"", "")}\",{sig},{r.Error}");
    lock (Gate) { Speeds.Add(r); Speeds.RemoveAll(x => (r.Time - x.Time).TotalDays > 7); Testing = false; Ssid = ssid; Signal = sig; }
    lastSpeed = r.Time;
    Changed?.Invoke();
    Native.TrimMemory();
  }
  static async Task<double> Download(long bytes, CancellationToken ct) {
    using var resp = await Http.GetAsync($"https://speed.cloudflare.com/__down?bytes={bytes}", HttpCompletionOption.ResponseHeadersRead, ct);
    resp.EnsureSuccessStatusCode();
    await using var s = await resp.Content.ReadAsStreamAsync(ct);
    var buf = ArrayPool<byte>.Shared.Rent(1 << 16);
    try {
      long total = 0; int n; var sw = Stopwatch.StartNew();
      while ((n = await s.ReadAsync(buf.AsMemory(), ct)) > 0) total += n;
      return total * 8 / sw.Elapsed.TotalSeconds / 1e6;
    } finally { ArrayPool<byte>.Shared.Return(buf); }
  }
  static async Task<double> Upload(long bytes, CancellationToken ct) {
    var sw = Stopwatch.StartNew();
    using var resp = await Http.PostAsync("https://speed.cloudflare.com/__up", new RepeatContent(bytes), ct);
    resp.EnsureSuccessStatusCode();
    return bytes * 8 / sw.Elapsed.TotalSeconds / 1e6;
  }
  // Streams N bytes from one reusable 64 KB random block (no 10 MB buffer in memory).
  sealed class RepeatContent : HttpContent {
    static readonly byte[] Block = RandomNumberGenerator();
    static byte[] RandomNumberGenerator() { var b = new byte[1 << 16]; Random.Shared.NextBytes(b); return b; }
    readonly long len;
    public RepeatContent(long n) { len = n; Headers.ContentType = new("application/octet-stream"); }
    protected override async Task SerializeToStreamAsync(Stream s, TransportContext? c) {
      for (long left = len; left > 0; left -= Block.Length) await s.WriteAsync(Block.AsMemory(0, (int)Math.Min(Block.Length, left)));
    }
    protected override bool TryComputeLength(out long length) { length = len; return true; }
  }
  static async Task<(string, string)> Wifi() {
    try {
      using var p = Process.Start(new ProcessStartInfo("netsh", "wlan show interfaces") { RedirectStandardOutput = true, UseShellExecute = false, CreateNoWindow = true })!;
      var t = await p.StandardOutput.ReadToEndAsync(); await p.WaitForExitAsync();
      var ssid = Regex.Match(t, @"(?m)^\s*SSID\s*:\s*(.+?)\s*$"); var sig = Regex.Match(t, @"(?m)^\s*Signal\s*:\s*(\d+)%");
      return (ssid.Success ? ssid.Groups[1].Value : "wired/none", sig.Success ? sig.Groups[1].Value : "");
    } catch { return ("?", ""); }
  }

  // ---------------------------------------------------------- history from the CSVs
  public void LoadHistory() {
    var since = DateTime.Now.AddDays(-7);
    foreach (var f in ReadCsv("speed.csv")) {
      if (f.Length < 7 || !DateTime.TryParse(f[0], CultureInfo.InvariantCulture, out var t) || t < since) continue;
      Speeds.Add(new SpeedResult(t, Num(f[1]), Num(f[2]), (int?)Num(f[3]), f[4], f[5], f[6]));
    }
    foreach (var f in ReadCsv("outages.csv")) {
      if (f.Length < 4 || !DateTime.TryParse(f[0], CultureInfo.InvariantCulture, out var s) || s < since) continue;
      if (DateTime.TryParse(f[1], CultureInfo.InvariantCulture, out var e)) Outages.Add(new Outage(s, e, f[3]));
    }
    if (Speeds.Count > 0) { var l = Speeds[^1]; lastSpeed = l.Time; Ssid = l.Ssid; Signal = l.Signal; }   // no retest on restart
  }
  static double? Num(string s) => double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out var d) ? d : null;
  static IEnumerable<string[]> ReadCsv(string file) {
    var p = Path.Combine(Program.DataDir, file);
    if (!File.Exists(p)) yield break;
    foreach (var line in File.ReadLines(p).Skip(1)) {
      var cells = new List<string>(); var sb = new StringBuilder(); bool q = false;
      foreach (var ch in line) {
        if (ch == '"') q = !q; else if (ch == ',' && !q) { cells.Add(sb.ToString()); sb.Clear(); } else sb.Append(ch);
      }
      cells.Add(sb.ToString()); yield return cells.ToArray();
    }
  }
  public static string Fmt(double minutes) => minutes < 1 ? $"{minutes * 60:0} s" : minutes < 60 ? $"{minutes:0.#} min" : $"{minutes / 60:0.#} h";
}

// ============================================================ tray
sealed class TrayApp : ApplicationContext {
  readonly Config cfg = Config.Load();
  readonly Monitor mon;
  readonly NotifyIcon tray;
  readonly Control ui = new();
  readonly RegisteredWaitHandle quitWait;
  Card? card; IntPtr hIcon; string iconKey = "";

  public TrayApp(EventWaitHandle quit) {
    ui.CreateControl(); _ = ui.Handle;
    mon = new Monitor(cfg);
    tray = new NotifyIcon { Text = "Net Monitor", ContextMenuStrip = Menu(), Visible = true };
    tray.MouseClick += (_, e) => { if (e.Button == MouseButtons.Left) ToggleCard(); };
    mon.Changed += () => Ui(Refresh);
    mon.Notice += (t, x, bad) => Ui(() => { if (cfg.Notify) tray.ShowBalloonTip(6000, t, x, bad ? ToolTipIcon.Warning : ToolTipIcon.Info); });
    quitWait = ThreadPool.RegisterWaitForSingleObject(quit, (_, _) => Ui(ExitThread), null, -1, true);
    Refresh();
    mon.Start();
    Native.TrimMemory();
  }
  void Ui(Action a) { try { if (!ui.IsDisposed) ui.BeginInvoke(a); } catch { } }

  ContextMenuStrip Menu() {
    var m = new ContextMenuStrip();
    var test = new ToolStripMenuItem("Run speed test now", null, (_, _) => mon.TestNow());
    var every = new ToolStripMenuItem("Speed test every");
    foreach (var (label, min) in new[] { ("15 min", 15), ("30 min", 30), ("1 hour", 60), ("2 hours", 120), ("Off", 0) })
      every.DropDownItems.Add(new ToolStripMenuItem(label, null, (_, _) => { cfg.SpeedMinutes = min; cfg.Save(); mon.Poke(); }) { Tag = min });
    var notify = new ToolStripMenuItem("Notify on outages", null, (_, _) => { cfg.Notify = !cfg.Notify; cfg.Save(); });
    var start = new ToolStripMenuItem("Start with Windows", null, (_, _) => { try { Startup.Set(!Startup.On); } catch (Exception e) { Log.Event("startup: " + e.Message); } });
    m.Items.AddRange(new ToolStripItem[] {
      new ToolStripMenuItem("Status", null, (_, _) => ToggleCard()) { Font = new Font(m.Font, FontStyle.Bold) },
      new ToolStripSeparator(), test, every,
      new ToolStripMenuItem("Report (7 days)", null, (_, _) => Report()),
      new ToolStripMenuItem("Open log folder", null, (_, _) => Process.Start(new ProcessStartInfo(Program.DataDir) { UseShellExecute = true })),
      new ToolStripSeparator(), notify, start, new ToolStripSeparator(),
      new ToolStripMenuItem("Quit", null, (_, _) => ExitThread()) });
    m.Opening += (_, _) => {
      lock (mon.Gate) { test.Enabled = mon.Online && !mon.Testing; test.Text = mon.Testing ? "Speed test running..." : "Run speed test now"; }
      foreach (ToolStripMenuItem i in every.DropDownItems) i.Checked = (int)i.Tag! == cfg.SpeedMinutes;
      notify.Checked = cfg.Notify; start.Checked = Startup.On;
    };
    return m;
  }

  void Report() {
    var rep = Path.Combine(Path.GetDirectoryName(Program.Script)!, "report.ps1");
    Process.Start(new ProcessStartInfo(Program.Pwsh(), $"-NoProfile -NoExit -ExecutionPolicy Bypass -File \"{rep}\"") { UseShellExecute = true });
  }

  void ToggleCard() {
    if (card is { IsDisposed: false }) { card.Close(); return; }
    card = new Card(mon); card.FormClosed += (_, _) => { card = null; Native.TrimMemory(); };
    card.ShowNear(Cursor.Position);
  }

  void Refresh() {
    string key, tip;
    lock (mon.Gate) {
      var st = State(mon);
      key = st + Bars(mon.PingMs);
      var last = mon.Speeds.LastOrDefault();
      int today = mon.Outages.Count(o => o.Start.Date == DateTime.Today);
      tip = (mon.Online ? $"Online · {mon.PingMs} ms" : $"OFFLINE since {mon.OutageStart:HH:mm}") +
            (mon.Testing ? " · testing" : "") +
            (last is null ? "" : $"\n{last.Down:0.#} down / {last.Up:0.#} up Mbps ({last.Time:HH:mm})") +
            $"\nOutages today: {today}";
    }
    tray.Text = tip.Length > 127 ? tip[..127] : tip;
    if (key != iconKey) { iconKey = key; SetIcon(); }
    card?.Invalidate();
  }
  public static string State(Monitor m) => !m.Online ? "off" : m.Testing ? "test" : m.PingMs is null || m.PingMs >= 150 ? "slow" : "ok";
  public static int Bars(int? ms) => ms is null ? 0 : ms < 40 ? 4 : ms < 80 ? 3 : ms < 150 ? 2 : 1;

  void SetIcon() {
    int s = SystemInformation.SmallIconSize.Width;
    using var bmp = new Bitmap(s, s);
    using (var g = Graphics.FromImage(bmp)) {
      g.SmoothingMode = SmoothingMode.AntiAlias;
      string st; int bars; lock (mon.Gate) { st = State(mon); bars = Bars(mon.PingMs); }
      var on = Theme.Status(st); var dim = Color.FromArgb(110, 128, 128, 128);
      float gap = s / 16f, w = (s - gap * 3) / 4f;
      for (int i = 0; i < 4; i++) {
        float h = s * (0.34f + 0.22f * i), x = i * (w + gap);
        using var b = new SolidBrush(st == "off" ? dim : i < bars ? on : dim);
        using var p = Theme.Round(new RectangleF(x, s - h, w, h), Math.Max(1f, w / 3));
        g.FillPath(b, p);
      }
      if (st == "off") {   // red X
        using var pen = new Pen(on, s / 7f) { StartCap = LineCap.Round, EndCap = LineCap.Round };
        float a = s * 0.12f, z = s * 0.55f; g.DrawLine(pen, a, a, z, z); g.DrawLine(pen, z, a, a, z);
      }
    }
    var old = hIcon; hIcon = bmp.GetHicon();
    tray.Icon = Icon.FromHandle(hIcon);
    if (old != IntPtr.Zero) Native.DestroyIcon(old);
  }

  protected override void ExitThreadCore() {
    quitWait.Unregister(null); mon.Stop();
    card?.Close(); tray.Visible = false; tray.Dispose();
    if (hIcon != IntPtr.Zero) Native.DestroyIcon(hIcon);
    ui.Dispose(); base.ExitThreadCore();
  }
}

static class Theme {
  public static bool Dark => Application.IsDarkModeEnabled;
  public static Color Surface => Dark ? C("#1f1f1f") : C("#ffffff");
  public static Color Text => Dark ? C("#efefef") : C("#191919");
  public static Color Text2 => Dark ? C("#9c9c9c") : C("#666666");
  public static Color Grid => Dark ? C("#383838") : C("#e6e6e6");
  public static Color Series => Dark ? C("#338ced") : C("#257de0");
  public static Color Status(string st) => st switch { "off" => C("#dc3c3d"), "slow" => C("#fbb315"), "test" => Series, _ => C("#0aac23") };
  public static Color C(string hex) => ColorTranslator.FromHtml(hex);
  public static GraphicsPath Round(RectangleF r, float rad, bool topOnly = false) {
    var p = new GraphicsPath(); float d = Math.Min(rad * 2, Math.Min(r.Width, r.Height));
    if (d <= 0.5f) { p.AddRectangle(r); return p; }
    p.AddArc(r.X, r.Y, d, d, 180, 90); p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
    if (topOnly) { p.AddLine(r.Right, r.Bottom, r.X, r.Bottom); }
    else { p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90); p.AddArc(r.X, r.Bottom - d, d, d, 90, 90); }
    p.CloseFigure(); return p;
  }
}

// ============================================================ status card (left-click)
sealed class Card : Form {
  readonly Monitor mon;
  Point? hover;
  RectangleF pingRect, speedRect, testLink, logLink;
  float k => DeviceDpi / 96f;

  public Card(Monitor m) {
    mon = m;
    FormBorderStyle = FormBorderStyle.None; ShowInTaskbar = false; TopMost = true; StartPosition = FormStartPosition.Manual;
    DoubleBuffered = true; KeyPreview = true; Text = "Net Monitor";
    Font = new Font("Segoe UI", 9f); BackColor = Theme.Surface;
    Deactivate += (_, _) => Close();
    KeyDown += (_, e) => { if (e.KeyCode == Keys.Escape) Close(); };
  }
  public void ShowNear(Point p) {
    var wa = Screen.FromPoint(p).WorkingArea;
    Show(); Size = new Size((int)(360 * k), (int)(388 * k));
    int m = (int)(12 * k);
    int x = Math.Clamp(p.X - Width / 2, wa.Left + m, wa.Right - Width - m);
    int y = p.Y > wa.Top + wa.Height / 2 ? wa.Bottom - Height - m : wa.Top + m;
    Location = new Point(x, y);
    Native.RoundCorners(Handle);
    Activate();
  }
  protected override void OnDpiChanged(DpiChangedEventArgs e) { base.OnDpiChanged(e); Invalidate(); }
  protected override void OnMouseMove(MouseEventArgs e) {
    hover = e.Location;
    Cursor = testLink.Contains(e.Location) || logLink.Contains(e.Location) ? Cursors.Hand : Cursors.Default;
    Invalidate();
  }
  protected override void OnMouseLeave(EventArgs e) { hover = null; Invalidate(); }
  protected override void OnMouseClick(MouseEventArgs e) {
    if (testLink.Contains(e.Location)) mon.TestNow();
    else if (logLink.Contains(e.Location)) Process.Start(new ProcessStartInfo(Program.DataDir) { UseShellExecute = true });
  }

  protected override void OnPaint(PaintEventArgs e) {
    var g = e.Graphics; g.SmoothingMode = SmoothingMode.AntiAlias; g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
    g.Clear(Theme.Surface);
    using var fBig = new Font("Segoe UI Semibold", 13f); using var fH = new Font("Segoe UI Semibold", 9f);
    using var fS = new Font("Segoe UI", 8.25f); using var fN = new Font("Segoe UI", 9f);
    using var tx = new SolidBrush(Theme.Text); using var tx2 = new SolidBrush(Theme.Text2);
    float pad = 16 * k, y = pad, W = ClientSize.Width - 2 * pad;

    string st; bool online, testing; int? ping, gwMs; DateTime? since; string cause, ssid, sig;
    List<(DateTime T, int? Ms)> pings; List<SpeedResult> speeds; List<Outage> outs;
    lock (mon.Gate) {
      st = TrayApp.State(mon); online = mon.Online; testing = mon.Testing; ping = mon.PingMs; gwMs = mon.GatewayMs;
      since = mon.OutageStart; cause = mon.OutageCause; ssid = mon.Ssid; sig = mon.Signal;
      pings = mon.PingHist.ToList(); speeds = mon.Speeds.ToList(); outs = mon.Outages.ToList();
    }

    // header: status dot + label (never color alone)
    using (var b = new SolidBrush(Theme.Status(st))) g.FillEllipse(b, pad, y + 7 * k, 12 * k, 12 * k);
    string head = st switch { "off" => "Offline", "test" => "Testing speed…", "slow" => "Online · slow", _ => "Online" };
    g.DrawString(head, fBig, tx, pad + 20 * k, y);
    if (ping is not null) { var s = $"{ping} ms"; var sz = g.MeasureString(s, fBig); g.DrawString(s, fBig, tx, pad + W - sz.Width, y); }
    y += 30 * k;
    string sub = !online ? $"Since {since:HH:mm} · {cause}"
      : $"Router {(gwMs is null ? "–" : gwMs + " ms")}" + (string.IsNullOrEmpty(ssid) ? "" : $" · {ssid}{(sig == "" ? "" : $" {sig}%")}");
    g.DrawString(sub, fS, tx2, pad, y); y += 26 * k;

    // ping, last hour (line)
    g.DrawString("Ping (ms) · last hour", fH, tx, pad, y); y += 28 * k;
    pingRect = new RectangleF(pad, y, W, 64 * k);
    DrawPing(g, pingRect, pings, fS, tx, tx2); y += 64 * k + 18 * k;

    // download, last 24 h (bars)
    var day = speeds.Where(s => (DateTime.Now - s.Time).TotalHours <= 24 && s.Down is not null).ToList();
    g.DrawString("Download (Mbps) · last 24 h", fH, tx, pad, y);
    if (day.Count > 0) {
      var s = $"avg {day.Average(d => d.Down!.Value):0} · min {day.Min(d => d.Down!.Value):0}";
      var sz = g.MeasureString(s, fS); g.DrawString(s, fS, tx2, pad + W - sz.Width, y + 1 * k);
    }
    y += 28 * k;
    speedRect = new RectangleF(pad, y, W, 64 * k);
    DrawSpeed(g, speedRect, day, fS, tx, tx2); y += 64 * k + 16 * k;

    // facts
    var last = speeds.LastOrDefault();
    g.DrawString(last is null ? "No speed test yet" : $"Last test {last.Time:HH:mm}:  {last.Down:0.#} down / {last.Up:0.#} up Mbps", fN, tx, pad, y); y += 20 * k;
    var today = outs.Where(o => o.Start.Date == DateTime.Today).ToList();
    string Sum(List<Outage> l) => l.Count == 0 ? "none" : $"{l.Count} ({Monitor.Fmt(l.Sum(o => o.Minutes))})";
    g.DrawString($"Outages: today {Sum(today)} · 7 days {Sum(outs)}", fN, tx, pad, y);
    y += 20 * k;
    var lo = outs.LastOrDefault();
    if (lo is not null) g.DrawString($"Last: {lo.Start:ddd HH:mm}, {Monitor.Fmt(lo.Minutes)} · {lo.Cause}", fS, tx2, pad, y);

    // links
    using var link = new SolidBrush(Theme.Series);
    float ly = ClientSize.Height - pad - 16 * k;
    string tl = testing ? "Testing…" : "Test now";
    var tsz = g.MeasureString(tl, fN); testLink = new RectangleF(pad, ly, tsz.Width, tsz.Height);
    g.DrawString(tl, fN, online && !testing ? link : tx2, testLink.Location);
    var lsz = g.MeasureString("Open logs", fN); logLink = new RectangleF(pad + tsz.Width + 16 * k, ly, lsz.Width, lsz.Height);
    g.DrawString("Open logs", fN, link, logLink.Location);
  }

  void DrawPing(Graphics g, RectangleF r, List<(DateTime T, int? Ms)> pts, Font f, Brush tx, Brush tx2) {
    using var grid = new Pen(Theme.Grid, 1);
    g.DrawLine(grid, r.Left, r.Bottom, r.Right, r.Bottom);
    if (pts.Count < 2) { g.DrawString("collecting…", f, tx2, r.X, r.Y + r.Height / 2 - 8 * k); return; }
    var now = DateTime.Now; var t0 = now.AddMinutes(-60);
    double max = Nice(Math.Max(40, pts.Max(p => p.Ms ?? 0) * 1.1));
    r = Gutter(g, r, max, "ms", f, tx2, grid);
    float X(DateTime t) => r.Left + (float)((t - t0).TotalMinutes / 60) * r.Width;
    float Y(double v) => r.Bottom - (float)(v / max) * r.Height;
    using var pen = new Pen(Theme.Series, 2 * k) { LineJoin = LineJoin.Round };
    var seg = new List<PointF>();
    using var fail = new SolidBrush(Theme.Status("off"));
    foreach (var p in pts) {
      if (p.Ms is int ms) seg.Add(new PointF(X(p.T), Y(ms)));
      else { Flush(); g.FillRectangle(fail, X(p.T) - 1.5f * k, r.Bottom - 6 * k, 3 * k, 6 * k); }   // failed ping tick
    }
    Flush();
    void Flush() { if (seg.Count > 1) g.DrawLines(pen, seg.ToArray()); else if (seg.Count == 1) g.FillEllipse(new SolidBrush(Theme.Series), seg[0].X - 2 * k, seg[0].Y - 2 * k, 4 * k, 4 * k); seg.Clear(); }
    if (hover is Point h && r.Contains(h)) {   // crosshair + tooltip
      var near = pts.MinBy(p => Math.Abs(X(p.T) - h.X));
      float x = X(near.T); g.DrawLine(grid, x, r.Top, x, r.Bottom);
      if (near.Ms is int v) g.FillEllipse(new SolidBrush(Theme.Series), x - 4 * k, Y(v) - 4 * k, 8 * k, 8 * k);
      Tip(g, $"{near.T:HH:mm:ss}  {(near.Ms is null ? "no reply" : near.Ms + " ms")}", x, r.Top, r, f, tx);
    }
  }

  void DrawSpeed(Graphics g, RectangleF r, List<SpeedResult> pts, Font f, Brush tx, Brush tx2) {
    using var grid = new Pen(Theme.Grid, 1);
    g.DrawLine(grid, r.Left, r.Bottom, r.Right, r.Bottom);
    if (pts.Count == 0) { g.DrawString("no tests in the last 24 h", f, tx2, r.X, r.Y + r.Height / 2 - 8 * k); return; }
    var t0 = DateTime.Now.AddHours(-24);
    double max = Nice(Math.Max(10, pts.Max(p => p.Down!.Value) * 1.1));
    r = Gutter(g, r, max, "Mbps", f, tx2, grid);
    float bw = Math.Clamp(r.Width / 48f - 2 * k, 3 * k, 10 * k);
    float X(DateTime t) => r.Left + bw / 2 + (float)((t - t0).TotalHours / 24) * (r.Width - bw);
    using var b = new SolidBrush(Theme.Series);
    SpeedResult? hot = null;
    foreach (var p in pts) {
      float h = Math.Max(2 * k, (float)(p.Down!.Value / max) * r.Height), x = X(p.Time) - bw / 2;
      using var path = Theme.Round(new RectangleF(x, r.Bottom - h, bw, h), Math.Min(4 * k, bw / 2), topOnly: true);
      g.FillPath(b, path);
      if (hover is Point hp && hp.X >= x - 3 * k && hp.X <= x + bw + 3 * k && hp.Y >= r.Top && hp.Y <= r.Bottom) hot = p;
    }
    if (hot is not null) Tip(g, $"{hot.Time:HH:mm}  {hot.Down:0.#} down / {hot.Up:0.#} up Mbps", X(hot.Time), r.Top, r, f, tx);
  }

  static double Nice(double v) { double m = Math.Pow(10, Math.Floor(Math.Log10(v))); foreach (var s in new[] { 1, 2, 2.5, 5, 10 }) if (s * m >= v) return s * m; return 10 * m; }
  // Left gutter with 0 / mid / max labels and recessive grid lines; returns the plot area.
  RectangleF Gutter(Graphics g, RectangleF r, double max, string unit, Font f, Brush tx2, Pen grid) {
    float gw = 34 * k; var plot = new RectangleF(r.X + gw, r.Y, r.Width - gw, r.Height);
    using var fmt = new StringFormat { Alignment = StringAlignment.Far, LineAlignment = StringAlignment.Center };
    foreach (var (v, label) in new[] { (max, $"{max:0}"), (max / 2, $"{max / 2:0.#}"), (0d, "0") }) {
      float y = plot.Bottom - (float)(v / max) * plot.Height;
      if (v > 0) g.DrawLine(grid, plot.Left, y, plot.Right, y);
      g.DrawString(label, f, tx2, new RectangleF(r.X, y - 8 * k, gw - 6 * k, 16 * k), fmt);
    }
    return plot;
  }

  void Tip(Graphics g, string s, float x, float y, RectangleF bounds, Font f, Brush tx) {
    var sz = g.MeasureString(s, f); float pw = sz.Width + 10 * k, ph = sz.Height + 4 * k;
    float tx0 = Math.Clamp(x - pw / 2, bounds.Left, bounds.Right - pw);
    var rr = new RectangleF(tx0, y - ph + 2 * k, pw, ph);
    using var bg = new SolidBrush(Theme.Dark ? Theme.C("#2e2e2e") : Theme.C("#f3f3f3"));
    using var path = Theme.Round(rr, 4 * k); using var border = new Pen(Theme.Grid);
    g.FillPath(bg, path); g.DrawPath(border, path);
    g.DrawString(s, f, tx, rr.X + 5 * k, rr.Y + 2 * k);
  }
}

static class Native {
  [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr h);
  [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int v, int size);
  [DllImport("kernel32.dll")] static extern bool SetProcessWorkingSetSize(IntPtr p, IntPtr min, IntPtr max);
  public static void RoundCorners(IntPtr h) {
    int round = 2; DwmSetWindowAttribute(h, 33, ref round, 4);                           // DWMWA_WINDOW_CORNER_PREFERENCE
    int dark = Theme.Dark ? 1 : 0; DwmSetWindowAttribute(h, 20, ref dark, 4);              // dark border
  }
  // Give back memory after bursts (startup, speed test, card closed): the app idles at a few MB of working set.
  public static void TrimMemory() {
    GC.Collect(2, GCCollectionMode.Optimized, false, true);
    SetProcessWorkingSetSize(Process.GetCurrentProcess().Handle, -1, -1);
  }
}
}
'@

exit [NetMon.Program]::Run($Command, $PSCommandPath)
