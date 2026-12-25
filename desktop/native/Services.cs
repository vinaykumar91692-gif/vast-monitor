using System.Globalization;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace VastMonitor;

public sealed class Machine
{
    public string Id = "", Name = "", Model = "", Status = "", Verify = "", Location = "", Driver = "", Ip = "", Cpu = "",
        Motherboard = "", DiskModel = "", Occupancy = "";
    public int? N, Ports, Lanes, Cores, Threads;
    public double? Used, Temp, Reliability, Rate, Bid, Disk, Up, Down, Cuda, Flops, Vram, VramBandwidth, Memory,
        DiskTotal, DiskSpeed, PciGen, PciBandwidth, MinGpus, VolumeSize, VolumePrice, AvgHour, AvgDay, ClientEnd, Expiry;
    public bool? Online, Listed, Vms;
    public int Reports;
}

public sealed class Payout
{
    public string Id = "";
    public DateTime Date;
    public DateTime? Paid;
    public string Method = "";
    public double Amount;
}

public sealed class ContractRow
{
    public string Id = "", Type = "", State = "";
    public double? Gpus, End, Price, Disk, Day;
}

public sealed class ContractList
{
    public List<ContractRow> Items = new();
    public bool Partial;
}

public sealed class Snapshot
{
    public string Account = "";
    public double? Balance;
    public int Span = 30;
    public int First, Last;
    public List<Machine> Machines = new();
    public Dictionary<int, double[]> Days = new();
    public Dictionary<string, double[]> Hosts = new();
    public double[]? Summary;
    public Payout? NextPayout;
    public List<Payout> Payouts = new();
    public bool PayoutsChecked;
    public List<string> Errors = new();
    public DateTime? UpdatedAt;
}

public static class Json
{
    public static JsonNode? Field(JsonNode? node, string key)
        => node is JsonObject o && o.TryGetPropertyValue(key, out var v) ? v : null;

    public static string Text(JsonNode? n)
    {
        if (n is null) return "";
        if (n is JsonValue v)
        {
            if (v.TryGetValue<string>(out var s)) return s;
            if (v.TryGetValue<double>(out var d)) return d == Math.Floor(d) && Math.Abs(d) < 1e15 ? d.ToString("0", CultureInfo.InvariantCulture) : d.ToString("R", CultureInfo.InvariantCulture);
        }
        return n.ToJsonString().Trim('"');
    }

    public static double? Num(JsonNode? n)
    {
        if (n is JsonValue v)
        {
            if (v.TryGetValue<double>(out var d) && double.IsFinite(d)) return d;
            if (v.TryGetValue<string>(out var s) && double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out var p) && double.IsFinite(p)) return p;
        }
        return null;
    }

    public static bool? Flag(JsonNode? n)
    {
        if (n is JsonValue v)
        {
            if (v.TryGetValue<bool>(out var b)) return b;
            if (v.TryGetValue<double>(out var d)) return d != 0;
            if (v.TryGetValue<string>(out var s))
            {
                var t = s.Trim().ToLowerInvariant();
                if (t == "true" || t == "1") return true;
                if (t == "false" || t == "0" || t == "") return false;
            }
        }
        return null;
    }

    public static JsonNode? First(JsonNode? row, params string[] keys)
    {
        foreach (var k in keys) { var v = Field(row, k); if (v is not null && Text(v) != "") return v; }
        return null;
    }
}

public static class Money
{
    public static string Currency = "INR";
    public static double Rate = 92.09;
    public static string RateDate = "";

    public static bool Inr => Currency == "INR";
    public static double Convert(double v) => v * (Inr ? Rate : 1);

    public static string Fmt(double? usd, int digits = 2)
    {
        if (usd == null) return "—";
        var v = Convert(usd.Value);
        var culture = CultureInfo.GetCultureInfo(Inr ? "en-IN" : "en-US");
        return v.ToString("C" + digits, culture);
    }

    public static string Hourly(double? usd) => Fmt(usd, Inr ? 2 : 3);

}

public sealed class VastApi
{
    const string BaseUrl = "https://console.vast.ai/api/";
    readonly string baseUrl;
    readonly HttpClient http;

    public string Key { get; }

    public VastApi(string key, string? baseUrl = null)
    {
        Key = key;
        var configured = string.IsNullOrWhiteSpace(baseUrl) ? BaseUrl : baseUrl;
        this.baseUrl = configured.EndsWith('/') ? configured : configured + "/";
        var handler = new HttpClientHandler { AllowAutoRedirect = false };
        http = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(30) };
        http.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", key);
    }

    public async Task<JsonNode?> GetAsync(string path, string version = "v0", Dictionary<string, string>? query = null)
    {
        var url = baseUrl + version + "/" + path + "/";
        if (query is { Count: > 0 })
            url += "?" + string.Join("&", query.Select(kv => Uri.EscapeDataString(kv.Key) + "=" + Uri.EscapeDataString(kv.Value)));
        using var resp = await http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead);
        if ((int)resp.StatusCode is >= 300 and < 400)
            throw new Exception($"Vast.ai returned an unexpected redirect (HTTP {(int)resp.StatusCode}).");
        string body;
        try { body = await HttpBody.ReadTextAsync(resp.Content); }
        catch (InvalidDataException) { throw new Exception("Vast.ai returned an oversized response."); }
        if (!resp.IsSuccessStatusCode)
            throw new Exception(resp.StatusCode == System.Net.HttpStatusCode.Unauthorized ? "Vast.ai rejected the API key." : $"Vast.ai returned HTTP {(int)resp.StatusCode}.");
        return string.IsNullOrWhiteSpace(body) ? null : JsonNode.Parse(body);
    }

    public async Task<Snapshot> SnapshotAsync(int span)
    {
        var user = await GetAsync("users/current");
        var snapshot = new Snapshot { Account = Json.Text(Json.Field(user, "id")), Span = span, Balance = Json.Num(Json.Field(user, "balance")) };
        long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        snapshot.Last = (int)(now / 86400);
        snapshot.First = snapshot.Last - span + 1;
        if (string.IsNullOrEmpty(snapshot.Account)) throw new Exception("Account ID unavailable. Allow read access to the account.");

        try
        {
            var machines = await GetAsync("machines", "v0", new() { ["owner"] = "me", ["user_id"] = snapshot.Account });
            if (Json.Field(machines, "machines") is JsonArray arr)
                foreach (var row in arr) if (row is JsonObject) snapshot.Machines.Add(ParseMachine(row));
        }
        catch (Exception e) { snapshot.Errors.Add("Machines — " + e.Message); }

        try
        {
            var earn = await GetAsync($"users/{snapshot.Account}/machine-earnings", "v0",
                new() { ["owner"] = "me", ["sday"] = snapshot.First.ToString(), ["eday"] = snapshot.Last.ToString() });
            if (Json.Field(earn, "per_day") is JsonArray days)
                foreach (var row in days)
                {
                    if (row is not JsonObject) continue;
                    var day = EpochDay(Json.Field(row, "day"));
                    var v = Components(row);
                    if (day == null || v == null) continue;
                    if (day < snapshot.First || day > snapshot.Last) continue;
                    snapshot.Days[day.Value] = snapshot.Days.TryGetValue(day.Value, out var prior) ? Add(prior, v) : v;
                }
            if (Json.Field(earn, "per_machine") is JsonArray hosts)
                foreach (var row in hosts)
                {
                    if (row is not JsonObject) continue;
                    var id = Json.Text(Json.Field(row, "machine_id"));
                    var v = Components(row);
                    if (v == null || id == "") continue;
                    snapshot.Hosts[id] = snapshot.Hosts.TryGetValue(id, out var priorHost) ? Add(priorHost, v) : v;
                }
            if (Json.Field(earn, "summary") is JsonObject sum) snapshot.Summary = SummaryRow(sum);
            if (snapshot.Summary == null && snapshot.Days.Count > 0)
            {
                var total = new double[4];
                foreach (var v in snapshot.Days.Values) for (int i = 0; i < 4; i++) total[i] += v[i];
                snapshot.Summary = total;
            }
        }
        catch (Exception e) { snapshot.Errors.Add("Earnings — " + e.Message); }

        try
        {
            var (next, records) = await PayoutsAsync(span, now);
            snapshot.NextPayout = next;
            snapshot.Payouts = records;
            snapshot.PayoutsChecked = true;
        }
        catch (Exception e) { snapshot.Errors.Add("Payouts — " + e.Message); }

        snapshot.UpdatedAt = DateTime.UtcNow;
        return snapshot;
    }

    public async Task<ContractList> ContractsAsync(string machineId)
    {
        var result = await GetAsync($"machines/{machineId}/contracts");
        var list = new ContractList();
        if (Json.Field(result, "contracts") is not JsonArray arr) throw new Exception("Contract list unavailable.");
        foreach (var c in arr)
        {
            if (c is not JsonObject row) continue;
            var rental = Json.Text(Json.Field(row, "rental_type")).Trim();
            list.Items.Add(new ContractRow
            {
                Id = Json.Text(Json.Field(row, "contract_id")),
                Type = rental == "ondemand" ? "On-demand" : rental.Length == 0 ? "" : char.ToUpperInvariant(rental.Replace('_', ' ')[0]) + rental.Replace('_', ' ')[1..],
                State = Title(Json.Text(Json.Field(row, "state"))),
                Gpus = Json.Num(Json.Field(row, "num_gpus")),
                End = Date(Json.Field(row, "end_date")),
                Price = Json.Num(Json.Field(row, "gpu_price_dph")),
                Disk = Json.Num(Json.Field(row, "disk_size_gb")),
                Day = Json.Num(Json.Field(row, "earn_day"))
            });
        }
        list.Partial = Json.Flag(Json.Field(result, "truncated")) == true || Json.Flag(Json.Field(result, "billing_degraded")) == true
            || Json.Flag(Json.Field(result, "aggregation_degraded")) == true || (Json.Num(Json.Field(result, "omitted_count")) ?? 0) > 0;
        return list;
    }

    static string Title(string value)
    {
        var text = value.Trim().Replace('_', ' ');
        return text.Length == 0 ? "" : char.ToUpperInvariant(text[0]) + text[1..];
    }

    async Task<(Payout? next, List<Payout> records)> PayoutsAsync(int span, long now)
    {
        long start = Math.Max(0, now - span * 86400L);
        var filters = JsonSerializer.Serialize(new Dictionary<string, object> { ["when"] = new Dictionary<string, long> { ["gte"] = start, ["lte"] = now } });
        string? token = null;
        var tokens = new HashSet<string>();
        var records = new List<Payout>();
        Payout? next = null;
        for (int page = 0; page < 30; page++)
        {
            var q = new Dictionary<string, string> { ["select_filters"] = filters, ["latest_first"] = "true", ["limit"] = "100" };
            if (token != null) q["after_token"] = token;
            var data = await GetAsync("invoices", "v1", q);
            if (Json.Field(data, "results") is not JsonArray rows) throw new Exception("Check billing_read access.");
            foreach (var row in rows)
            {
                if (row is not JsonObject r) continue;
                if (Json.Text(Json.Field(r, "type")).ToLowerInvariant() != "payout") continue;
                var created = Json.Num(Json.Field(r, "start"));
                var amount = Json.Num(Json.Field(r, "amount"));
                if (created == null || created <= 0 || amount == null) continue;
                var meta = Json.Field(r, "metadata") as JsonObject;
                var source = (Json.Text(Json.Field(meta, "service")) is { Length: > 0 } svc ? svc : Json.Text(Json.Field(r, "source"))).Split('_')[0].ToLowerInvariant();
                var method = source == "paypal" ? "PayPal" : source.Length == 0 ? "Vast.ai" : char.ToUpperInvariant(source[0]) + source[1..];
                var end = Json.Num(Json.Field(r, "end"));
                var rec = new Payout
                {
                    Id = Json.Text(Json.Field(meta, "invoice_id")) is { Length: > 0 } inv ? inv : Json.Text(Json.Field(r, "id")),
                    Date = DateTimeOffset.FromUnixTimeSeconds((long)created.Value).UtcDateTime,
                    Paid = end is > 0 ? DateTimeOffset.FromUnixTimeSeconds((long)end.Value).UtcDateTime : null,
                    Method = method, Amount = amount.Value
                };
                records.Add(rec);
                if (end == null || end <= 0)
                {
                    if (next == null || rec.Date < next.Date)
                        next = new Payout { Date = rec.Date, Method = method, Amount = amount.Value };
                }
            }
            token = Json.Text(Json.Field(data, "next_token"));
            if (string.IsNullOrEmpty(token) || !tokens.Add(token)) break;
        }
        records.Sort((a, b) => b.Date.CompareTo(a.Date));
        return (next, records);
    }

    static int? EpochDay(JsonNode? n)
    {
        var v = Json.Num(n);
        if (v != null)
        {
            if (v > 1e11) v /= 1000;
            return (int)Math.Floor(v.Value > 1e8 ? v.Value / 86400 : v.Value);
        }
        var text = Json.Text(n);
        if (text.Length >= 10 && DateTime.TryParse(text[..10], CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var date))
            return (int)(date.Date - new DateTime(1970, 1, 1)).TotalDays;
        return null;
    }

    static double[] Add(double[] a, double[] b) => new[] { a[0] + b[0], a[1] + b[1], a[2] + b[2], a[3] + b[3] };

    static double[]? Components(JsonNode row)
    {
        double? g = Json.Num(Json.Field(row, "gpu_earn")), s = Json.Num(Json.Field(row, "sto_earn"));
        double? u = Json.Num(Json.Field(row, "bwu_earn")), d = Json.Num(Json.Field(row, "bwd_earn"));
        if (g == null && s == null && u == null && d == null) return null;
        return new[] { g ?? 0, s ?? 0, u ?? 0, d ?? 0 };
    }

    static double[]? SummaryRow(JsonNode row)
    {
        double? g = Json.Num(Json.Field(row, "total_gpu")), s = Json.Num(Json.Field(row, "total_stor"));
        double? u = Json.Num(Json.Field(row, "total_bwu")), d = Json.Num(Json.Field(row, "total_bwd"));
        if (g == null && s == null && u == null && d == null) return null;
        return new[] { g ?? 0, s ?? 0, u ?? 0, d ?? 0 };
    }

    static Machine ParseMachine(JsonNode row)
    {
        var m = new Machine { Id = Json.Text(Json.First(row, "id", "machine_id")) };
        if (m.Id == "") m.Id = "?";
        m.Name = Json.Text(Json.First(row, "hostname", "name", "label"));
        if (m.Name == "") m.Name = "Machine " + m.Id;
        m.Model = Json.Text(Json.Field(row, "gpu_name"));
        if (m.Model == "") m.Model = "Unknown GPU";
        var n = Json.Num(Json.Field(row, "num_gpus"));
        if (n is >= 0 and <= 1024) m.N = (int)n.Value;
        var used = Json.Num(Json.First(row, "num_gpus_rented", "rented_gpus", "gpu_rented_count"));
        m.Occupancy = Json.Text(Json.Field(row, "gpu_occupancy")).Trim();
        if (m.N != null && used == null)
        {
            var slots = new string(m.Occupancy.Where(c => !char.IsWhiteSpace(c) && c != ',' && c != '|').ToArray()).ToUpperInvariant();
            if (slots.Length == m.N && slots.All(c => "DIR_.-".Contains(c))) used = slots.Count(c => c is 'D' or 'I' or 'R');
            else if (slots.EndsWith("/" + m.N) && int.TryParse(slots.Split('/')[0], out var u)) used = u;
            else if (Json.Num(Json.Field(row, "num_gpus_available")) is { } avail) used = m.N - avail;
        }
        if (used != null && (m.N == null || used != Math.Floor(used.Value) || used < 0 || used > m.N)) used = null;
        m.Used = used;
        var rel = Json.Num(Json.First(row, "reliability2", "reliability"));
        if (rel is >= 0 and <= 1) rel *= 100;
        m.Reliability = rel;
        m.Online = Json.Flag(Json.First(row, "online", "is_online", "connected", "status"));
        if (m.Online == null && Json.Flag(Json.Field(row, "offline")) is { } off) m.Online = !off;
        var temps = Json.First(row, "gpu_max_cur_temp", "gpu_temp", "gpu_temps", "gpu_temperature", "gpu_temp_max");
        if (temps is JsonArray ta)
        {
            double? max = null;
            foreach (var t in ta) { var v = Json.Num(t); if (v is > 0 and < 160 && (max == null || v > max)) max = v; }
            m.Temp = max;
        }
        else m.Temp = Json.Num(temps);
        m.Location = Json.Text(Json.Field(row, "geolocation"));
        m.Rate = Json.Num(Json.Field(row, "listed_gpu_cost"));
        m.Bid = Json.Num(Json.Field(row, "min_bid_price"));
        m.Listed = Json.Flag(Json.First(row, "is_listed", "listed"));
        if (m.Listed == null && m.Rate != null) m.Listed = m.Rate > 0;
        m.Status = m.Online == false ? "Offline" : m.Used == null ? (m.Online == true ? "Online" : "Unknown")
            : m.Used == 0 ? "Idle" : m.Used == m.N ? "Rented" : "Partial";
        m.Verify = Json.Text(Json.Field(row, "verification"));
        m.Reports = (int)(Json.Num(Json.Field(row, "num_reports")) ?? 0);
        m.Disk = Json.Num(Json.Field(row, "disk_space"));
        m.Driver = Json.Text(Json.Field(row, "driver_version"));
        m.Up = Json.Num(Json.Field(row, "inet_up"));
        m.Down = Json.Num(Json.Field(row, "inet_down"));
        // hardware
        m.Cpu = Json.Text(Json.Field(row, "cpu_name"));
        m.Cores = Integer(Json.First(row, "cpu_cores_effective", "cpu_cores_physical"));
        m.Threads = Integer(Json.Field(row, "cpu_cores"));
        m.Cuda = Json.Num(Json.Field(row, "cuda_max_good"));
        m.Flops = Json.Num(Json.Field(row, "total_flops"));
        var vram = Json.Num(Json.Field(row, "gpu_ram")); if (vram != null) m.Vram = vram / 1000;
        m.VramBandwidth = Json.Num(Json.Field(row, "gpu_mem_bw"));
        var mem = Json.Num(Json.Field(row, "cpu_ram")); if (mem != null) m.Memory = mem / 1000;
        m.DiskModel = Json.Text(Json.Field(row, "disk_name"));
        m.DiskTotal = Json.Num(Json.First(row, "disk_total", "disk_total_space", "disk_space_total"));
        m.DiskSpeed = Json.Num(Json.Field(row, "disk_bw"));
        m.PciGen = Json.Num(Json.Field(row, "pci_gen"));
        m.Lanes = Integer(Json.Field(row, "gpu_lanes"));
        m.PciBandwidth = Json.Num(Json.Field(row, "pcie_bw"));
        m.Vms = Json.Flag(Json.First(row, "vms_enabled", "vm_enabled"));
        m.Ip = Json.Text(Json.Field(row, "public_ipaddr"));
        m.Ports = Integer(Json.Field(row, "direct_port_count"));
        m.Motherboard = Json.Text(Json.Field(row, "mobo_name"));
        m.MinGpus = Json.Num(Json.First(row, "listed_min_gpu_count", "min_chunk"));
        m.VolumeSize = Json.Num(Json.First(row, "listed_vol_size", "listed_volume_size", "vol_size", "avail_vol_size"));
        m.VolumePrice = Json.Num(Json.First(row, "listed_vol_price", "listed_volume_cost", "vol_price"));
        m.Expiry = Date(Json.First(row, "listed_end_date", "ask_end_date", "end_date"));
        m.ClientEnd = Date(Json.First(row, "client_end_date", "contract_end_date", "max_client_end_date"));
        m.AvgHour = Json.Num(Json.First(row, "avg_earn_hour", "avg_earnings_hour", "earn_hour"));
        m.AvgDay = Json.Num(Json.First(row, "avg_earn_day", "avg_earnings_day", "earn_day"));
        return m;
    }

    static int? Integer(JsonNode? n) { var v = Json.Num(n); return v == null ? null : (int)Math.Round(v.Value); }

    static double? Date(JsonNode? n)
    {
        var v = Json.Num(n);
        if (v != null && v > 0) return v > 1e11 ? v / 1000 : v;
        var s = Json.Text(n);
        if (DateTimeOffset.TryParse(s, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var d)) return d.ToUnixTimeSeconds();
        return null;
    }
}
