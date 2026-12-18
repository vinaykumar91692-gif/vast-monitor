using System.Net.Http;
using System.Text.Json.Nodes;

namespace VastMonitor;

public sealed class UpdateAvailable
{
    public string Version = "";
    public string Url = "";
    public string Page = "";
}

/// <summary>Settings → Updates: compares the installed version with the latest release published on GitHub.</summary>
public sealed class UpdateChecker
{
    public const string Repo = "vinaykumar91692-gif/vast-monitor";
    public bool Checking;
    public string? Message;
    public UpdateAvailable? Update;

    public static string Current => typeof(UpdateChecker).Assembly.GetName().Version?.ToString(3) ?? "0.0.0";

    static readonly HttpClient http = CreateClient();
    static HttpClient CreateClient()
    {
        var client = new HttpClient { Timeout = TimeSpan.FromSeconds(12) };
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
        if (Checking) return;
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
            if (release?["assets"] is JsonArray array)
                foreach (var item in array.OfType<JsonObject>())
                    if ((item["name"]?.GetValue<string>() ?? "") == AssetName())
                        asset = item["browser_download_url"]?.GetValue<string>() ?? asset;
            if (IsNewer(tag, Current))
            {
                Update = new UpdateAvailable { Version = tag, Url = asset, Page = page };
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
}
