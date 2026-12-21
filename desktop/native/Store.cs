using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using System.Runtime.InteropServices;

namespace VastMonitor;

public sealed class HostInfo
{
    public string Source = "agent";
    public string Ip = "";
    public int Port = 9455;
    public string Name = "";
    public string Email = "";
    public string Secret = "";
    public string Fingerprint = "";
}

/// <summary>Saved Vast key and hosts. DPAPI-encrypted on Windows, owner-only file elsewhere.</summary>
public static class Store
{
    public static string Dir { get; } = DefaultDir();
    static string FilePath => Path.Combine(Dir, "native.json");

    static string DefaultDir()
    {
        if (OperatingSystem.IsWindows())
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Vast Monitor");
        if (OperatingSystem.IsMacOS())
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Library", "Application Support", "Vast Monitor");
        var xdg = Environment.GetEnvironmentVariable("XDG_DATA_HOME");
        return Path.Combine(string.IsNullOrEmpty(xdg) ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "share") : xdg, "Vast Monitor");
    }

    public sealed class Data
    {
        public string? VastKey;
        public List<HostInfo> Hosts = new();
        public string? SelectedHost;
        public string Currency = "INR";
        public bool AlertsEnabled = true;
        public string Theme = "dark";
        public string ColorTheme = "graphite";
        public double GpuTemp = 85, GpuHotspot = 100, GpuMemoryTemp = 100, CpuAlert = 95, RamAlert = 95, DiskAlert = 95, ReliabilityAlert = 98, CooldownHours = 6;
        public bool AlertOffline = true, AlertReports = true;
        public int RefreshMinutes = 1, PollSeconds = 2;
        public double GlassTransparency = 0;
        public bool AutoUpdate = true;
        public bool ShowFanRpm = true;

        public AlertRules Rules => new()
        {
            GpuTemp = GpuTemp, GpuHotspot = GpuHotspot, GpuMemoryTemp = GpuMemoryTemp, Cpu = CpuAlert, Ram = RamAlert, Disk = DiskAlert, Reliability = ReliabilityAlert,
            Cooldown = CooldownHours, Enabled = AlertsEnabled, Offline = AlertOffline, Reports = AlertReports
        };
    }

    public static Data Load()
    {
        try
        {
            if (!File.Exists(FilePath)) return new Data();
            var raw = File.ReadAllText(FilePath);
            if (OperatingSystem.IsWindows()) raw = Encoding.UTF8.GetString(Unprotect(Convert.FromBase64String(raw)));
            var o = JsonNode.Parse(raw) as JsonObject ?? new JsonObject();
            var d = new Data
            {
                VastKey = o["vastKey"]?.GetValue<string>(),
                SelectedHost = o["selectedHost"]?.GetValue<string>(),
                Currency = o["currency"]?.GetValue<string>() ?? "INR",
                AlertsEnabled = o["alertsEnabled"]?.GetValue<bool>() ?? true,
                Theme = o["theme"]?.GetValue<string>() ?? "dark",
                ColorTheme = o["colorTheme"]?.GetValue<string>() ?? "graphite",
                GlassTransparency = D(o, "glassTransparency", 0) == 62 ? 0 : D(o, "glassTransparency", 0),
                GpuTemp = D(o, "gpuTemp", 85), GpuHotspot = D(o, "gpuHotspot", 100), GpuMemoryTemp = D(o, "gpuMemoryTemp", 100), CpuAlert = D(o, "cpuAlert", 95), RamAlert = D(o, "ramAlert", 95),
                DiskAlert = D(o, "diskAlert", 95), ReliabilityAlert = D(o, "reliabilityAlert", 98),
                CooldownHours = D(o, "cooldownHours", 6),
                AlertOffline = B(o, "alertOffline", true), AlertReports = B(o, "alertReports", true),
                RefreshMinutes = (int)D(o, "refreshMinutes", 1), PollSeconds = (int)D(o, "pollSeconds", 2),
                AutoUpdate = B(o, "autoUpdate", true), ShowFanRpm = B(o, "showFanRpm", true)
            };
            if (o["hosts"] is JsonArray arr)
                foreach (var h in arr.OfType<JsonObject>())
                    d.Hosts.Add(new HostInfo
                    {
                        Source = h["source"]?.GetValue<string>() ?? "agent",
                        Ip = h["ip"]?.GetValue<string>() ?? "",
                        Port = (int)(h["port"]?.GetValue<double>() ?? 9455),
                        Name = h["name"]?.GetValue<string>() ?? "",
                        Email = h["email"]?.GetValue<string>() ?? "",
                        Secret = h["secret"]?.GetValue<string>() ?? "",
                        Fingerprint = h["fingerprint"]?.GetValue<string>() ?? ""
                    });
            return d;
        }
        catch { return new Data(); }
    }

    static double D(JsonObject o, string key, double fallback)
        => o[key] is JsonValue v && v.TryGetValue<double>(out var x) ? x : fallback;

    static bool B(JsonObject o, string key, bool fallback)
        => o[key] is JsonValue v && v.TryGetValue<bool>(out var x) ? x : fallback;

    public static void Save(Data d)
    {
        try
        {
            Directory.CreateDirectory(Dir);
            if (!OperatingSystem.IsWindows())
                File.SetUnixFileMode(Dir, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
            var o = new JsonObject
            {
                ["vastKey"] = d.VastKey,
                ["selectedHost"] = d.SelectedHost,
                ["currency"] = d.Currency,
                ["alertsEnabled"] = d.AlertsEnabled,
                ["theme"] = d.Theme,
                ["colorTheme"] = d.ColorTheme,
                ["gpuTemp"] = d.GpuTemp, ["gpuHotspot"] = d.GpuHotspot, ["gpuMemoryTemp"] = d.GpuMemoryTemp, ["cpuAlert"] = d.CpuAlert, ["ramAlert"] = d.RamAlert, ["diskAlert"] = d.DiskAlert,
                ["reliabilityAlert"] = d.ReliabilityAlert, ["cooldownHours"] = d.CooldownHours,
                ["alertOffline"] = d.AlertOffline, ["alertReports"] = d.AlertReports,
                ["refreshMinutes"] = d.RefreshMinutes, ["pollSeconds"] = d.PollSeconds, ["autoUpdate"] = d.AutoUpdate, ["glassTransparency"] = d.GlassTransparency, ["showFanRpm"] = d.ShowFanRpm,
                ["hosts"] = new JsonArray(d.Hosts.Select(h => (JsonNode)new JsonObject
                {
                    ["source"] = h.Source, ["ip"] = h.Ip, ["port"] = h.Port, ["name"] = h.Name,
                    ["email"] = h.Email, ["secret"] = h.Secret, ["fingerprint"] = h.Fingerprint
                }).ToArray())
            };
            var raw = o.ToJsonString();
            if (OperatingSystem.IsWindows())
            {
                var bytes = Protect(Encoding.UTF8.GetBytes(raw));
                File.WriteAllText(FilePath, Convert.ToBase64String(bytes));
            }
            else
            {
                File.WriteAllText(FilePath, raw);
                File.SetUnixFileMode(FilePath, UnixFileMode.UserRead | UnixFileMode.UserWrite);
            }
        }
        catch { /* storage failures must not crash the app */ }
    }

    [StructLayout(LayoutKind.Sequential)]
    struct DataBlob { public int cbData; public IntPtr pbData; }

    [DllImport("crypt32", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool CryptProtectData(ref DataBlob pDataIn, string? szDataDescr, IntPtr pOptionalEntropy, IntPtr pvReserved, IntPtr pPromptStruct, int dwFlags, out DataBlob pDataOut);

    [DllImport("crypt32", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool CryptUnprotectData(ref DataBlob pDataIn, IntPtr ppszDataDescr, IntPtr pOptionalEntropy, IntPtr pvReserved, IntPtr pPromptStruct, int dwFlags, out DataBlob pDataOut);

    [DllImport("kernel32", SetLastError = true)]
    static extern IntPtr LocalFree(IntPtr hMem);

    static byte[] Protect(byte[] data)
    {
        var input = new DataBlob { cbData = data.Length, pbData = Marshal.AllocHGlobal(data.Length) };
        try
        {
            Marshal.Copy(data, 0, input.pbData, data.Length);
            if (!CryptProtectData(ref input, "Vast Monitor", IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, 1, out var output)) throw new CryptographicException("CryptProtectData failed");
            try
            {
                var result = new byte[output.cbData];
                Marshal.Copy(output.pbData, result, 0, output.cbData);
                return result;
            }
            finally { LocalFree(output.pbData); }
        }
        finally { Marshal.FreeHGlobal(input.pbData); }
    }

    static byte[] Unprotect(byte[] data)
    {
        var input = new DataBlob { cbData = data.Length, pbData = Marshal.AllocHGlobal(data.Length) };
        try
        {
            Marshal.Copy(data, 0, input.pbData, data.Length);
            if (!CryptUnprotectData(ref input, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, 1, out var output)) throw new CryptographicException("CryptUnprotectData failed");
            try
            {
                var result = new byte[output.cbData];
                Marshal.Copy(output.pbData, result, 0, output.cbData);
                return result;
            }
            finally { LocalFree(output.pbData); }
        }
        finally { Marshal.FreeHGlobal(input.pbData); }
    }
}
