using Avalonia.Media;
using Avalonia.Threading;

namespace VastMonitor;

public enum HostRowState { Live, Stale, Unreachable, Connecting }

public sealed class HostRow
{
    public const double LiveWindowSeconds = 45;

    public string Id = "";
    public string Name = "";
    public string Address = "";
    public bool Selected;
    public Reading? Reading;
    public string Error = "";

    public HostRowState State
    {
        get
        {
            if (Reading != null)
            {
                if ((DateTime.UtcNow - Reading.Time).TotalSeconds <= LiveWindowSeconds)
                    return HostRowState.Live;
                return string.IsNullOrEmpty(Error) ? HostRowState.Stale : HostRowState.Unreachable;
            }
            return string.IsNullOrEmpty(Error) ? HostRowState.Connecting : HostRowState.Unreachable;
        }
    }

    public string StatusLabel => State switch
    {
        HostRowState.Live => "Live",
        HostRowState.Stale => "Stale",
        HostRowState.Unreachable => "Unreachable",
        _ => "Connecting"
    };

    public Color StatusColor => State switch
    {
        HostRowState.Live => Ui.GoodColor,
        HostRowState.Unreachable => Ui.BadColor,
        _ => Color.Parse("#E0A040")
    };
}

/// <summary>Polls the latest reading of every saved host except the selected one every 15 s.</summary>
public sealed class HostFleet
{
    public sealed class Entry
    {
        public string Name = "";
        public Reading? Reading;
        public string Error = "";
    }

    readonly Dictionary<string, Entry> entries = new();
    CancellationTokenSource? cts;
    string signature = "";

    public event Action? Updated;

    public Entry? GetEntry(string id) => entries.TryGetValue(id, out var entry) ? entry : null;

    public void Start(IReadOnlyList<HostInfo> hosts, string? excluding)
    {
        var targets = hosts.Where(h => Store.HostKey(h) != excluding).ToList();
        var next = string.Join(",", targets.Select(h => $"{Store.HostKey(h)}|{h.Fingerprint}|{h.CredentialFormat}"));
        if (next == signature && cts != null) return;

        Stop();
        signature = next;
        var validIds = targets.Select(Store.HostKey).ToHashSet();
        foreach (var stale in entries.Keys.Where(k => !validIds.Contains(k)).ToList())
            entries.Remove(stale);
        if (targets.Count == 0) return;

        var localCts = new CancellationTokenSource();
        cts = localCts;
        _ = RunLoopAsync(targets, localCts.Token);
    }

    public void Stop()
    {
        cts?.Cancel();
        cts?.Dispose();
        cts = null;
        signature = "";
    }

    async Task RunLoopAsync(List<HostInfo> targets, CancellationToken ct)
    {
        var clients = new Dictionary<string, HostClient>();
        while (!ct.IsCancellationRequested)
        {
            var tasks = targets.Select(async host =>
            {
                var id = Store.HostKey(host);
                try
                {
                    if (!clients.TryGetValue(id, out var client))
                    {
                        client = host.CredentialFormat == "token-v1"
                            ? HostClient.CreateRestored(host)
                            : await HostClient.RestoreAsync(host);
                        clients[id] = client;
                    }
                    var reading = await client.LatestAsync();
                    return (host, id, reading, (string?)null);
                }
                catch (Exception ex)
                {
                    return (host, id, (Reading?)null, ex.Message);
                }
            }).ToList();

            var results = await Task.WhenAll(tasks);
            if (ct.IsCancellationRequested) return;

            await Dispatcher.UIThread.InvokeAsync(() =>
            {
                if (ct.IsCancellationRequested) return;
                foreach (var (host, id, reading, error) in results)
                {
                    if (!entries.TryGetValue(id, out var entry))
                        entry = new Entry { Name = string.IsNullOrEmpty(host.Name) ? $"{host.Ip}:{host.Port}" : host.Name };
                    if (reading != null)
                    {
                        if (!string.IsNullOrEmpty(reading.Name)) entry.Name = reading.Name;
                        entry.Reading = reading;
                        entry.Error = "";
                    }
                    else if (!string.IsNullOrEmpty(error))
                    {
                        entry.Error = error;
                    }
                    entries[id] = entry;
                }
                Updated?.Invoke();
            });

            try { await Task.Delay(TimeSpan.FromSeconds(15), ct); }
            catch (OperationCanceledException) { return; }
        }
    }
}
