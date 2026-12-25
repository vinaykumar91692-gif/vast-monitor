using System.Globalization;
using System.Net.Http;
using System.Net.Security;
using System.Net.Sockets;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace VastMonitor;

public sealed class GpuReading
{
    public string Id = "", Name = "";
    public double? U, Temp, HotspotTemp, MemoryTemp, P, Mu, Mt;
    public double? HotspotDelta => HotspotTemp is { } hotspot && Temp is { } core ? hotspot - core : null;
}

public sealed class ContainerInfo
{
    public string Name = "", Image = "", Status = "", Health = "";
    public double? Cpu, Memory, Sent, Received;
}

public sealed class Reading
{
    public string Name = "";
    public DateTime Time;
    public double? Cpu, RamPct, RamUsed, RamTotal, CacheUsed, DiskPct, DiskUsed, DiskTotal, DiskRead, DiskWrite, NetTx, NetRx, GpuTemp, GpuPeak, Power;
    public double? SwapUsed, SwapTotal;
    public double? Load1, Load5, Load15;
    public List<GpuReading> Gpus = new();
    public List<ContainerInfo> Containers = new();
    public string DockerStatus = "";
    public string DockerMetadataStatus = "";
    public Dictionary<string, double> Temps = new();
    public Dictionary<string, double> Fans = new();
}

public sealed class PowerGpu
{
    public int Index;
    public string Name = "";
    public double Limit, DefaultLimit, Min, Max;
    public double? Draw;
}

public sealed class PowerInfo
{
    public bool Control;
    public string Reason = "";
    public List<PowerGpu> Gpus = new();
}

public sealed class FanInfo
{
    public string Id = "", Title = "", Detail = "", Mode = "read";
    public double? Percent, Min, Max, Rpm;
}

public sealed class FansInfo
{
    public bool Control;
    public string Reason = "";
    public List<FanInfo> Fans = new();
}

public sealed class HostException : Exception
{
    public HostException(string message) : base(message) { }
}

/// <summary>Reads a host running the Vast Monitor agent over pinned HTTPS.</summary>
public sealed class HostClient
{
    public HostInfo Info { get; }
    string _token = "";

    HttpClient? _http;

    HostClient(HostInfo info) { Info = info; }

    public static async Task<HostClient> ConnectAsync(HostInfo info, string password)
    {
        var client = new HostClient(info);
        if (info.Source != "agent" || !ValidFingerprint(info.Fingerprint))
            throw new HostException("Confirm the host ID before connecting.");
        await client.ConnectAgentAsync(password);
        return client;
    }

    public static async Task<HostClient> RestoreAsync(HostInfo info)
    {
        if (info.Source != "agent" || !ValidFingerprint(info.Fingerprint))
            throw new HostException("Confirm the host ID before connecting.");
        if (info.CredentialFormat == "password") return await ConnectAsync(info, info.Secret);
        if (info.CredentialFormat != "token-v1")
            throw new HostException("The saved agent credential format is unsupported. Reconnect this host.");
        if (info.Secret.Length != 64 || !info.Secret.All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f' or >= 'A' and <= 'F'))
            throw new HostException("The saved agent credential is invalid. Reconnect this host.");
        var client = CreateRestored(info);
        await client.VerifyConnectionAsync();
        return client;
    }

    public static HostClient CreateRestored(HostInfo info)
    {
        if (info.Source != "agent" || !ValidFingerprint(info.Fingerprint))
            throw new HostException("Confirm the host ID before connecting.");
        if (info.CredentialFormat != "token-v1")
            throw new HostException("The saved agent credential format is unsupported. Reconnect this host.");
        if (info.Secret.Length != 64 || !info.Secret.All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f' or >= 'A' and <= 'F'))
            throw new HostException("The saved agent credential is invalid. Reconnect this host.");
        return new HostClient(info) { _token = info.Secret.ToLowerInvariant() };
    }

    // ---------- Direct agent ----------

    static bool ValidFingerprint(string value) => value.Length == 64 && value.All(Uri.IsHexDigit);

    // Discovery sends no HTTP request or credentials; the result is untrusted until
    // the user compares it with the ID displayed on the host.
    public static async Task<string> DiscoverFingerprintAsync(string ip, int port)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        using var tcp = new TcpClient();
        await tcp.ConnectAsync(ip, port, timeout.Token);
        string? observed = null;
        using var tls = new SslStream(tcp.GetStream(), false, (_, cert, _, _) =>
        {
            if (cert == null) return false;
            observed = Convert.ToHexString(SHA256.HashData(cert.GetRawCertData())).ToLowerInvariant();
            return true; // Discovery only: no application data is sent on this stream.
        });
        await tls.AuthenticateAsClientAsync(new SslClientAuthenticationOptions { TargetHost = ip }, timeout.Token);
        return observed ?? throw new HostException("The host did not provide a certificate.");
    }

    HttpClient AgentHttp()
    {
        if (_http != null) return _http;
        var expected = Convert.FromHexString(Info.Fingerprint); // snapshot, never mutable during requests
        var handler = new HttpClientHandler
        {
            AllowAutoRedirect = false,
            UseProxy = false,
            ServerCertificateCustomValidationCallback = (_, cert, _, _) => cert != null &&
                CryptographicOperations.FixedTimeEquals(SHA256.HashData(cert.RawData), expected)
        };
        _http = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(10) };
        return _http;
    }

    async Task<JsonNode?> AgentSendAsync(HttpMethod method, string path, JsonObject? body)
    {
        var http = AgentHttp();
        using var req = new HttpRequestMessage(method, $"https://{Info.Ip}:{Info.Port}/v1/{path}");
        req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        if (path != "auth")
        {
            if (_token == "") throw new HostException("Agent credentials are required.");
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", _token);
        }
        if (body != null) req.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
        using var resp = await http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead);
        if (resp.StatusCode == System.Net.HttpStatusCode.Unauthorized) throw new HostException("The agent rejected the saved credentials. Check the password.");
        if (resp.StatusCode == System.Net.HttpStatusCode.ServiceUnavailable) throw new HostException("The agent is waiting for its first reading. Try again shortly.");
        string text;
        try { text = await HttpBody.ReadTextAsync(resp.Content); }
        catch (InvalidDataException) { throw new HostException("The host returned an oversized response."); }
        if (!resp.IsSuccessStatusCode)
        {
            if (resp.StatusCode == System.Net.HttpStatusCode.NotFound && path is "power" or "fans")
                throw new HostException("Update the agent on this host to control power and fans.");
            var message = "";
            try { message = Json.Text(Json.Field(JsonNode.Parse(text), "error")); } catch (System.Text.Json.JsonException) { }
            throw new HostException(string.IsNullOrEmpty(message) ? $"The agent returned HTTP {(int)resp.StatusCode}." : message);
        }
        var node = JsonNode.Parse(text);
        if (node is not JsonObject o || Json.Num(o["version"]) != 1) throw new HostException("The host returned an unsupported agent response.");
        return node;
    }

    async Task<JsonNode?> AgentGetAsync(string path) => await AgentSendAsync(HttpMethod.Get, path, null);

    static PowerInfo ParsePower(JsonNode? node)
    {
        var info = new PowerInfo
        {
            Control = Json.Flag(Json.Field(node, "control")) == true,
            Reason = Json.Text(Json.Field(node, "reason")),
        };
        if (Json.Field(node, "gpus") is JsonArray gpus)
            foreach (var item in gpus.OfType<JsonObject>())
                info.Gpus.Add(new PowerGpu
                {
                    Index = (int)(Json.Num(Json.Field(item, "index")) ?? 0),
                    Name = Json.Text(Json.Field(item, "name")),
                    Limit = Json.Num(Json.Field(item, "limit")) ?? 0,
                    DefaultLimit = Json.Num(Json.Field(item, "default")) ?? 0,
                    Min = Json.Num(Json.Field(item, "min")) ?? 0,
                    Max = Json.Num(Json.Field(item, "max")) ?? 0,
                    Draw = Json.Num(Json.Field(item, "draw")),
                });
        return info;
    }

    static FansInfo ParseFans(JsonNode? node)
    {
        var info = new FansInfo
        {
            Control = Json.Flag(Json.Field(node, "control")) == true,
            Reason = Json.Text(Json.Field(node, "reason")),
        };
        if (Json.Field(node, "fans") is JsonArray fans)
            foreach (var item in fans.OfType<JsonObject>())
            {
                var id = Json.Text(Json.Field(item, "id"));
                if (id.Length == 0) continue;
                info.Fans.Add(new FanInfo
                {
                    Id = id,
                    Title = Json.Text(Json.Field(item, "title")),
                    Detail = Json.Text(Json.Field(item, "detail")),
                    Mode = Json.Text(Json.Field(item, "mode")),
                    Percent = Json.Num(Json.Field(item, "percent")),
                    Min = Json.Num(Json.Field(item, "min")) ?? 0,
                    Max = Json.Num(Json.Field(item, "max")) ?? 100,
                    Rpm = Json.Num(Json.Field(item, "rpm")),
                });
            }
        return info;
    }

    public async Task<PowerInfo> PowerAsync() => ParsePower(await AgentSendAsync(HttpMethod.Get, "power", null));

    public async Task<PowerInfo> SetPowerAsync(int index, double? watts, bool reset)
    {
        var body = new JsonObject { ["index"] = index };
        if (reset) body["default"] = true;
        else body["watts"] = Math.Round(watts ?? 0);
        return ParsePower(await AgentSendAsync(HttpMethod.Post, "power", body));
    }

    public async Task<FansInfo> FansAsync() => ParseFans(await AgentSendAsync(HttpMethod.Get, "fans", null));

    public async Task<FansInfo> SetFanAsync(JsonObject body) => ParseFans(await AgentSendAsync(HttpMethod.Post, "fans", body));

    async Task ConnectAgentAsync(string password)
    {
        if (string.IsNullOrEmpty(password)) throw new HostException("Enter the agent password.");
        var normalized = password.Normalize(NormalizationForm.FormC);
        try
        {
            var auth = await AgentSendAsync(HttpMethod.Post, "auth", new JsonObject { ["password"] = normalized });
            var salt = Json.Text(Json.Field(auth, "salt"));
            if (salt.Length != 64 || !salt.All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f'))
                throw new HostException("The host returned an invalid agent authentication response.");
            var bytes = Encoding.UTF8.GetBytes(normalized);
            try { _token = Convert.ToHexString(Rfc2898DeriveBytes.Pbkdf2(bytes, Convert.FromHexString(salt), 600000, HashAlgorithmName.SHA256, 32)).ToLowerInvariant(); }
            finally { CryptographicOperations.ZeroMemory(bytes); }
            await VerifyConnectionAsync();
            Info.Secret = _token;
            Info.CredentialFormat = "token-v1";
        }
        catch (HttpRequestException) { throw new HostException("Couldn’t verify the agent certificate or connect. Check the host ID and network."); }
        catch (TaskCanceledException) { throw new HostException("Couldn’t read the agent. Check the host, port and network connection."); }
    }

    async Task VerifyConnectionAsync()
    {
        try { await AgentGetAsync("latest"); }
        catch (HttpRequestException) { throw new HostException("Couldn’t verify the agent certificate or connect. Check the host ID and network."); }
        catch (TaskCanceledException) { throw new HostException("Couldn’t read the agent. Check the host, port and network connection."); }
    }

    // ---------- Reading ----------

    public async Task<Reading> LatestAsync()
    {
        var data = await AgentGetAsync("latest");
        var sample = Json.Field(data, "sample");
        var reading = ParseReading(sample, "Linux host");
        if (reading == null) throw new HostException("The agent reading is missing or its clock differs from this PC.");
        reading.Name = string.IsNullOrEmpty(Info.Name) ? reading.Name : Info.Name;
        return reading;
    }

    public async Task<List<Reading>> HistoryAsync()
    {
        var list = new List<Reading>();
        var data = await AgentGetAsync("history");
        if (Json.Field(data, "samples") is JsonArray samples)
            for (var i = 0; i < samples.Count && i < 61; i++)
            {
                var r = ParseReading(samples[i], string.IsNullOrEmpty(Info.Name) ? "Linux host" : Info.Name);
                if (r != null) list.Add(r);
            }
        return list;
    }

    static Reading? ParseReading(JsonNode? sample, string name)
    {
        if (sample is not JsonObject s) return null;
        JsonNode statsNode = s;
        var created = Json.Num(Json.Field(s, "created"));
        if (statsNode["stats"] is JsonObject inner) { statsNode = inner; }
        if (statsNode is not JsonObject stats) return null;
        var r = new Reading { Name = name, Time = created is > 0 ? DateTimeOffset.FromUnixTimeSeconds((long)created.Value).UtcDateTime : DateTime.UtcNow };
        r.DockerStatus = Json.Text(Json.Field(stats, "docker_status"));
        r.DockerMetadataStatus = Json.Text(Json.Field(stats, "docker_metadata_status"));
        r.Cpu = Json.Num(Json.Field(stats, "cpu"));
        r.RamPct = Json.Num(Json.Field(stats, "mp"));
        r.DiskPct = Json.Num(Json.Field(stats, "dp"));
        if (Json.Field(stats, "mem") is JsonArray mem && mem.Count >= 2)
        {
            r.RamTotal = (Json.Num(mem[0]) ?? 0) / 1073741824.0;
            r.RamUsed = (Json.Num(mem[1]) ?? 0) / 1073741824.0;
        }
        else { r.RamUsed = Json.Num(Json.Field(stats, "mu")); r.RamTotal = Json.Num(Json.Field(stats, "m")); }
        if (Json.Field(stats, "b") is JsonArray b && b.Count >= 2)
        {
            r.NetTx = (Json.Num(b[0]) ?? 0) / 1e6;
            r.NetRx = (Json.Num(b[1]) ?? 0) / 1e6;
        }
        else { r.NetTx = Json.Num(Json.Field(stats, "ns")); r.NetRx = Json.Num(Json.Field(stats, "nr")); }
        if (Json.Field(stats, "la") is JsonArray la && la.Count >= 3)
        {
            r.Load1 = Json.Num(la[0]); r.Load5 = Json.Num(la[1]); r.Load15 = Json.Num(la[2]);
        }
        r.DiskTotal = Json.Num(Json.Field(stats, "d"));
        r.DiskUsed = Json.Num(Json.Field(stats, "du"));
        r.CacheUsed = Json.Num(Json.Field(stats, "mc")) is { } cache ? cache / 1073741824.0 : null;
        if (Json.Field(stats, "dio") is JsonArray dio && dio.Count >= 2)
        {
            r.DiskRead = (Json.Num(dio[0]) ?? 0) / 1e6;
            r.DiskWrite = (Json.Num(dio[1]) ?? 0) / 1e6;
        }
        if (Json.Field(stats, "swap") is JsonArray swap && swap.Count >= 2)
        {
            r.SwapTotal = (Json.Num(swap[0]) ?? 0) / 1073741824.0;
            r.SwapUsed = (Json.Num(swap[1]) ?? 0) / 1073741824.0;
        }
        else { r.SwapTotal = Json.Num(Json.Field(stats, "s")); r.SwapUsed = Json.Num(Json.Field(stats, "su")); }
        var temps = Json.Field(stats, "t") as JsonObject;
        if (temps != null)
            foreach (var kv in temps)
            {
                if (r.Temps.Count >= 256) break;
                if (Json.Num(kv.Value) is { } tv && !double.IsNaN(tv)) r.Temps[kv.Key] = tv;
            }
        if (Json.Field(stats, "f") is JsonObject fans)
            foreach (var kv in fans)
            {
                if (r.Fans.Count >= 256) break;
                if (Json.Num(kv.Value) is { } fv && !double.IsNaN(fv)) r.Fans[kv.Key] = fv;
            }
        if (Json.Field(stats, "g") is JsonObject gpus)
        {
            var nameCounts = new Dictionary<string, int>();
            foreach (var kv in gpus)
                if (kv.Value is JsonObject item) { var n = Json.Text(Json.Field(item, "n")); nameCounts[n] = nameCounts.GetValueOrDefault(n) + 1; }
            foreach (var kv in gpus.OrderBy(k => k.Key, StringComparer.OrdinalIgnoreCase))
            {
                if (r.Gpus.Count >= 64) break;
                if (kv.Value is not JsonObject g) continue;
                var gpu = new GpuReading
                {
                    Id = kv.Key, Name = Json.Text(Json.Field(g, "n")),
                    U = Json.Num(Json.Field(g, "u")), Mu = Json.Num(Json.Field(g, "mu")), Mt = Json.Num(Json.Field(g, "mt")),
                    P = Json.Num(Json.Field(g, "p")), Temp = Json.Num(Json.Field(g, "temp")),
                    HotspotTemp = Json.Num(Json.Field(g, "hotspot_temp")), MemoryTemp = Json.Num(Json.Field(g, "memory_temp"))
                };
                if (gpu.Temp == null && temps != null)
                {
                    gpu.Temp = Json.Num(Json.Field(temps, "GPU " + kv.Key));
                    // Some agents report one sensor per model name (e.g. "GPU": 72) instead of per index.
                    if (gpu.Temp == null && nameCounts.GetValueOrDefault(gpu.Name) == 1) gpu.Temp = Json.Num(Json.Field(temps, gpu.Name));
                }
                r.Gpus.Add(gpu);
            }
        }
        var gpuTemps = r.Gpus.Where(g => g.Temp.HasValue).Select(g => g.Temp!.Value).ToList();
        if (gpuTemps.Count > 0) r.GpuTemp = gpuTemps.Max();
        var gpuU = r.Gpus.Where(g => g.U.HasValue).Select(g => g.U!.Value).ToList();
        if (gpuU.Count > 0) r.GpuPeak = gpuU.Max();
        var powers = r.Gpus.Where(g => g.P.HasValue).Select(g => g.P!.Value).ToList();
        if (powers.Count > 0) r.Power = powers.Sum();
        // Direct agent container list.
        if (Json.Field(s, "container") is JsonArray cs)
        {
            foreach (var c in cs.OfType<JsonObject>())
            {
                if (r.Containers.Count >= 256) break;
                var info = new ContainerInfo
                {
                    Name = Json.Text(Json.Field(c, "n")), Cpu = Json.Num(Json.Field(c, "c")),
                    Memory = Json.Num(Json.Field(c, "m")) is { } mib ? mib * 1048576.0 : null,
                    Image = Json.Text(Json.Field(c, "i")), Status = Json.Text(Json.Field(c, "s")),
                    Health = Json.Text(Json.Field(c, "h"))
                };
                if (Json.Field(c, "b") is JsonArray cb && cb.Count >= 2)
                {
                    info.Sent = (Json.Num(cb[0]) ?? 0) / 1e6;
                    info.Received = (Json.Num(cb[1]) ?? 0) / 1e6;
                }
                r.Containers.Add(info);
            }
        }
        return r;
    }
}
