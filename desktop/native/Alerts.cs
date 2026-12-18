using System.Diagnostics;
using System.Runtime.InteropServices;

namespace VastMonitor;

public sealed class AlertItem
{
    public string Key = "", Title = "", Detail = "";
}

/// <summary>Anomaly rules shared by the Alerts page and desktop notifications (same thresholds as the macOS app).</summary>
public static class AlertEngine
{
    public static List<AlertItem> Evaluate(Snapshot? snap, Reading? reading)
    {
        var items = new List<AlertItem>();
        if (snap != null)
            foreach (var m in snap.Machines)
            {
                if (m.Online == false)
                    items.Add(new AlertItem { Key = $"m:{m.Id}:offline", Title = $"{m.Name} is offline", Detail = "Check power, network connectivity and the Vast.ai host service." });
                if (m.Temp >= 85)
                    items.Add(new AlertItem { Key = $"m:{m.Id}:temp", Title = $"{m.Name} GPU temperature is {m.Temp:0.0}°C", Detail = "At or above 85°C. Check cooling and airflow." });
                if (m.Reports > 0)
                    items.Add(new AlertItem { Key = $"m:{m.Id}:reports", Title = $"{m.Name} has {m.Reports} host report{(m.Reports == 1 ? "" : "s")}", Detail = "Review the machine reports in the Vast.ai host console." });
                if (m.Reliability != null && m.Reliability < 98)
                    items.Add(new AlertItem { Key = $"m:{m.Id}:reliability", Title = $"{m.Name} reliability is {m.Reliability:0.00}%", Detail = "Below 98%. Review recent downtime." });
            }
        if (reading != null)
        {
            var host = string.IsNullOrEmpty(reading.Name) ? "Host" : reading.Name;
            if (reading.Cpu >= 95) items.Add(new AlertItem { Key = "host:cpu", Title = $"{host} CPU is at {reading.Cpu:0}%", Detail = "CPU usage is at or above 95%." });
            if (reading.RamPct >= 95) items.Add(new AlertItem { Key = "host:ram", Title = $"{host} memory is at {reading.RamPct:0}%", Detail = "Memory usage is at or above 95%." });
            if (reading.DiskPct >= 95) items.Add(new AlertItem { Key = "host:disk", Title = $"{host} root disk is at {reading.DiskPct:0}%", Detail = "Root disk usage is at or above 95%." });
            if (reading.GpuTemp >= 85) items.Add(new AlertItem { Key = "host:gpu", Title = $"{host} GPU is at {reading.GpuTemp:0.0}°C", Detail = "A GPU is at or above 85°C. Check cooling and airflow." });
        }
        return items;
    }
}

/// <summary>Fires one notification per new anomaly, primes silently on first run, 6-hour cooldown per key.</summary>
public sealed class AlertNotifier
{
    readonly HashSet<string> active = new();
    readonly Dictionary<string, DateTime> fired = new();
    public bool Primed { get; private set; }

    public List<AlertItem> Evaluate(IEnumerable<AlertItem> items)
    {
        var now = DateTime.UtcNow;
        var current = items.ToList();
        var keys = current.Select(i => i.Key).ToHashSet();
        var fresh = new List<AlertItem>();
        if (!Primed)
        {
            // The first reading tells us what is already going on — record it without a notification storm.
            Primed = true;
            active.UnionWith(keys);
            return fresh;
        }
        foreach (var item in current)
        {
            if (!active.Add(item.Key)) continue;
            if (fired.TryGetValue(item.Key, out var when) && (now - when).TotalHours < 6) continue;
            fired[item.Key] = now;
            fresh.Add(item);
        }
        active.RemoveWhere(k => !keys.Contains(k));
        return fresh;
    }
}

/// <summary>Desktop notifications: tray balloon on Windows, osascript on macOS, notify-send on Linux.</summary>
public static class SystemToast
{
    static IntPtr _hwnd;
    static bool _registered;
    const uint Id = 0x5653;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct NotifyIconData
    {
        public int cbSize;
        public IntPtr hWnd;
        public uint uID;
        public uint uFlags;
        public uint uCallbackMessage;
        public IntPtr hIcon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string szTip;
        public uint dwState;
        public uint dwStateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string szInfo;
        public uint uTimeoutOrVersion;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string szInfoTitle;
        public uint dwInfoFlags;
        public Guid guidItem;
        public IntPtr hBalloonIcon;
    }

    const uint NIM_ADD = 0, NIM_MODIFY = 1, NIM_DELETE = 2;
    const uint NIF_MESSAGE = 0x1, NIF_ICON = 0x2, NIF_TIP = 0x4, NIF_INFO = 0x10;
    const uint NIIF_INFO = 0x1, NIIF_RESPECT_QUIET_TIME = 0x80;

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern bool Shell_NotifyIconW(uint message, ref NotifyIconData data);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr LoadIconW(IntPtr hInstance, IntPtr iconName);

    static NotifyIconData NewData() => new()
    {
        cbSize = Marshal.SizeOf<NotifyIconData>(),
        hWnd = _hwnd,
        uID = Id,
        szTip = "",
        szInfo = "",
        szInfoTitle = ""
    };

    public static void Initialize(IntPtr windowHandle)
    {
        if (!OperatingSystem.IsWindows() || windowHandle == IntPtr.Zero || _registered) return;
        _hwnd = windowHandle;
        var data = NewData();
        data.uFlags = NIF_ICON | NIF_TIP | NIF_MESSAGE;
        data.uCallbackMessage = 0x8001;
        data.hIcon = LoadIconW(IntPtr.Zero, (IntPtr)32512);
        data.szTip = "Vast Monitor";
        _registered = Shell_NotifyIconW(NIM_ADD, ref data);
    }

    public static void Show(string title, string body)
    {
        if (OperatingSystem.IsWindows())
        {
            if (_hwnd == IntPtr.Zero) return;
            if (!_registered) Initialize(_hwnd);
            var data = NewData();
            data.uFlags = NIF_INFO;
            data.szInfoTitle = Shorten(title, 63);
            data.szInfo = Shorten(body, 255);
            data.dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
            Shell_NotifyIconW(NIM_MODIFY, ref data);
            return;
        }
        try
        {
            ProcessStartInfo info;
            if (OperatingSystem.IsMacOS())
                info = new ProcessStartInfo("osascript", new[] { "-e", $"display notification \"{Escape(body)}\" with title \"{Escape(title)}\"" });
            else
                info = new ProcessStartInfo("notify-send", new[] { title, body });
            info.UseShellExecute = false;
            info.RedirectStandardOutput = true;
            info.RedirectStandardError = true;
            Process.Start(info);
        }
        catch { /* notifications are best-effort */ }
    }

    public static void Shutdown()
    {
        if (!OperatingSystem.IsWindows() || !_registered) return;
        var data = NewData();
        Shell_NotifyIconW(NIM_DELETE, ref data);
        _registered = false;
    }

    static string Shorten(string value, int max) => value.Length <= max ? value : value[..(max - 1)] + "…";

    static string Escape(string value) => value.Replace("\\", "\\\\").Replace("\"", "\\\"");
}
