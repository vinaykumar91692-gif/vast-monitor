using System.Globalization;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace VastMonitor;

public sealed class GpuReading
{
    public string Id = "", Name = "";
    public double? U, Temp, P, Mu, Mt;
}

public sealed class ContainerInfo
{
    public string Name = "";
    public double? Cpu, Memory;
}

public sealed class Reading
{
    public string Name = "";
    public DateTime Time;
    public double? Cpu, RamPct, RamUsed, RamTotal, DiskPct, DiskUsed, DiskTotal, NetTx, NetRx, GpuTemp, GpuPeak, Power;
    public double? Load1, Load5, Load15;
    public List<GpuReading> Gpus = new();
    public List<ContainerInfo> Containers = new();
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
    public string Id = "", Kind = "", Title = "", Detail = "", Mode = "read";
    public double? Percent, Min, Max, Rpm;
    public string? Role, RoleSaved, RoleAuto;
    public bool Controllable => Kind != "rpm";
}

public sealed class FansInfo
{
    public bool Control, ExclusiveFanRoles;
    public string Reason = "";
    public List<FanInfo> Fans = new();
}

public sealed class HostException : Exception
{
    public HostException(string message) : base(message) { }
}

/// <summary>Reads a host running the Vast Monitor Linux agent (direct HTTPS) or a Beszel Hub.</summary>
public sealed class HostClient
{
    public HostInfo Info { get; }
    string _token = "";

    HttpClient? _http;
    HttpClient? _beszel;
    string _beszelSystem = "";

    HostClient(HostInfo info) { Info = info; }

    public static async Task<HostClient> ConnectAsync(HostInfo info, string password)
    {
        var client = new HostClient(info);
        if (info.Source == "beszel") await client.ConnectBeszelAsync(password);
        else await client.ConnectAgentAsync(password);
        return client;
    }

    // ---------- Direct agent ----------

    string? _observed;

    HttpClient AgentHttp(bool forAuth)
    {
        if (_http != null) return _http;
        var handler = new HttpClientHandler
        {
            ServerCertificateCustomValidationCallback = (_, cert, _, _) =>
            {
                if (cert != null) _observed = Convert.ToHexString(SHA256.HashData(cert.RawData)).ToLowerInvariant();
                return true;
            }
        };
        _http = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(10) };
        return _http;
    }

    async Task<JsonNode?> AgentSendAsync(HttpMethod method, string path, JsonObject? body)
    {
        var http = AgentHttp(false);
        using var req = new HttpRequestMessage(method, $"https://{Info.Ip}:{Info.Port}/v1/{path}");
        req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        if (_token != "") req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", _token);
        if (body != null) req.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
        using var resp = await http.SendAsync(req);
        if (resp.StatusCode == System.Net.HttpStatusCode.Unauthorized) throw new HostException("The agent rejected the saved credentials. Check the password.");
        if (resp.StatusCode == System.Net.HttpStatusCode.ServiceUnavailable) throw new HostException("The agent is waiting for its first reading. Try again shortly.");
        var text = await resp.Content.ReadAsStringAsync();
        if (!resp.IsSuccessStatusCode)
        {
            if (resp.StatusCode == System.Net.HttpStatusCode.NotFound && path is "power" or "fans")
                throw new HostException("Update the agent on this host to control power and fans.");
            var message = "";
            try { message = Json.Text(Json.Field(JsonNode.Parse(text), "error")); } catch (System.Text.Json.JsonException) { }
            throw new HostException(string.IsNullOrEmpty(message) ? $"The agent returned HTTP {(int)resp.StatusCode}." : message);
        }
        var node = JsonNode.Parse(text);
        if (node is not JsonObject o || (int?)Json.Num(o["version"]) != 1) throw new HostException("The host returned an unsupported agent response.");
        if (_observed != null && Info.Fingerprint != "" && !string.Equals(_observed, Info.Fingerprint, StringComparison.OrdinalIgnoreCase))
            throw new HostException("The agent certificate changed. Edit the connection and verify the new fingerprint.");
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
            ExclusiveFanRoles = Json.Flag(Json.Field(node, "exclusive_fan_roles")) == true,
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
                    Kind = Json.Text(Json.Field(item, "kind")),
                    Title = Json.Text(Json.Field(item, "title")),
                    Detail = Json.Text(Json.Field(item, "detail")),
                    Mode = Json.Text(Json.Field(item, "mode")),
                    Percent = Json.Num(Json.Field(item, "percent")),
                    Min = Json.Num(Json.Field(item, "min")) ?? 0,
                    Max = Json.Num(Json.Field(item, "max")) ?? 100,
                    Rpm = Json.Num(Json.Field(item, "rpm")),
                    Role = (Json.Field(item, "role") as JsonValue)?.TryGetValue<string>(out var role) == true ? role : null,
                    RoleSaved = (Json.Field(item, "role_saved") as JsonValue)?.TryGetValue<string>(out var saved) == true ? saved : null,
                    RoleAuto = (Json.Field(item, "role_auto") as JsonValue)?.TryGetValue<string>(out var autoRole) == true ? autoRole : null,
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
        JsonNode? auth;
        try { auth = await AgentGetAsync("auth"); }
        catch (HttpRequestException) { throw new HostException("Couldn’t read the agent. Check the host, port and network connection."); }
        catch (TaskCanceledException) { throw new HostException("Couldn’t read the agent. Check the host, port and network connection."); }
        var salt = Json.Text(Json.Field(auth, "salt"));
        if (salt.Length != 64 || !salt.All(Uri.IsHexDigit)) throw new HostException("The host did not provide valid agent authentication information.");
        if (Info.Fingerprint == "") Info.Fingerprint = _observed ?? "";
        else if (_observed != null && !string.Equals(_observed, Info.Fingerprint, StringComparison.OrdinalIgnoreCase))
            throw new HostException("The host certificate changed. Confirm the host ID again.");
        if (password.Length == 64 && password.All(Uri.IsHexDigit))
        {
            // Already a derived agent token (saved by the macOS app or an earlier run).
            _token = password.ToLowerInvariant();
        }
        else if (password.Length > 0)
        {
            var hash = Rfc2898DeriveBytes.Pbkdf2(Encoding.UTF8.GetBytes(password), Convert.FromHexString(salt), 600000, HashAlgorithmName.SHA256, 32);
            _token = Convert.ToHexString(hash).ToLowerInvariant();
        }
    }

    // ---------- Beszel ----------

    HttpClient BeszelHttp()
    {
        if (_beszel != null) return _beszel;
        _beszel = new HttpClient { Timeout = TimeSpan.FromSeconds(10) };
        return _beszel;
    }

    async Task<JsonNode?> BeszelAsync(string path, string? token = null, JsonObject? credentials = null, string? query = null)
    {
        var http = BeszelHttp();
        var url = $"http://{Info.Ip}:{Info.Port}/api/collections/{path}";
        if (!string.IsNullOrEmpty(query)) url += "?" + query;
        using var req = new HttpRequestMessage(credentials != null ? HttpMethod.Post : HttpMethod.Get, url);
        req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        // Beszel (PocketBase) expects the raw token, not a "Bearer" prefix.
        if (!string.IsNullOrEmpty(token)) req.Headers.TryAddWithoutValidation("Authorization", token);
        else if (!string.IsNullOrEmpty(_token)) req.Headers.TryAddWithoutValidation("Authorization", _token);
        if (credentials != null) req.Content = new StringContent(credentials.ToJsonString(), Encoding.UTF8, "application/json");
        using var resp = await http.SendAsync(req);
        if (resp.StatusCode is System.Net.HttpStatusCode.BadRequest or System.Net.HttpStatusCode.Unauthorized or System.Net.HttpStatusCode.Forbidden)
            throw new HostException(credentials != null ? "Beszel rejected sign-in. Check the email and password or use a user token." : "Beszel denied this request. Check access to the selected system or reconnect.");
        if (!resp.IsSuccessStatusCode) throw new HostException($"Beszel returned HTTP {(int)resp.StatusCode}. Check your Hub and try again.");
        var body = await resp.Content.ReadAsStringAsync();
        return JsonNode.Parse(body);
    }

    async Task ConnectBeszelAsync(string password)
    {
        var token = password.Trim();
        if (token == "")
        {
            if (Info.Email == "" || password == "") throw new HostException("Enter your Beszel email and password or a user token.");
            var auth = await BeszelAsync("users/auth-with-password", credentials: new JsonObject { ["identity"] = Info.Email, ["password"] = password });
            token = Json.Text(Json.Field(auth, "token"));
        }
        if (token.Length is < 8 or > 4096 || token.Any(c => c < '!' || c > '~')) throw new HostException("Beszel requires a valid user token.");
        _token = token;
        var filter = Uri.EscapeDataString("name=" + System.Text.Json.JsonSerializer.Serialize(Info.Name));
        var systems = await BeszelAsync("systems/records", _token, query: $"filter={filter}&perPage=2&fields=id,name,status,updated,info");
        if (Json.Field(systems, "items") is not JsonArray items || items.Count != 1 || Json.Text(Json.Field(items[0], "name")) != Info.Name)
            throw new HostException("Beszel must show exactly one matching system. Check its name and your account access.");
        _beszelSystem = Json.Text(Json.Field(items[0], "id"));
    }

    // ---------- Reading ----------

    public async Task<Reading> LatestAsync()
    {
        if (Info.Source == "beszel") return await BeszelLatestAsync();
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
        if (Info.Source == "beszel") return await BeszelHistoryAsync();
        var data = await AgentGetAsync("history");
        if (Json.Field(data, "samples") is JsonArray samples)
            foreach (var s in samples)
            {
                var r = ParseReading(s, string.IsNullOrEmpty(Info.Name) ? "Linux host" : Info.Name);
                if (r != null) list.Add(r);
            }
        return list;
    }

    async Task<List<Reading>> BeszelHistoryAsync()
    {
        var list = new List<Reading>();
        foreach (var rec in (await BeszelStatsAsync(61)).OrderBy(r => r.time))
        {
            var r = ParseReading(rec.stats, Info.Name);
            if (r == null) continue;
            r.Name = Info.Name;
            r.Time = rec.time;
            list.Add(r);
        }
        return list;
    }

    async Task<Reading> BeszelLatestAsync()
    {
        var records = await BeszelStatsAsync(1);
        if (records.Count == 0) throw new HostException("No one-minute samples returned.");
        var reading = ParseReading(records[0].stats, Info.Name);
        if (reading == null) throw new HostException("Beszel returned an unexpected sample.");
        reading.Name = Info.Name;
        reading.Time = records[0].time;
        try
        {
            reading.Containers = await BeszelContainersAsync();
        }
        catch (HostException) { /* container stats are optional */ }
        return reading;
    }

    async Task<List<ContainerInfo>> BeszelContainersAsync()
    {
        var list = new List<ContainerInfo>();
        var filter = Uri.EscapeDataString($"system=\"{_beszelSystem}\" && type=\"1m\"");
        var data = await BeszelAsync("container_stats/records", _token, query: $"filter={filter}&sort=-created&perPage=1&fields=stats,created");
        if (Json.Field(data, "items") is not JsonArray items || items.Count == 0) return list;
        if (items[0] is not JsonObject first || first["stats"] is not JsonArray rows) return list;
        foreach (var row in rows)
        {
            if (row is not JsonObject c) continue;
            var name = Json.Text(Json.Field(c, "n"));
            if (name.Length > 0) list.Add(new ContainerInfo { Name = name, Cpu = Json.Num(Json.Field(c, "c")), Memory = Json.Num(Json.Field(c, "m")) });
        }
        return list;
    }

    async Task<List<(JsonObject stats, DateTime time)>> BeszelStatsAsync(int perPage)
    {
        var result = new List<(JsonObject stats, DateTime time)>();
        var filter = Uri.EscapeDataString($"system=\"{_beszelSystem}\" && type=\"1m\"");
        var data = await BeszelAsync("system_stats/records", _token, query: $"filter={filter}&sort=-created&perPage={perPage}&fields=stats,created");
        if (Json.Field(data, "items") is not JsonArray items) return result;
        foreach (var item in items)
        {
            if (item is not JsonObject row || row["stats"] is not JsonObject stats) continue;
            var created = Json.Text(Json.Field(row, "created"));
            var time = DateTime.TryParse(created, CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal, out var parsed) ? parsed : DateTime.UtcNow;
            result.Add((stats, time));
        }
        return result;
    }

    static Reading? ParseReading(JsonNode? sample, string name)
    {
        if (sample is not JsonObject s) return null;
        JsonNode statsNode = s;
        var created = Json.Num(Json.Field(s, "created"));
        if (statsNode["stats"] is JsonObject inner) { statsNode = inner; }
        if (statsNode is not JsonObject stats) return null;
        var r = new Reading { Name = name, Time = created is > 0 ? DateTimeOffset.FromUnixTimeSeconds((long)created.Value).UtcDateTime : DateTime.UtcNow };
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
        var temps = Json.Field(stats, "t") as JsonObject;
        if (Json.Field(stats, "g") is JsonObject gpus)
        {
            var nameCounts = new Dictionary<string, int>();
            foreach (var kv in gpus)
                if (kv.Value is JsonObject item) { var n = Json.Text(Json.Field(item, "n")); nameCounts[n] = nameCounts.GetValueOrDefault(n) + 1; }
            foreach (var kv in gpus.OrderBy(k => k.Key, StringComparer.OrdinalIgnoreCase))
            {
                if (kv.Value is not JsonObject g) continue;
                var gpu = new GpuReading
                {
                    Id = kv.Key, Name = Json.Text(Json.Field(g, "n")),
                    U = Json.Num(Json.Field(g, "u")), Mu = Json.Num(Json.Field(g, "mu")), Mt = Json.Num(Json.Field(g, "mt")),
                    P = Json.Num(Json.Field(g, "p")), Temp = Json.Num(Json.Field(g, "temp"))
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
        // containers (Beszel container_stats uses lists; direct agent sample may include container list)
        if (Json.Field(s, "container") is JsonArray cs)
        {
            foreach (var c in cs.OfType<JsonObject>())
                r.Containers.Add(new ContainerInfo { Name = Json.Text(Json.Field(c, "n")), Cpu = Json.Num(Json.Field(c, "c")), Memory = Json.Num(Json.Field(c, "m")) });
        }
        return r;
    }
}
