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
    public string Secret = "";
    // Unmarked native.json entries from released versions contain passwords.
    public string CredentialFormat = "password";
    public string Fingerprint = "";
}

/// <summary>Saved Vast key and hosts. DPAPI-encrypted on Windows, owner-only file elsewhere.</summary>
public static class Store
{
    static readonly object Gate = new();
    static bool writesBlocked;

    public static string Dir { get; } = DefaultDir();
    static string FilePath => Path.Combine(Dir, "native.json");

    /// <summary>Raised when a save fails so UI callers can show a recoverable error.</summary>
    public static event Action<string>? SaveFailed;
    /// <summary>Raised after a save succeeds so UI callers can clear a stale storage error.</summary>
    public static event Action? SaveSucceeded;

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

    /// <summary>Reads the store, returning defaults and a recoverable error when the file is corrupt or unreadable.</summary>
    public static bool TryLoad(out Data data, out string? error)
    {
        try
        {
            data = LoadCore(out var migrationError);
            error = migrationError;
            return true;
        }
        catch (Exception ex)
        {
            lock (Gate) { writesBlocked = true; }
            data = new Data();
            error = LoadErrorText(ex);
            return false;
        }
    }

    public static Data Load()
    {
        try
        {
            return LoadCore(out _);
        }
        catch (Exception ex)
        {
            lock (Gate) { writesBlocked = true; }
            ReportStorageError("read", ex);
            throw new IOException("Could not read the saved Vast Monitor store; it was not reset.", ex);
        }
    }

    static Data LoadCore(out string? migrationError)
    {
        migrationError = null;
        string raw;
        try { raw = File.ReadAllText(FilePath); }
        catch (FileNotFoundException) { lock (Gate) { writesBlocked = false; } return new Data(); }
        catch (DirectoryNotFoundException) { lock (Gate) { writesBlocked = false; } return new Data(); }
        if (OperatingSystem.IsWindows()) raw = Encoding.UTF8.GetString(Unprotect(Convert.FromBase64String(raw)));
        var o = JsonNode.Parse(raw) as JsonObject ?? throw new InvalidDataException("Saved store is not a JSON object.");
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
        bool sanitized = false;
        var removedSources = new HashSet<string>(StringComparer.Ordinal);
        if (o["hosts"] is not null and not JsonArray) throw new InvalidDataException("Saved hosts are not an array.");
        if (o["hosts"] is JsonArray arr)
        {
            if (arr.Any(h => h is not JsonObject)) throw new InvalidDataException("Saved host is not an object.");
            foreach (var h in arr.OfType<JsonObject>())
            {
                var source = h["source"]?.GetValue<string>() ?? "agent";
                if (source != "agent")
                {
                    // Removed Beszel hosts and any other non-agent entries must be dropped and scrubbed on disk.
                    removedSources.Add(source);
                    sanitized = true;
                    continue;
                }
                d.Hosts.Add(new HostInfo
                {
                    Source = source,
                    Ip = h["ip"]?.GetValue<string>() ?? "",
                    Port = (int)(h["port"]?.GetValue<double>() ?? 9455),
                    Name = h["name"]?.GetValue<string>() ?? "",
                    Secret = h["secret"]?.GetValue<string>() ?? "",
                    CredentialFormat = h.ContainsKey("credentialFormat") ? h["credentialFormat"]?.GetValue<string>() ?? "" : "password",
                    Fingerprint = h["fingerprint"]?.GetValue<string>() ?? ""
                });
            }
            if (d.SelectedHost != null)
            {
                var retained = d.Hosts.Any(h => HostKey(h) == d.SelectedHost);
                var pointsAtRemoved = removedSources.Any(s => d.SelectedHost == s || d.SelectedHost.StartsWith(s + "|", StringComparison.Ordinal));
                if (!retained && (pointsAtRemoved || d.SelectedHost.StartsWith("beszel|", StringComparison.Ordinal)))
                {
                    d.SelectedHost = d.Hosts.Count > 0 ? HostKey(d.Hosts[0]) : null;
                    sanitized = true;
                }
            }
        }
        lock (Gate) { writesBlocked = false; }
        if (sanitized)
        {
            // The store parsed and validated completely, so persist the sanitized form atomically.
            // If that write fails the original file stays intact and the loaded data is still usable.
            try
            {
                SaveCore(d);
                RaiseSaveSucceeded();
            }
            catch (Exception ex)
            {
                migrationError = SaveErrorText(ex);
                NotifySaveFailure(migrationError, ex);
            }
        }
        return d;
    }

    static string LoadErrorText(Exception ex)
        => $"Could not read the saved Vast Monitor data ({ex.GetType().Name}). Your saved file was left unchanged at {FilePath}. Fix or move that file, then restart Vast Monitor.";

    static string SaveErrorText(Exception ex)
        => $"Could not save Vast Monitor data ({ex.GetType().Name}). Your saved file was not changed. Check that {Dir} is writable, then try again.";

    static string BlockedSaveText()
        => $"The saved Vast Monitor data could not be read earlier, so it will not be overwritten. Fix or move {FilePath}, then restart Vast Monitor.";

    static double D(JsonObject o, string key, double fallback)
        => o[key] is JsonValue v && v.TryGetValue<double>(out var x) ? x : fallback;

    static bool B(JsonObject o, string key, bool fallback)
        => o[key] is JsonValue v && v.TryGetValue<bool>(out var x) ? x : fallback;

    public static string HostKey(HostInfo h) => h.Source + "|" + h.Ip + ":" + h.Port + "|" + h.Name;

    public static bool Save(Data d)
    {
        Exception? failure = null;
        var blocked = false;
        lock (Gate)
        {
            if (writesBlocked)
            {
                blocked = true;
            }
            else
            {
                try
                {
                    SaveCore(d);
                }
                catch (Exception ex)
                {
                    failure = ex;
                }
            }
        }
        if (blocked)
        {
            var message = BlockedSaveText();
            NotifySaveFailure(message, null);
            return false;
        }
        if (failure != null)
        {
            var message = SaveErrorText(failure);
            NotifySaveFailure(message, failure);
            return false;
        }
        RaiseSaveSucceeded();
        return true;
    }

    static void SaveCore(Data d)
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
                ["secret"] = h.Secret, ["credentialFormat"] = h.CredentialFormat, ["fingerprint"] = h.Fingerprint
            }).ToArray())
        };
        var raw = o.ToJsonString();
        if (OperatingSystem.IsWindows()) raw = Convert.ToBase64String(Protect(Encoding.UTF8.GetBytes(raw)));
        AtomicWrite(raw);
    }

    static void RaiseSaveSucceeded()
    {
        try { SaveSucceeded?.Invoke(); } catch { /* UI notification must not break saving. */ }
    }

    static void NotifySaveFailure(string message, Exception? ex)
    {
        try { SaveFailed?.Invoke(message); } catch { /* UI notification must not break recovery. */ }
        if (OperatingSystem.IsWindows() && SaveFailed is null)
            MessageBox(IntPtr.Zero, message, "Vast Monitor storage error", 0x10);
        else Console.Error.WriteLine(ex == null ? message : $"{message} ({ex.GetType().Name})");
    }

    static void AtomicWrite(string raw)
    {
        // The staging file is in the same directory, so replacement is a single rename.
        var temp = Path.Combine(Dir, ".native-" + Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            var options = new FileStreamOptions { Mode = FileMode.CreateNew, Access = FileAccess.Write, Share = FileShare.None };
            if (!OperatingSystem.IsWindows()) options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
            using (var stream = new FileStream(temp, options))
            {
                var bytes = Encoding.UTF8.GetBytes(raw);
                stream.Write(bytes);
                stream.Flush(flushToDisk: true);
            }
            File.Move(temp, FilePath, overwrite: true);
        }
        finally
        {
            try { File.Delete(temp); } catch { /* Do not mask the original failure. */ }
        }
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "MessageBoxW")]
    static extern int MessageBox(IntPtr owner, string text, string caption, uint type);

    static void ReportStorageError(string operation, Exception ex)
    {
        // Windows GUI apps do not have a console; show an error even if a caller catches it.
        var message = $"Could not {operation} Vast Monitor data ({ex.GetType().Name}). " +
            "Your saved file has not been reset. Check file access and restart the app.";
        if (OperatingSystem.IsWindows()) MessageBox(IntPtr.Zero, message, "Vast Monitor storage error", 0x10);
        else Console.Error.WriteLine(message);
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
