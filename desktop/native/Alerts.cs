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
