using System.Diagnostics;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text.Json.Nodes;

namespace VastMonitor;

public sealed class UpdateAvailable
{
    public string Version = "";
    public string Url = "";
    public string Page = "";
    public string? Digest;
    public bool CanInstall => !string.IsNullOrEmpty(Digest) && Digest.StartsWith("sha256:", StringComparison.OrdinalIgnoreCase)
                               && Url.StartsWith("https://", StringComparison.OrdinalIgnoreCase);
}

/// <summary>Settings → Updates: compares the installed version with the latest release published on GitHub
/// and downloads, verifies and launches the Windows installer in place.</summary>
public sealed class UpdateChecker
{
    public const string Repo = "vinaykumar91692-gif/vast-monitor";
    public bool Checking;
    public bool Installing;
    public string? Message;
    public UpdateAvailable? Update;

    public static string Current => typeof(UpdateChecker).Assembly.GetName().Version?.ToString(3) ?? "0.0.0";

    static readonly HttpClient http = CreateClient(TimeSpan.FromSeconds(12));
    static readonly HttpClient download = CreateClient(TimeSpan.FromMinutes(10));
    static HttpClient CreateClient(TimeSpan timeout)
    {
        var client = new HttpClient { Timeout = timeout };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("VastMonitor/" + Current);
        client.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
        return client;
    }

    public static bool IsNewer(string remote, string current)
    {
        var a = remote.Trim().TrimStart('v', 'V').Split('.').Select(p => int.TryParse(p, out var n) ? n : 0).ToArray();
        var b = current.Split('.').Select(p => int.TryParse(p, out var n) ? n : 0).ToArray();
        for (var i = 0; i < Math.Max(a.Length, b.Length); i++)
        {
            var x = i < a.Length ? a[i] : 0;
            var y = i < b.Length ? b[i] : 0;
            if (x != y) return x > y;
        }
        return false;
    }

    public static string AssetName()
        => OperatingSystem.IsWindows() ? "Vast-Monitor-Setup-Windows-x64.exe"
         : OperatingSystem.IsMacOS() ? "Vast-Monitor-macOS.dmg" : "Vast-Monitor-Linux-x64.tar.gz";

    public async Task CheckAsync()
    {
        if (Checking || Installing) return;
        Checking = true;
        Message = "Checking…";
        try
        {
            var body = await http.GetStringAsync($"https://api.github.com/repos/{Repo}/releases/latest");
            var release = JsonNode.Parse(body) as JsonObject;
            var tag = (release?["tag_name"]?.GetValue<string>() ?? "").Trim().TrimStart('v', 'V');
            if (tag.Length == 0) throw new Exception("No release found.");
            var page = release?["html_url"]?.GetValue<string>() ?? "";
            var asset = page;
            string? digest = null;
            if (release?["assets"] is JsonArray array)
                foreach (var item in array.OfType<JsonObject>())
                    if ((item["name"]?.GetValue<string>() ?? "") == AssetName())
                    {
                        asset = item["browser_download_url"]?.GetValue<string>() ?? asset;
                        digest = item["digest"]?.GetValue<string>();
                    }
            if (IsNewer(tag, Current))
            {
                Update = new UpdateAvailable { Version = tag, Url = asset, Page = page, Digest = digest };
                Message = $"Version {tag} is available — you have {Current}.";
            }
            else
            {
                Update = null;
                Message = $"You're on the latest version ({Current}).";
            }
        }
        catch
        {
            Message = "Couldn't check for updates. Check your connection and try again.";
        }
        finally { Checking = false; }
    }

    /// <summary>Downloads the setup exe, verifies GitHub's SHA-256 digest, starts a silent install and a
    /// tiny watcher that reopens Vast Monitor once the installer exits. Returns true when handoff began.</summary>
    public async Task<bool> InstallAsync()
    {
        if (Installing || Update is not { } update || !update.CanInstall) return false;
        Installing = true;
        var work = Path.Combine(Path.GetTempPath(), "VastMonitorUpdate-" + Guid.NewGuid().ToString("N"));
        try
        {
            Directory.CreateDirectory(work);
            Message = $"Downloading Vast Monitor {update.Version}…";
            var file = Path.Combine(work, AssetName());
            using (var response = await download.GetAsync(update.Url, HttpCompletionOption.ResponseHeadersRead))
            {
                response.EnsureSuccessStatusCode();
                await using var output = File.Create(file);
                await using var input = await response.Content.ReadAsStreamAsync();
                await input.CopyToAsync(output);
            }
            Message = "Verifying download…";
            string actual;
            await using (var stream = File.OpenRead(file))
                actual = Convert.ToHexString(await SHA256.HashDataAsync(stream)).ToLowerInvariant();
            var expected = update.Digest!.Substring("sha256:".Length).Trim().ToLowerInvariant();
            if (actual != expected) throw new Exception("The downloaded update didn't pass its integrity check.");

            Message = $"Installing {update.Version}…";
            var currentExe = Environment.ProcessPath;
            var installer = new ProcessStartInfo { FileName = file, UseShellExecute = true };
            if (OperatingSystem.IsWindows()) installer.Arguments = "/SILENT /NORESTART /CLOSEAPPLICATIONS";
            var process = Process.Start(installer) ?? throw new Exception("The installer could not start.");
            if (OperatingSystem.IsWindows() && !string.IsNullOrEmpty(currentExe))
            {
                var watcher = Path.Combine(work, "relaunch.cmd");
                File.WriteAllText(watcher,
                    "@echo off\r\n:wait\r\ntasklist /FI \"PID eq " + process.Id + "\" 2>nul | find \" " + process.Id + " \" >nul\r\n" +
                    "if not errorlevel 1 (\r\n  timeout /t 1 /nobreak >nul\r\n  goto wait\r\n)\r\n" +
                    "start \"\" \"" + currentExe + "\"\r\n");
                Process.Start(new ProcessStartInfo
                {
                    FileName = "cmd.exe", Arguments = "/c \"" + watcher + "\"", UseShellExecute = false,
                    CreateNoWindow = true, WindowStyle = ProcessWindowStyle.Hidden
                });
            }
            return true;
        }
        catch
        {
            Message = "Couldn't install the update. Download it from GitHub Releases.";
            Installing = false;
            return false;
        }
    }
}
