using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using System.Globalization;

namespace VastMonitor;

// Vitals page — mirrors the macOS VitalPanel: host header, System, Graphics, Storage and network, Docker.
public sealed partial class MainWindow
{
    string vitalsRange = "Live";
    string gpuFilter = "";
    string containerFilter = "";
    static readonly string[] VitalsRanges = { "Live", "15 minutes", "1 hour", "6 hours", "12 hours", "24 hours" };
    PowerInfo? powerInfo;
    FansInfo? fansInfo;
    string controlsError = "";
    bool controlsBusy, controlDragging, controlsLoading;
    DateTime controlsFetched = DateTime.MinValue;
    readonly Dictionary<int, double> powerDraft = new();
    readonly Dictionary<string, double> fanDraft = new();

    sealed record VSeries(string Name, Color Color, double?[] Values);

    static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

    double VitalsSpan() => vitalsRange switch
    {
        "15 minutes" => 900,
        "1 hour" => 3600,
        "6 hours" => 6 * 3600.0,
        "12 hours" => 12 * 3600.0,
        "24 hours" => 24 * 3600.0,
        _ => 0
    };
    bool VitalsLive => vitalsRange == "Live";

    List<Reading> VitalsPoints()
    {
        if (vitalsHistory.Count == 0) return new();
        var span = VitalsSpan();
        if (span <= 0) return vitalsHistory.ToList();
        var cut = vitalsHistory[^1].Time.AddSeconds(-span);
        var list = vitalsHistory.Where(r => r.Time >= cut).ToList();
        return list.Count > 0 ? list : vitalsHistory.ToList();
    }

    void ForgetHost()
    {
        if (hostInfo != null)
        {
            var existing = store.Hosts.FirstOrDefault(h => HostKey(h) == HostKey(hostInfo));
            if (existing != null) store.Hosts.Remove(existing);
        }
        host = null; hostInfo = null; reading = null; hostError = null;
        powerInfo = null; fansInfo = null; controlsError = ""; controlsBusy = false; controlDragging = false;
        controlsFetched = DateTime.MinValue; powerDraft.Clear(); fanDraft.Clear();
        pollTimer?.Stop();
        vitalsHistory.Clear();
        store.SelectedHost = "";
        Store.Save(store);
        Render();
    }

    Control StatusChip(string label, Color color)
    {
        var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
        sp.Children.Add(new Avalonia.Controls.Shapes.Ellipse { Width = 6, Height = 6, Fill = new SolidColorBrush(color), VerticalAlignment = VerticalAlignment.Center });
        sp.Children.Add(Ui.T(label, 11.5, FontWeight.Medium, new SolidColorBrush(color)));
        return new Border
        {
            CornerRadius = new CornerRadius(99), Padding = new Thickness(9, 4),
            Background = new SolidColorBrush(Ui.Alpha(color, 0.14)), Child = sp,
            VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Right
        };
    }

    Control SectionLabel(string title, string icon)
    {
        var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7, VerticalAlignment = VerticalAlignment.Center };
        sp.Children.Add(Ui.Icon(icon, 15));
        sp.Children.Add(Ui.T(title, 15.5, FontWeight.SemiBold));
        return sp;
    }

    Grid ChartGrid(List<Control> cards)
    {
        var rows = (cards.Count + 1) / 2;
        var g = new Grid
        {
            ColumnDefinitions = new ColumnDefinitions("*,*"),
            RowDefinitions = new RowDefinitions(string.Join(",", Enumerable.Repeat("Auto", rows)))
        };
        for (var i = 0; i < cards.Count; i++)
        {
            var c = cards[i];
            c.Margin = new Thickness(i % 2 == 0 ? 0 : 8, i >= 2 ? 14 : 0, i % 2 == 0 ? 8 : 0, 0);
            Grid.SetColumn(c, i % 2);
            Grid.SetRow(c, i / 2);
            g.Children.Add(c);
        }
        return g;
    }

    Control ChartCard(string title, string icon, Color color, string valueText, string? sub, List<Reading> pts, VSeries[] series,
        Func<double, string> fmt, double? fixedMin, double? fixedMax, bool percent = false)
    {
        var valBlock = Ui.T(valueText, 22, FontWeight.SemiBold);
        var chart = new VitalsChart
        {
            Series = series.Select(s => new VitalsChart.LineSeries { Name = s.Name, Color = s.Color, Values = s.Values }).ToList(),
            Times = pts.Select(p => p.Time).ToArray(),
            Format = fmt, FixedMin = fixedMin, FixedMax = fixedMax,
            LiveTime = VitalsLive, Percent = percent
        };
        var sp = new StackPanel { Spacing = 6 };
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        head.Children.Add(Ui.Icon(icon, 14, new SolidColorBrush(color)));
        head.Children.Add(Ui.T(title, 14.5, FontWeight.SemiBold));
        sp.Children.Add(head);
        var valRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        valRow.Children.Add(valBlock);
        if (sub != null) valRow.Children.Add(Ui.T(sub, 11.5, fg: Ui.MutedBrush));
        sp.Children.Add(valRow);
        chart.Height = 132;
        sp.Children.Add(Ui.PointerHost(chart));
        if (series.Length == 1)
        {
            var idle = valueText;
            var arr = series[0].Values;
            chart.OnHover = i => valBlock.Text = i is int k && k >= 0 && k < arr.Length && arr[k] is { } v && !double.IsNaN(v) ? fmt(v) : idle;
        }
        else
        {
            // Legend with per-series current values (mirrors the macOS chart legend).
            var legend = new WrapPanel { Margin = new Thickness(0, 6, 0, 0) };
            var valueBlocks = new List<TextBlock>();
            var idleValues = new List<string>();
            foreach (var ser in series)
            {
                var last = ser.Values.LastOrDefault(x => x.HasValue && !double.IsNaN(x.Value));
                var idle = last.HasValue ? fmt(last.Value) : "—";
                idleValues.Add(idle);
                var item = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, Margin = new Thickness(0, 0, 16, 4) };
                item.Children.Add(new Avalonia.Controls.Shapes.Ellipse { Width = 6, Height = 6, Fill = new SolidColorBrush(ser.Color), VerticalAlignment = VerticalAlignment.Center });
                item.Children.Add(Ui.T(ser.Name, 11.5, fg: Ui.MutedBrush));
                var vt = Ui.T(idle, 11.5, fg: Ui.MutedBrush);
                valueBlocks.Add(vt);
                item.Children.Add(vt);
                legend.Children.Add(item);
            }
            sp.Children.Add(legend);
            chart.OnHover = i =>
            {
                for (var k = 0; k < series.Length; k++)
                {
                    var arr = series[k].Values;
                    valueBlocks[k].Text = i is int h && h >= 0 && h < arr.Length && arr[h] is { } v && !double.IsNaN(v) ? fmt(v) : idleValues[k];
                }
            };
        }
        return Ui.Box(sp);
    }

    Control VitalsHostHeader()
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto,Auto,Auto") };
        g.Children.Add(new Border
        {
            Width = 42, Height = 42, CornerRadius = new CornerRadius(12), Background = Ui.ControlBrush,
            Child = Ui.Icon(Ico.Server, 18), VerticalAlignment = VerticalAlignment.Center
        });
        var info = new StackPanel { Spacing = 3, Margin = new Thickness(13, 0, 12, 0), VerticalAlignment = VerticalAlignment.Center };
        var name = hostInfo?.Name is { Length: > 0 } hn ? hn : !string.IsNullOrEmpty(reading?.Name) && reading!.Name != "Linux host" ? reading!.Name : host != null ? (hostInfo?.Source == "beszel" ? "Beszel host" : "Linux host") : "System telemetry";
        info.Children.Add(Ui.T(name, 18, FontWeight.SemiBold));
        var sub = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7 };
        if (host != null)
        {
            var label = hostInfo?.Source == "beszel" ? "Beszel" : "Direct agent";
            sub.Children.Add(Ui.T($"{label} · {hostInfo?.Ip}:{hostInfo?.Port}", 12, fg: Ui.MutedBrush));
        }
        else if (demo) sub.Children.Add(Ui.T("Sample data", 12, fg: Ui.MutedBrush));
        else sub.Children.Add(Ui.T("Connect a host to see system and container metrics.", 12, fg: Ui.MutedBrush));
        if (reading != null && (host != null || demo))
        {
            sub.Children.Add(Ui.T("·", 12, fg: Ui.MutedBrush));
            sub.Children.Add(Ui.T(reading.Time.ToLocalTime().ToString("h:mm:ss tt", Inv), 12, fg: Ui.MutedBrush));
        }
        info.Children.Add(sub);
        Grid.SetColumn(info, 1);
        g.Children.Add(info);

        var col = 2;
        if (reading != null)
        {
            var rangeBox = new ComboBox
            {
                ItemsSource = VitalsRanges, SelectedIndex = Math.Max(0, Array.IndexOf(VitalsRanges, vitalsRange)),
                FontSize = 12, MinWidth = 116, VerticalAlignment = VerticalAlignment.Center,
                HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(6, 0, 8, 0)
            };
            ToolTip.SetTip(rangeBox, "Time range");
            rangeBox.SelectionChanged += (_, _) =>
            {
                if (building || rangeBox.SelectedIndex < 0) return;
                var next = (string)rangeBox.SelectedItem!;
                if (next == vitalsRange) return;
                vitalsRange = next;
                Render();
            };
            Grid.SetColumn(rangeBox, col++);
            g.Children.Add(rangeBox);

            var fresh = demo || Math.Abs((DateTime.Now - reading.Time.ToLocalTime()).TotalSeconds) <= 15 || Math.Abs((DateTime.UtcNow - reading.Time).TotalSeconds) <= 15;
            var chip = StatusChip(fresh ? "Live" : "Stale", fresh ? Ui.GoodColor : Color.Parse("#E0A040"));
            Grid.SetColumn(chip, col++);
            g.Children.Add(chip);

            var menu = IconBtn(Ico.Ellipsis, () => { }, "Vitals connection");
            menu.HorizontalAlignment = HorizontalAlignment.Right;
            var fly = new MenuFlyout();
            var add = new MenuItem { Header = "Add or update host" };
            add.Click += (_, _) => ShowHostDialog();
            fly.Items.Add(add);
            var forget = new MenuItem { Header = "Forget this host" };
            forget.Click += (_, _) => ForgetHost();
            fly.Items.Add(forget);
            menu.Flyout = fly;
            Grid.SetColumn(menu, col++);
            g.Children.Add(menu);
        }
        else
        {
            var connect = Ui.Btn("Connect host", ShowHostDialog, true, 12.5);
            connect.HorizontalAlignment = HorizontalAlignment.Right;
            Grid.SetColumn(connect, col++);
            g.Children.Add(connect);
        }
        return Ui.Box(g);
    }

    string GpuLabel(List<Reading> pts, string id)
    {
        var name = pts.SelectMany(p => p.Gpus).Where(g => g.Id == id && !string.IsNullOrEmpty(g.Name)).Select(g => g.Name).FirstOrDefault()
                   ?? reading?.Gpus.FirstOrDefault(g => g.Id == id)?.Name ?? "";
        return string.IsNullOrEmpty(name) ? $"GPU {id}" : $"GPU {id} · {name}";
    }

    // ------------------------------------------------------------------ GPU power limits + fans

    async Task LoadControlsAsync(bool force = false)
    {
        if (demo) return;
        var client = host;
        if (client == null || hostInfo?.Source != "agent") return;
        if (controlsLoading || (!force && (DateTime.Now - controlsFetched).TotalSeconds < 15)) return;
        controlsLoading = true;
        controlsFetched = DateTime.Now;
        try
        {
            var power = await client.PowerAsync();
            var fans = await client.FansAsync();
            if (host != client) return;
            powerInfo = power; fansInfo = fans; controlsError = "";
        }
        catch (Exception ex)
        {
            if (host != client) return;
            powerInfo = null; fansInfo = null; controlsError = ex.Message;
        }
        finally { controlsLoading = false; }
        if (page == "vitals") Render();
    }

    async Task ApplyPowerAsync(int index, double? watts, bool reset)
    {
        if (controlsBusy) return;
        controlsError = "";
        if (demo && powerInfo != null)
        {
            var gpu = powerInfo.Gpus.FirstOrDefault(g => g.Index == index);
            if (gpu != null) { gpu.Limit = reset ? gpu.DefaultLimit : Math.Round(watts ?? gpu.Limit); powerDraft.Remove(index); }
            Render();
            return;
        }
        if (host == null) return;
        controlsBusy = true;
        try
        {
            powerInfo = await host.SetPowerAsync(index, watts, reset);
            powerDraft.Remove(index);
        }
        catch (Exception ex) { controlsError = ex.Message; }
        finally { controlsBusy = false; }
        if (page == "vitals") Render();
    }

    async Task SetFanAsync(string id, string mode, double? percent = null)
    {
        if (controlsBusy) return;
        controlsError = "";
        if (demo && fansInfo != null)
        {
            var fan = fansInfo.Fans.FirstOrDefault(f => f.Id == id);
            if (fan != null)
            {
                fan.Mode = mode;
                if (mode == "manual" && percent is { } value) fan.Percent = value;
                fanDraft.Remove(id);
            }
            Render();
            return;
        }
        if (host == null) return;
        controlsBusy = true;
        try
        {
            fansInfo = await host.SetFanAsync(id, mode, percent);
            fanDraft.Remove(id);
        }
        catch (Exception ex) { controlsError = ex.Message; }
        finally { controlsBusy = false; }
        if (page == "vitals") Render();
    }

    Control PowerLimitsCard()
    {
        var sp = new StackPanel { Spacing = 10 };
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        head.Children.Add(Ui.T("GPU power limits", 14.5, FontWeight.SemiBold));
        if (controlsBusy) head.Children.Add(Ui.T("Applying…", 11.5, fg: Ui.MutedBrush));
        sp.Children.Add(head);
        if (host != null && hostInfo?.Source == "beszel")
        {
            sp.Children.Add(Ui.T("Power and fan controls need a Direct agent host.", 12.5, fg: Ui.MutedBrush, wrap: true));
        }
        else if (powerInfo is { } info)
        {
            if (info.Gpus.Count == 0) sp.Children.Add(Ui.T("No GPU power limits reported.", 12.5, fg: Ui.MutedBrush));
            else
                for (var i = 0; i < info.Gpus.Count; i++)
                {
                    if (i > 0) sp.Children.Add(Ui.Divider());
                    sp.Children.Add(PowerRow(info.Gpus[i], info.Control));
                }
            if (!info.Control && info.Reason.Length > 0) sp.Children.Add(Ui.T(info.Reason, 12, fg: Ui.MutedBrush, wrap: true));
            if (controlsError.Length > 0) sp.Children.Add(Ui.T(controlsError, 12, fg: Ui.BadBrush, wrap: true));
        }
        else sp.Children.Add(Ui.T(controlsError.Length > 0 ? controlsError : "Reading GPU power limits…", 12.5,
            fg: controlsError.Length > 0 ? Ui.BadBrush : Ui.MutedBrush, wrap: true));
        return Ui.Box(sp);
    }

    Control PowerRow(PowerGpu gpu, bool control)
    {
        var sp = new StackPanel { Spacing = 6 };
        var draft = powerDraft.TryGetValue(gpu.Index, out var d) ? d : gpu.Limit;
        var info = new StackPanel { Spacing = 1 };
        info.Children.Add(Ui.T($"GPU {gpu.Index} · {gpu.Name}", 13, FontWeight.Medium));
        info.Children.Add(Ui.T($"Limit {Math.Round(gpu.Limit):0} W · Default {Math.Round(gpu.DefaultLimit):0} W · Range {Math.Round(gpu.Min):0}–{Math.Round(gpu.Max):0} W", 11.5, fg: Ui.MutedBrush));
        if (!control)
        {
            var line = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
            line.Children.Add(info);
            var val = Ui.T($"{Math.Round(gpu.Limit):0} W", 13, FontWeight.SemiBold);
            Grid.SetColumn(val, 1);
            line.Children.Add(val);
            sp.Children.Add(line);
            return sp;
        }
        var top = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        top.Children.Add(info);
        var readout = Ui.T($"{Math.Round(draft):0} W", 13, FontWeight.SemiBold);
        readout.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(readout, 1);
        top.Children.Add(readout);
        sp.Children.Add(top);

        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto,Auto") };
        var slider = new ValueSlider { Minimum = Math.Min(gpu.Min, gpu.Max), Maximum = Math.Max(gpu.Min, gpu.Max), Value = draft, Height = 24, VerticalAlignment = VerticalAlignment.Center };
        var apply = Ui.Btn("Apply", () => { }, true, 12);
        var reset = Ui.Btn("Reset", () => { }, false, 12);
        apply.Margin = new Thickness(8, 0, 0, 0);
        reset.Margin = new Thickness(6, 0, 0, 0);
        apply.IsEnabled = Math.Abs(draft - gpu.Limit) >= 0.5 && !controlsBusy;
        reset.IsEnabled = Math.Abs(gpu.Limit - gpu.DefaultLimit) >= 0.5 && !controlsBusy;
        slider.ValueChanged = v =>
        {
            var value = Math.Round(v / 5) * 5;
            slider.Value = value;
            powerDraft[gpu.Index] = value;
            readout.Text = $"{value:0} W";
            apply.IsEnabled = Math.Abs(value - gpu.Limit) >= 0.5 && !controlsBusy;
        };
        apply.Click += (_, _) => _ = ApplyPowerAsync(gpu.Index, powerDraft.TryGetValue(gpu.Index, out var w) ? w : gpu.Limit, false);
        reset.Click += (_, _) => _ = ApplyPowerAsync(gpu.Index, null, true);
        row.Children.Add(Ui.PointerHost(slider));
        Grid.SetColumn(apply, 1);
        row.Children.Add(apply);
        Grid.SetColumn(reset, 2);
        row.Children.Add(reset);
        sp.Children.Add(row);
        return sp;
    }

    void BuildFansSection()
    {
        pageHost.Children.Add(SectionLabel("Fans", Ico.Fan));
        var sp = new StackPanel { Spacing = 10 };
        if (host != null && hostInfo?.Source == "beszel")
        {
            sp.Children.Add(Ui.T("Power and fan controls need a Direct agent host.", 12.5, fg: Ui.MutedBrush, wrap: true));
        }
        else if (fansInfo is { } info)
        {
            if (info.Fans.Count == 0) sp.Children.Add(Ui.T("No fan sensors reported.", 12.5, fg: Ui.MutedBrush));
            else
                for (var i = 0; i < info.Fans.Count; i++)
                {
                    if (i > 0) sp.Children.Add(Ui.Divider());
                    sp.Children.Add(FanRow(info.Fans[i], info.Control));
                }
            if (!info.Control && info.Reason.Length > 0) sp.Children.Add(Ui.T(info.Reason, 12, fg: Ui.MutedBrush, wrap: true));
            if (controlsError.Length > 0) sp.Children.Add(Ui.T(controlsError, 12, fg: Ui.BadBrush, wrap: true));
        }
        else sp.Children.Add(Ui.T(controlsError.Length > 0 ? controlsError : "Reading host fans…", 12.5,
            fg: controlsError.Length > 0 ? Ui.BadBrush : Ui.MutedBrush, wrap: true));
        pageHost.Children.Add(Ui.Box(sp));
    }

    Control FanRow(FanInfo fan, bool control)
    {
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        var info = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
        info.Children.Add(Ui.T(fan.Title, 13, FontWeight.Medium));
        if (fan.Detail.Length > 0) info.Children.Add(Ui.T(fan.Detail, 11.5, fg: Ui.MutedBrush));
        row.Children.Add(info);
        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        if (!fan.Controllable) right.Children.Add(Ui.T("Read only", 11.5, fg: Ui.MutedBrush));
        else if (!control) right.Children.Add(Ui.T($"{Math.Round(fan.Percent ?? fan.Min ?? 0):0} %", 13, FontWeight.SemiBold));
        else
        {
            var manual = fan.Mode == "manual";
            var lower = Math.Min(fan.Min ?? 0, fan.Max ?? 100);
            var upper = Math.Max(fan.Min ?? 0, fan.Max ?? 100);
            var value = fanDraft.TryGetValue(fan.Id, out var d) ? d : (fan.Percent ?? lower);
            var readout = Ui.T($"{Math.Round(value):0} %", 12.5, FontWeight.SemiBold);
            readout.MinWidth = 40;
            readout.TextAlignment = TextAlignment.Right;
            var autoBtn = Ui.Btn("Auto", () => { }, !manual, 11.5);
            var manualBtn = Ui.Btn("Manual", () => { }, manual, 11.5);
            autoBtn.Padding = new Thickness(10, 4);
            manualBtn.Padding = new Thickness(10, 4);
            var slider = new ValueSlider
            {
                Minimum = lower, Maximum = upper, Value = value, Width = 130, Height = 24,
                VerticalAlignment = VerticalAlignment.Center, IsEnabled = manual && !controlsBusy
            };
            slider.ValueChanged = v =>
            {
                var rounded = Math.Round(v / 5) * 5;
                slider.Value = rounded;
                fanDraft[fan.Id] = rounded;
                readout.Text = $"{rounded:0} %";
            };
            slider.DragStart = () => { controlDragging = true; };
            slider.DragEnd = () =>
            {
                controlDragging = false;
                var percent = Math.Round(fanDraft.TryGetValue(fan.Id, out var kept) ? kept : (fan.Percent ?? lower));
                _ = SetFanAsync(fan.Id, "manual", percent);
            };
            autoBtn.Click += (_, _) => { if (manual) _ = SetFanAsync(fan.Id, "auto"); };
            manualBtn.Click += (_, _) =>
            {
                if (manual) return;
                var percent = Math.Round(fanDraft.TryGetValue(fan.Id, out var kept) ? kept : (fan.Percent ?? lower));
                _ = SetFanAsync(fan.Id, "manual", Math.Clamp(percent, lower, upper));
            };
            right.Children.Add(autoBtn);
            right.Children.Add(manualBtn);
            right.Children.Add(Ui.PointerHost(slider));
            right.Children.Add(readout);
        }
        Grid.SetColumn(right, 1);
        row.Children.Add(right);
        return row;
    }

    Control GpuReadingsPanel(Reading r, List<Reading> pts, List<string> ids)
    {
        var sp = new StackPanel { Spacing = 8 };
        var head = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        var left = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        left.Children.Add(Ui.T("Latest GPU readings", 14.5, FontWeight.SemiBold));
        left.Children.Add(Ui.T(r.Time.ToLocalTime().ToString("h:mm:ss tt", Inv), 12, fg: Ui.MutedBrush));
        head.Children.Add(left);
        var rows = ids.Where(id => r.Gpus.Any(x => x.Id == id)).ToList();
        var powers = rows.Select(id => r.Gpus.First(x => x.Id == id).P).Where(p => p.HasValue).Select(p => p!.Value).ToList();
        if (powers.Count > 0)
        {
            var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right };
            right.Children.Add(Ui.T(powers.Count == rows.Count ? "Combined draw" : $"Reported draw ({powers.Count}/{rows.Count})", 12, fg: Ui.MutedBrush));
            right.Children.Add(Ui.T(Ui.Watts(powers.Sum()), 12.5, FontWeight.SemiBold));
            Grid.SetColumn(right, 1);
            head.Children.Add(right);
        }
        sp.Children.Add(head);
        if (rows.Count == 0) return Ui.Box(sp);
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("2*,*,*,*,*"), RowDefinitions = new RowDefinitions("Auto," + string.Join(",", rows.Select(_ => "Auto"))) };
        var cols = new[] { "Device", "Utilization", "VRAM", "Temperature", "Power" };
        for (var i = 0; i < 5; i++)
        {
            var tb = Ui.T(cols[i], 12, fg: Ui.MutedBrush);
            if (i > 0) tb.TextAlignment = TextAlignment.Right;
            Grid.SetColumn(tb, i);
            g.Children.Add(tb);
        }
        var row = 1;
        foreach (var id in rows)
        {
            var gpu = r.Gpus.First(x => x.Id == id);
            var vram = gpu.Mu is { } mu && gpu.Mt is > 0 ? $"{mu / 1024:0.0} / {gpu.Mt / 1024:0.0} GiB" : "—";
            var vals = new[] { GpuLabel(pts, id), Ui.Pct(gpu.U), vram, Ui.Temp(gpu.Temp), Ui.Watts(gpu.P) };
            for (var i = 0; i < vals.Length; i++)
            {
                var tb = Ui.T(vals[i], 12, i == 0 ? FontWeight.Medium : null);
                if (i > 0) tb.TextAlignment = TextAlignment.Right;
                tb.Margin = new Thickness(0, row == 1 ? 4 : 2, 0, 0);
                Grid.SetColumn(tb, i);
                Grid.SetRow(tb, row);
                g.Children.Add(tb);
            }
            row++;
        }
        sp.Children.Add(g);
        return Ui.Box(sp);
    }

    Control ContainersCard(Reading r)
    {
        var items = r.Containers.OrderByDescending(c => c.Cpu ?? -1).ThenBy(c => c.Name, StringComparer.OrdinalIgnoreCase).ToList();
        var sp = new StackPanel { Spacing = 6 };
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        head.Children.Add(Ui.Icon(Ico.Box, 14));
        head.Children.Add(Ui.T("Containers reporting", 14.5, FontWeight.SemiBold));
        sp.Children.Add(head);
        sp.Children.Add(Ui.T(items.Count.ToString(Inv), 22, FontWeight.SemiBold));
        if (items.Count == 0)
        {
            sp.Children.Add(Ui.T("No containers in the latest sample.", 12.5, fg: Ui.MutedBrush));
            return Ui.Box(sp);
        }
        var shown = items.Take(6).ToList();
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto,Auto"), RowDefinitions = new RowDefinitions("Auto," + string.Join(",", shown.Select(_ => "Auto"))) };
        var cols = new[] { "Container", "CPU", "RAM" };
        for (var i = 0; i < 3; i++)
        {
            var tb = Ui.T(cols[i], 12, fg: Ui.MutedBrush);
            if (i > 0) tb.TextAlignment = TextAlignment.Right;
            Grid.SetColumn(tb, i);
            g.Children.Add(tb);
        }
        var row = 1;
        foreach (var c in shown)
        {
            var vals = new[]
            {
                c.Name,
                c.Cpu is { } cpu ? cpu.ToString("0.0", Inv) + "%" : "—",
                c.Memory is { } mem ? mem / 1073741824.0 is var gib && gib >= 1 ? gib.ToString("0.00", Inv) + " GiB" : (mem / 1048576.0).ToString("0", Inv) + " MB" : "—"
            };
            for (var i = 0; i < 3; i++)
            {
                var tb = Ui.T(vals[i], 12, i == 0 ? FontWeight.Medium : null);
                if (i > 0) tb.TextAlignment = TextAlignment.Right;
                tb.Margin = new Thickness(0, row == 1 ? 4 : 2, 0, 0);
                Grid.SetColumn(tb, i);
                Grid.SetRow(tb, row);
                g.Children.Add(tb);
            }
            row++;
        }
        sp.Children.Add(g);
        return Ui.Box(sp);
    }

    void BuildVitals()
    {
        pageHost.Children.Add(VitalsHostHeader());
        if (host == null && reading == null)
        {
            var note = new StackPanel { Spacing = 6 };
            note.Children.Add(Ui.T(hostError ?? "Connect a host to see system and container metrics.", 12.5, fg: hostError != null ? Ui.BadBrush : Ui.MutedBrush, wrap: true));
            note.Children.Add(Ui.T("Direct agent or Beszel Hub: enter the host address, port and password from the host’s setup.", 12, fg: Ui.MutedBrush, wrap: true));
            pageHost.Children.Add(Ui.Box(note));
            return;
        }
        if (reading == null)
        {
            pageHost.Children.Add(Ui.Box(Ui.T(hostError ?? "Waiting for readings from the host.", 12.5, fg: hostError != null ? Ui.BadBrush : Ui.MutedBrush, wrap: true)));
            return;
        }
        var pts = VitalsPoints();
        var r = reading!;
        string pct(double v) => v.ToString("0", Inv) + "%";
        string gib1(double v) => v.ToString("0.0", Inv) + " GiB";

        // ---------------- System ----------------
        pageHost.Children.Add(SectionLabel("System", Ico.Cpu));
        var ramTotal = pts.AsEnumerable().Reverse().Select(p => p.RamTotal).FirstOrDefault(v => v is > 0);
        var ramCurrent = r.RamUsed ?? (r.RamPct is { } rp && ramTotal is { } rt0 ? rp / 100 * rt0 : null);
        if (ramTotal is { } rt)
        {
            pageHost.Children.Add(ChartGrid(new List<Control>
            {
                ChartCard("CPU usage", Ico.Cpu, Ui.CpuColor, Ui.Pct(r.Cpu), null, pts,
                    new[] { new VSeries("Total CPU", Ui.CpuColor, pts.Select(p => p.Cpu).ToArray()) }, pct, 0, 100, true),
                ChartCard("RAM usage", Ico.Memory, Ui.MemoryColor, ramCurrent is { } rc ? gib1(rc) : "—", "/ " + gib1(rt), pts,
                    new[] { new VSeries("Used memory", Ui.MemoryColor, pts.Select(p => p.RamUsed).ToArray()) }, gib1, 0, null)
            }));
        }
        else
        {
            pageHost.Children.Add(ChartGrid(new List<Control>
            {
                ChartCard("CPU usage", Ico.Cpu, Ui.CpuColor, Ui.Pct(r.Cpu), null, pts,
                    new[] { new VSeries("Total CPU", Ui.CpuColor, pts.Select(p => p.Cpu).ToArray()) }, pct, 0, 100, true),
                ChartCard("RAM usage", Ico.Memory, Ui.MemoryColor, Ui.Pct(r.RamPct), null, pts,
                    new[] { new VSeries("Used memory", Ui.MemoryColor, pts.Select(p => p.RamPct).ToArray()) }, pct, 0, 100, true)
            }));
        }

        // ---------------- Graphics ----------------
        var gpuIds = pts.SelectMany(p => p.Gpus.Select(g => g.Id)).Concat(r.Gpus.Select(g => g.Id)).Distinct()
            .OrderBy(id => int.TryParse(id, out var num) ? num : 999).ThenBy(id => id, StringComparer.Ordinal).ToList();
        var gfxHead = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        gfxHead.Children.Add(SectionLabel("Graphics", Ico.Gpu));
        if (gpuIds.Count > 1)
        {
            var labels = new List<string> { "All GPUs" };
            labels.AddRange(gpuIds.Select(id => GpuLabel(pts, id)));
            var idx = gpuIds.IndexOf(gpuFilter);
            var box = new ComboBox
            {
                ItemsSource = labels, SelectedIndex = idx >= 0 ? idx + 1 : 0, FontSize = 12, MinWidth = 150,
                VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Right
            };
            ToolTip.SetTip(box, "Graphics device");
            box.SelectionChanged += (_, _) =>
            {
                if (building || box.SelectedIndex < 0) return;
                var next = box.SelectedIndex == 0 ? "" : gpuIds[box.SelectedIndex - 1];
                if (next == gpuFilter) return;
                gpuFilter = next;
                Render();
            };
            Grid.SetColumn(box, 1);
            gfxHead.Children.Add(box);
        }
        pageHost.Children.Add(gfxHead);
        if (gpuIds.Count == 0)
        {
            pageHost.Children.Add(Ui.Box(Ui.T("No GPU metrics reported in this range.", 12.5, fg: Ui.MutedBrush)));
        }
        else
        {
            if (r.Gpus.Count > 0) pageHost.Children.Add(GpuReadingsPanel(r, pts, gpuIds));
            var shown = gpuFilter != "" && gpuIds.Contains(gpuFilter) ? new List<string> { gpuFilter } : gpuIds;
            VSeries[] Gpus(Func<GpuReading, double?> pick) => shown.Select(id => new VSeries(GpuLabel(pts, id),
                Ui.GpuColors[Math.Max(0, gpuIds.IndexOf(id)) % Ui.GpuColors.Length],
                pts.Select(p =>
                {
                    var g = p.Gpus.FirstOrDefault(x => x.Id == id);
                    if (g == null) return null;
                    var v = pick(g);
                    return v is { } d && !double.IsNaN(d) ? d : (double?)null;
                }).ToArray())).ToArray();
            double? Pct2(double? a, double? b) => a is { } x && b is > 0 ? x / b * 100 : (double?)null;
            var primary = shown.Count == 1 ? r.Gpus.FirstOrDefault(g => g.Id == shown[0]) : null;
            var uCurrent = primary != null ? primary.U : (shown.Count == 0 ? (double?)null : shown.Max(id => r.Gpus.FirstOrDefault(g => g.Id == id)?.U));
            double? vramCurrent = shown.Select(id => { var g = r.Gpus.FirstOrDefault(x => x.Id == id); return g == null ? (double?)null : Pct2(g.Mu, g.Mt); }).Where(v => v.HasValue).Select(v => v!.Value).DefaultIfEmpty(double.NaN).Max();
            if (double.IsNaN(vramCurrent.Value)) vramCurrent = null;
            double? powerCurrent = shown.Select(id => r.Gpus.FirstOrDefault(x => x.Id == id)?.P).Where(v => v.HasValue).Select(v => v!.Value).DefaultIfEmpty(double.NaN).Max();
            if (double.IsNaN(powerCurrent.Value)) powerCurrent = null;
            double? tempCurrent = shown.Select(id => r.Gpus.FirstOrDefault(x => x.Id == id)?.Temp).Where(v => v.HasValue).Select(v => v!.Value).DefaultIfEmpty(double.NaN).Max();
            if (double.IsNaN(tempCurrent.Value)) tempCurrent = null;
            pageHost.Children.Add(ChartGrid(new List<Control>
            {
                ChartCard("GPU utilization", Ico.Gpu, Ui.GpuColor, Ui.Pct(uCurrent), null, pts, Gpus(g => g.U), pct, 0, 100, true),
                ChartCard("VRAM usage", Ico.Memory, Ui.GpuColor, Ui.Pct(vramCurrent), null, pts, Gpus(g => Pct2(g.Mu, g.Mt)), pct, 0, 100, true),
                ChartCard("GPU power", Ico.Bolt, Ui.GpuColor, Ui.Watts(powerCurrent), null, pts, Gpus(g => g.P), v => v.ToString("0", Inv) + " W", 0, null),
                ChartCard("GPU temperature", Ico.Thermo, Ui.GpuColor, Ui.Temp(tempCurrent), null, pts, Gpus(g => g.Temp), v => v.ToString("0", Inv) + " °C", null, null)
            }));
        }
        pageHost.Children.Add(PowerLimitsCard());

        // ---------------- Storage and network ----------------
        pageHost.Children.Add(SectionLabel("Storage and network", Ico.Disk));
        var diskTotal = pts.AsEnumerable().Reverse().Select(p => p.DiskTotal).FirstOrDefault(v => v is > 0);
        var diskUsed = r.DiskUsed;
        var diskByCapacity = diskTotal is > 0;
        pageHost.Children.Add(ChartGrid(new List<Control>
        {
            diskByCapacity
                ? ChartCard("Root disk usage", Ico.Disk, Ui.DiskColor, diskUsed is { } du ? $"{du:0} GiB" : Ui.Pct(r.DiskPct), $"/ {diskTotal:0} GiB", pts,
                    new[] { new VSeries("Used", Ui.DiskColor, pts.Select(p => p.DiskUsed).ToArray()) }, v => v.ToString("0", Inv) + " GiB", 0, null)
                : ChartCard("Root disk usage", Ico.Disk, Ui.DiskColor, Ui.Pct(r.DiskPct), null, pts,
                    new[] { new VSeries("Used", Ui.DiskColor, pts.Select(p => p.DiskPct).ToArray()) }, pct, 0, 100, true),
            ChartCard("Host network", Ico.Network, Ui.CpuColor, Ui.Rate((r.NetRx ?? 0) + (r.NetTx ?? 0)), null, pts,
                new[]
                {
                    new VSeries("Received", Ui.CpuColor, pts.Select(p => p.NetRx).ToArray()),
                    new VSeries("Sent", Ui.GpuColor, pts.Select(p => p.NetTx).ToArray())
                }, v => Ui.Rate(v), 0, null),
            ChartCard("Load average", Ico.Trend, Ui.CpuColor, r.Load1 is { } l1 ? l1.ToString("0.00", Inv) : "—", null, pts,
                new[]
                {
                    new VSeries("1 min", Ui.CpuColor, pts.Select(p => p.Load1).ToArray()),
                    new VSeries("5 min", Ui.GpuColor, pts.Select(p => p.Load5).ToArray()),
                    new VSeries("15 min", Ui.MemoryColor, pts.Select(p => p.Load15).ToArray())
                }, v => v.ToString("0.00", Inv), 0, null)
        }));

        // ---------------- Fans ----------------
        BuildFansSection();

        // ---------------- Docker ----------------
        var names = pts.SelectMany(p => p.Containers.Select(c => c.Name)).Where(n => !string.IsNullOrEmpty(n)).Distinct()
            .OrderBy(n => n, StringComparer.OrdinalIgnoreCase).ToList();
        var dockerHead = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        dockerHead.Children.Add(SectionLabel("Docker", Ico.Box));
        if (names.Count > 1)
        {
            var labels = new List<string> { "All containers" };
            labels.AddRange(names);
            var idx = names.IndexOf(containerFilter);
            var box = new ComboBox
            {
                ItemsSource = labels, SelectedIndex = idx >= 0 ? idx + 1 : 0, FontSize = 12, MinWidth = 150,
                VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Right
            };
            ToolTip.SetTip(box, "Docker container");
            box.SelectionChanged += (_, _) =>
            {
                if (building || box.SelectedIndex < 0) return;
                var next = box.SelectedIndex == 0 ? "" : names[box.SelectedIndex - 1];
                if (next == containerFilter) return;
                containerFilter = next;
                Render();
            };
            Grid.SetColumn(box, 1);
            dockerHead.Children.Add(box);
        }
        pageHost.Children.Add(dockerHead);
        if (names.Count == 0 && r.Containers.Count == 0)
        {
            pageHost.Children.Add(Ui.Box(Ui.T("No container metrics reported in this range.", 12.5, fg: Ui.MutedBrush)));
        }
        else
        {
            double?[] DockerCpu() => pts.Select(p =>
            {
                var cs = p.Containers.Where(c => containerFilter == "" || c.Name == containerFilter).ToList();
                return cs.Count == 0 ? (double?)null : cs.Sum(c => c.Cpu ?? 0);
            }).ToArray();
            double?[] DockerMem() => pts.Select(p =>
            {
                var cs = p.Containers.Where(c => containerFilter == "" || c.Name == containerFilter).ToList();
                return cs.Count == 0 ? (double?)null : cs.Sum(c => c.Memory ?? 0) / 1073741824.0;
            }).ToArray();
            var cpuNow = DockerCpu().LastOrDefault(v => v.HasValue);
            var memNow = DockerMem().LastOrDefault(v => v.HasValue);
            pageHost.Children.Add(ChartGrid(new List<Control>
            {
                ChartCard("Docker CPU usage", Ico.Cpu, Ui.DockerColor, Ui.Pct(cpuNow), null, pts,
                    new[] { new VSeries("CPU", Ui.DockerColor, DockerCpu()) }, pct, 0, 100, true),
                ChartCard("Docker RAM usage", Ico.Memory, Ui.MemoryColor, memNow is { } mn ? gib1(mn) : "—", null, pts,
                    new[] { new VSeries("Used memory", Ui.MemoryColor, DockerMem()) }, gib1, 0, null),
                ContainersCard(r)
            }));
        }
    }
}
