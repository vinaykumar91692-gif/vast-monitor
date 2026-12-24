namespace VastMonitor;

public sealed class AlertItem
{
    public string Key = "", Title = "", Detail = "";
}

/// <summary>Anomaly rules shared by the Alerts page and desktop notifications (same thresholds as the macOS app).</summary>
public sealed class AlertRules
{
    public double GpuTemp = 85, GpuHotspot = 100, GpuMemoryTemp = 100, Cpu = 95, Ram = 95, Disk = 95, Reliability = 98, Cooldown = 6;
    public bool Enabled = true, Offline = true, Reports = true;
}

public static class AlertEngine
{
    public static List<AlertItem> Evaluate(Snapshot? snap, Reading? reading, AlertRules? custom = null)
    {
        var rules = custom ?? new AlertRules();
        var items = new List<AlertItem>();
        if (snap != null)
            foreach (var m in snap.Machines)
            {
                if (rules.Offline && m.Online == false)
                    items.Add(new AlertItem { Key = $"m:{m.Id}:offline", Title = $"{m.Name} is offline", Detail = "Check power, network connectivity and the Vast.ai host service." });
                if (rules.GpuTemp > 0 && m.Temp >= rules.GpuTemp)
                    items.Add(new AlertItem { Key = $"m:{m.Id}:temp", Title = $"{m.Name} GPU temperature is {m.Temp:0.0}°C", Detail = $"At or above {rules.GpuTemp:0}°C. Check cooling and airflow." });
                if (rules.Reports && m.Reports > 0)
                    items.Add(new AlertItem { Key = $"m:{m.Id}:reports", Title = $"{m.Name} has {m.Reports} host report{(m.Reports == 1 ? "" : "s")}", Detail = "Review the machine reports in the Vast.ai host console." });
                if (rules.Reliability < 100 && m.Reliability != null && m.Reliability < rules.Reliability)
                    items.Add(new AlertItem { Key = $"m:{m.Id}:reliability", Title = $"{m.Name} reliability is {m.Reliability:0.00}%", Detail = $"Below {rules.Reliability:0.#}%. Review recent downtime." });
            }
        if (reading != null)
        {
            var host = string.IsNullOrEmpty(reading.Name) ? "Host" : reading.Name;
            EvaluateHost(reading, host, rules, "host:", items, includeSingleHostFormat: true);
        }
        return items;
    }

    public static List<AlertItem> EvaluateFleet(IEnumerable<HostRow> rows, AlertRules? custom = null)
    {
        var rules = custom ?? new AlertRules();
        var items = new List<AlertItem>();
        foreach (var row in rows)
        {
            if (row.Selected || row.State != HostRowState.Live || row.Reading == null) continue;
            EvaluateHost(row.Reading, row.Name, rules, $"fleet.{row.Id}.", items, includeSingleHostFormat: false);
        }
        return items;
    }

    static void EvaluateHost(Reading reading, string host, AlertRules rules, string prefix, List<AlertItem> items, bool includeSingleHostFormat)
    {
        if (includeSingleHostFormat)
        {
            if (reading.Cpu >= rules.Cpu) items.Add(new AlertItem { Key = prefix + "cpu", Title = $"{host} CPU is at {reading.Cpu:0}%", Detail = $"CPU usage is at or above {rules.Cpu:0}%." });
            if (reading.RamPct >= rules.Ram) items.Add(new AlertItem { Key = prefix + "ram", Title = $"{host} memory is at {reading.RamPct:0}%", Detail = $"Memory usage is at or above {rules.Ram:0}%." });
            if (reading.DiskPct >= rules.Disk) items.Add(new AlertItem { Key = prefix + "disk", Title = $"{host} root disk is at {reading.DiskPct:0}%", Detail = $"Root disk usage is at or above {rules.Disk:0}%." });
            if (rules.GpuTemp > 0 && reading.GpuTemp >= rules.GpuTemp) items.Add(new AlertItem { Key = prefix + "gpu", Title = $"{host} GPU is at {reading.GpuTemp:0.0}°C", Detail = $"A GPU is at or above {rules.GpuTemp:0}°C. Check cooling and airflow." });
            foreach (var gpu in reading.Gpus)
            {
                if (rules.GpuHotspot > 0 && gpu.HotspotTemp >= rules.GpuHotspot)
                    items.Add(new AlertItem { Key = prefix + $"gpu:{gpu.Id}:hotspot", Title = $"{host} GPU {gpu.Id} hotspot is at {gpu.HotspotTemp:0.0}°C", Detail = $"At or above {rules.GpuHotspot:0}°C. Check cooling and airflow." });
                if (rules.GpuMemoryTemp > 0 && gpu.MemoryTemp >= rules.GpuMemoryTemp)
                    items.Add(new AlertItem { Key = prefix + $"gpu:{gpu.Id}:memory", Title = $"{host} GPU {gpu.Id} memory is at {gpu.MemoryTemp:0.0}°C", Detail = $"At or above {rules.GpuMemoryTemp:0}°C. Check cooling and airflow." });
            }
            return;
        }
        if (rules.GpuTemp > 0 && reading.GpuTemp >= rules.GpuTemp)
            items.Add(new AlertItem { Key = prefix + "gpu.temperature", Title = host, Detail = $"GPU at {reading.GpuTemp:0}°C" });
        foreach (var gpu in reading.Gpus)
        {
            if (rules.GpuHotspot > 0 && gpu.HotspotTemp >= rules.GpuHotspot)
                items.Add(new AlertItem { Key = prefix + $"gpu.{gpu.Id}.hotspot", Title = host, Detail = $"GPU {gpu.Id} hotspot at {gpu.HotspotTemp:0.0}°C" });
            if (rules.GpuMemoryTemp > 0 && gpu.MemoryTemp >= rules.GpuMemoryTemp)
                items.Add(new AlertItem { Key = prefix + $"gpu.{gpu.Id}.memory", Title = host, Detail = $"GPU {gpu.Id} memory at {gpu.MemoryTemp:0.0}°C" });
        }
        if (reading.Cpu >= rules.Cpu)
            items.Add(new AlertItem { Key = prefix + "cpu", Title = host, Detail = $"CPU at {reading.Cpu:0}%" });
        if (reading.RamPct >= rules.Ram)
            items.Add(new AlertItem { Key = prefix + "ram", Title = host, Detail = $"RAM at {reading.RamPct:0}%" });
        if (reading.DiskPct >= rules.Disk)
            items.Add(new AlertItem { Key = prefix + "disk", Title = host, Detail = $"root disk at {reading.DiskPct:0}%" });
    }
}

/// <summary>Fires one notification per new anomaly, primes silently on first run, 6-hour cooldown per key.</summary>
public sealed class AlertNotifier
{
    readonly HashSet<string> active = new();
    readonly Dictionary<string, DateTime> fired = new();
    public bool Primed { get; private set; }

    public List<AlertItem> Evaluate(IEnumerable<AlertItem> items, double cooldownHours = 6)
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
            if (fired.TryGetValue(item.Key, out var when) && (now - when).TotalHours < Math.Max(0.01, cooldownHours)) continue;
            fired[item.Key] = now;
            fresh.Add(item);
        }
        active.RemoveWhere(k => !keys.Contains(k));
        return fresh;
    }
}
