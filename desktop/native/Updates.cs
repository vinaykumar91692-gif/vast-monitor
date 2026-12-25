using System.Diagnostics;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace VastMonitor;

public sealed class UpdateAvailable
{
    public string Version = "";
    public string Url = "";
    public string Page = "";
    public string ManifestUrl = "";
    public string SignatureUrl = "";
    public bool CanInstall => IsHttps(Url) && IsHttps(ManifestUrl) && IsHttps(SignatureUrl);
    static bool IsHttps(string url) => Uri.TryCreate(url, UriKind.Absolute, out var uri) && uri.Scheme == Uri.UriSchemeHttps;
}

/// <summary>Settings → Updates: compares the installed version with the latest release published on GitHub
/// and downloads, verifies and launches the Windows installer in place.</summary>
public sealed class UpdateChecker
{
    public const string Repo = "vinaykumar91692-gif/vast-monitor";
    const string ManifestName = "Vast-Monitor-release-manifest.json";
    const string SignatureName = "Vast-Monitor-release-manifest.sig";
    const string ReleasePublicKey = "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAENzn4/jFuNcdkh9xke3F9dUw8sUwu3KG5aGTEIJbRuRD3ahBPfb02wQZvmwZ0xKIXbVdoTrl0Jj0m4Ew8wU+Pow==";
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

    static async Task<byte[]> ReadUpdateBytesAsync(HttpClient client, string url, int limit)
    {
        using var response = await client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead);
        response.EnsureSuccessStatusCode();
        return await HttpBody.ReadBytesAsync(response.Content, limit);
    }

    internal sealed record ManifestAsset(string Sha256, long Size);

    internal static ManifestAsset VerifyManifest(byte[] manifest, byte[] signature, byte[] publicKey, string version, string assetName)
    {
        using var verifier = ECDsa.Create();
        verifier.ImportSubjectPublicKeyInfo(publicKey, out var bytesRead);
        if (bytesRead != publicKey.Length || !verifier.VerifyData(manifest, signature, HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence))
            throw new CryptographicException("Invalid release manifest signature.");
        using var json = JsonDocument.Parse(manifest);
        var root = json.RootElement;
        if (root.GetProperty("version").GetString() != version) throw new InvalidDataException("Release version mismatch.");
        var entry = root.GetProperty("assets").GetProperty(assetName);
        var hash = entry.GetProperty("sha256").GetString();
        var size = entry.GetProperty("size").GetInt64();
        if (size < 0 || hash is null || hash.Length != 64 || hash.Any(c => !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))))
            throw new InvalidDataException("Invalid release asset metadata.");
        return new ManifestAsset(hash, size);
    }

    internal static async Task VerifyFileAsync(string file, ManifestAsset asset)
    {
        await using var stream = File.OpenRead(file);
        if (stream.Length != asset.Size) throw new InvalidDataException("Release asset size mismatch.");
        var actual = await SHA256.HashDataAsync(stream);
        if (!CryptographicOperations.FixedTimeEquals(actual, Convert.FromHexString(asset.Sha256)))
            throw new CryptographicException("Release asset digest mismatch.");
    }

    public async Task CheckAsync()
    {
        if (Checking || Installing) return;
        Checking = true;
        Message = "Checking…";
        try
        {
            using var releaseResponse = await http.GetAsync($"https://api.github.com/repos/{Repo}/releases/latest", HttpCompletionOption.ResponseHeadersRead);
            releaseResponse.EnsureSuccessStatusCode();
            var body = await HttpBody.ReadTextAsync(releaseResponse.Content, 1024 * 1024);
            var release = JsonNode.Parse(body) as JsonObject;
            var tag = (release?["tag_name"]?.GetValue<string>() ?? "").Trim().TrimStart('v', 'V');
            if (tag.Length == 0) throw new Exception("No release found.");
            var page = release?["html_url"]?.GetValue<string>() ?? "";
            var asset = "";
            var manifestUrl = "";
            var signatureUrl = "";
            if (release?["assets"] is JsonArray array)
                foreach (var item in array.OfType<JsonObject>())
                {
                    var name = item["name"]?.GetValue<string>() ?? "";
                    var url = item["browser_download_url"]?.GetValue<string>() ?? "";
                    if (name == AssetName()) asset = url;
                    else if (name == ManifestName) manifestUrl = url;
                    else if (name == SignatureName) signatureUrl = url;
                }
            if (IsNewer(tag, Current))
            {
                Update = new UpdateAvailable { Version = tag, Url = asset, Page = page, ManifestUrl = manifestUrl, SignatureUrl = signatureUrl };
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

    /// <summary>Authenticates the release manifest and verifies the downloaded installer before starting a silent install and a
    /// tiny watcher that reopens Vast Monitor once the installer exits. Returns true when handoff began.</summary>
    public async Task<bool> InstallAsync()
    {
        if (Installing || Update is not { } update || !update.CanInstall) return false;
        Installing = true;
        var work = Path.Combine(Path.GetTempPath(), "VastMonitorUpdate-" + Guid.NewGuid().ToString("N"));
        try
        {
            Directory.CreateDirectory(work);
            Message = "Authenticating release…";
            var manifest = await ReadUpdateBytesAsync(http, update.ManifestUrl, 1024 * 1024);
            var signature = await ReadUpdateBytesAsync(http, update.SignatureUrl, 1024 * 1024);
            var expected = VerifyManifest(manifest, signature, Convert.FromBase64String(ReleasePublicKey), update.Version, AssetName());
            Message = $"Downloading Vast Monitor {update.Version}…";
            var file = Path.Combine(work, AssetName());
            using (var response = await download.GetAsync(update.Url, HttpCompletionOption.ResponseHeadersRead))
            {
                response.EnsureSuccessStatusCode();
                if (response.Content.Headers.ContentLength is long declared && declared > expected.Size)
                    throw new InvalidDataException("Release asset size mismatch.");
                await using var output = File.Create(file);
                await using var input = await response.Content.ReadAsStreamAsync();
                var chunk = new byte[64 * 1024];
                long total = 0;
                int read;
                while ((read = await input.ReadAsync(chunk)) > 0)
                {
                    total += read;
                    if (total > expected.Size) throw new InvalidDataException("Release asset size mismatch.");
                    await output.WriteAsync(chunk.AsMemory(0, read));
                }
            }
            Message = "Verifying download…";
            await VerifyFileAsync(file, expected);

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
