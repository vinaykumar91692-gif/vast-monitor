using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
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
    string temperatureFilter = "", fanFilter = "", containerQuery = "";
    static readonly string[] VitalsRanges = { "Live", "15 minutes", "1 hour", "6 hours", "12 hours", "24 hours" };
    PowerInfo? powerInfo;
    FansInfo? fansInfo;
    string controlsError = "", controlsRefreshError = "";
    string controlsBusyKey = "";
    long controlsRevision;
    bool controlDragging, controlsLoading;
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

    void ResetVitalsFilters() => gpuFilter = containerFilter = temperatureFilter = fanFilter = containerQuery = "";

    void ForgetHost()
    {
        if (hostInfo != null)
        {
            var existing = store.Hosts.FirstOrDefault(h => HostKey(h) == HostKey(hostInfo));
            if (existing != null) store.Hosts.Remove(existing);
        }
        host = null; hostInfo = null; reading = null; hostError = null;
        ResetControls();
        ResetVitalsFilters();
        pollTimer?.Stop();
        vitalsHistory.Clear();
        var next = store.Hosts.FirstOrDefault();
        store.SelectedHost = next != null ? HostKey(next) : "";
        Store.Save(store);
        RestartFleet();
        Render();
        if (next != null) _ = ConnectHostAsync(next, null);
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
        Func<double, string> fmt, double? fixedMin, double? fixedMax, bool percent = false, Func<double, string>? axisFmt = null)
    {
        var valBlock = Ui.T(valueText, 22, FontWeight.SemiBold);
        var chart = new VitalsChart
        {
            Series = series.Select(s => new VitalsChart.LineSeries { Name = s.Name, Color = s.Color, Values = s.Values }).ToList(),
            Times = pts.Select(p => p.Time).ToArray(),
            Format = fmt, AxisFormat = axisFmt, FixedMin = fixedMin, FixedMax = fixedMax,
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

    Control VitalsHostHeader(bool showRange = true)
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto,Auto,Auto,Auto") };
        g.Children.Add(new Border
        {
            Width = 42, Height = 42, CornerRadius = new CornerRadius(12), Background = Ui.ControlBrush,
            Child = Ui.Icon(Ico.Server, 18), VerticalAlignment = VerticalAlignment.Center
        });
        var info = new StackPanel { Spacing = 3, Margin = new Thickness(13, 0, 12, 0), VerticalAlignment = VerticalAlignment.Center };
        var switcherRows = HostRows();
        var activeDemo = demo ? switcherRows.FirstOrDefault(x => x.Selected) : null;
        var name = activeDemo != null ? activeDemo.Name : hostInfo?.Name is { Length: > 0 } hn ? hn : !string.IsNullOrEmpty(reading?.Name) && reading!.Name != "Linux host" ? reading!.Name : host != null ? "Linux host" : "System telemetry";
        info.Children.Add(Ui.T(name, 18, FontWeight.SemiBold));
        var sub = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7 };
        if (host != null)
        {
            var label = "Direct agent";
            sub.Children.Add(Ui.T($"{label} · {hostInfo?.Ip}:{hostInfo?.Port}", 12, fg: Ui.MutedBrush));
        }
        else if (demo) sub.Children.Add(Ui.T($"Sample data · {activeDemo?.Address ?? "192.168.1.10:9455"}", 12, fg: Ui.MutedBrush));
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
        if (host != null || demo || reading != null)
        {
            if (switcherRows.Count > 1)
            {
                var picker = HostSwitcherPicker(switcherRows);
                Grid.SetColumn(picker, col++);
                g.Children.Add(picker);
            }
            if (showRange && reading != null)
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
            }

            if (reading != null)
            {
                var fresh = demo || Math.Abs((DateTime.Now - reading.Time.ToLocalTime()).TotalSeconds) <= 15 || Math.Abs((DateTime.UtcNow - reading.Time).TotalSeconds) <= 15;
                var chip = StatusChip(fresh ? "Live" : "Stale", fresh ? Ui.GoodColor : Color.Parse("#E0A040"));
                Grid.SetColumn(chip, col++);
                g.Children.Add(chip);
            }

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

    Control HostSwitcherPicker(List<HostRow> rows)
    {
        var active = rows.FirstOrDefault(r => r.Selected) ?? rows[0];
        var labelRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7, VerticalAlignment = VerticalAlignment.Center };
        labelRow.Children.Add(new Avalonia.Controls.Shapes.Ellipse
        {
            Width = 7, Height = 7, Fill = new SolidColorBrush(active.StatusColor), VerticalAlignment = VerticalAlignment.Center
        });
        var activeName = Ui.T(active.Name, 12.5, FontWeight.Medium);
        activeName.MaxWidth = 160;
        labelRow.Children.Add(activeName);
        var countBadge = new Border
        {
            CornerRadius = new CornerRadius(99), Padding = new Thickness(6, 1),
            Background = new SolidColorBrush(Ui.Alpha(Ui.InkColor, 0.12)),
            Child = Ui.T(rows.Count.ToString(Inv), 10.5, FontWeight.SemiBold, Ui.MutedBrush),
            VerticalAlignment = VerticalAlignment.Center
        };
        labelRow.Children.Add(countBadge);
        labelRow.Children.Add(Ui.Icon("M7 15l5 5 5-5M7 9l5-5 5 5", 11, Ui.MutedBrush, 2.0));

        var trigger = new Button
        {
            Content = labelRow,
            Background = Ui.ControlBrush,
            BorderBrush = Ui.LineBrush,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(99),
            Padding = new Thickness(11, 5),
            Margin = new Thickness(6, 0, 8, 0),
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Right,
            Focusable = false,
            Cursor = new Cursor(StandardCursorType.Hand)
        };
        ToolTip.SetTip(trigger, $"Switch host ({rows.Count} saved)");
        Avalonia.Automation.AutomationProperties.SetName(trigger, $"Switch host, {active.Name}, {rows.Count} saved");

        var flyout = new Flyout { Placement = PlacementMode.BottomEdgeAlignedRight };
        var pop = new StackPanel { Spacing = 8, Width = 316 };
        var searchBox = new TextBox { Watermark = "Search hosts…", FontSize = 12.5 };
        var listHost = new StackPanel { Spacing = 3 };
        var listScroll = new ScrollViewer
        {
            Content = listHost, MaxHeight = 280,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
        };

        void Fill(string filter)
        {
            listHost.Children.Clear();
            var q = filter.Trim().ToLowerInvariant();
            var matches = string.IsNullOrEmpty(q)
                ? rows
                : rows.Where(h => h.Name.ToLowerInvariant().Contains(q) || h.Address.ToLowerInvariant().Contains(q)).ToList();
            if (matches.Count == 0)
            {
                var empty = Ui.T("No hosts match this filter.", 12.5, fg: Ui.MutedBrush);
                empty.HorizontalAlignment = HorizontalAlignment.Center;
                empty.Margin = new Thickness(0, 14);
                listHost.Children.Add(empty);
                return;
            }
            foreach (var h in matches)
            {
                var rowGrid = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto,Auto") };
                var dot = new Avalonia.Controls.Shapes.Ellipse
                {
                    Width = 7, Height = 7, Fill = new SolidColorBrush(h.StatusColor),
                    VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 9, 0)
                };
                rowGrid.Children.Add(dot);

                var textStack = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
                textStack.Children.Add(Ui.T(h.Name, 13, h.Selected ? FontWeight.SemiBold : FontWeight.Medium));
                textStack.Children.Add(Ui.T(h.Address, 11, fg: Ui.MutedBrush));
                Grid.SetColumn(textStack, 1);
                rowGrid.Children.Add(textStack);

                var detail = HostPillSummary(h);
                if (!string.IsNullOrEmpty(detail))
                {
                    var det = Ui.T(detail, 11.5, fg: Ui.MutedBrush);
                    det.Margin = new Thickness(10, 0, h.Selected ? 8 : 0, 0);
                    Grid.SetColumn(det, 2);
                    rowGrid.Children.Add(det);
                }
                if (h.Selected)
                {
                    var check = Ui.Icon("M20 6L9 17l-5-5", 12, Ui.GoodBrush, 2.4);
                    Grid.SetColumn(check, 3);
                    rowGrid.Children.Add(check);
                }

                var captured = h;
                var rowBtn = new Button
                {
                    Content = rowGrid,
                    Background = h.Selected ? Ui.ControlBrush : Brushes.Transparent,
                    BorderThickness = new Thickness(0),
                    CornerRadius = new CornerRadius(9),
                    Padding = new Thickness(10, 7),
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Focusable = false,
                    Cursor = new Cursor(StandardCursorType.Hand)
                };
                ToolTip.SetTip(rowBtn, string.IsNullOrEmpty(h.Error) ? $"{h.Address} · {h.StatusLabel}" : h.Error);
                rowBtn.Click += (_, _) =>
                {
                    flyout.Hide();
                    if (captured.Selected) return;
                    if (demo) SelectDemoHost(captured.Id);
                    else
                    {
                        var target = store.Hosts.FirstOrDefault(x => HostKey(x) == captured.Id);
                        if (target != null) _ = SelectHostAsync(target);
                    }
                };
                listHost.Children.Add(rowBtn);
            }
        }

        searchBox.TextChanged += (_, _) => Fill(searchBox.Text ?? "");
        flyout.Opened += (_, _) => { searchBox.Text = ""; Fill(""); };
        pop.Children.Add(searchBox);
        pop.Children.Add(Ui.Divider());
        pop.Children.Add(listScroll);
        flyout.Content = pop;
        trigger.Flyout = flyout;
        return trigger;
    }

    static string HostPillSummary(HostRow host)
    {
        if (host.Reading == null) return host.StatusLabel;
        if (host.Reading.Gpus.Count > 0)
        {
            var gpus = $"{host.Reading.Gpus.Count} GPU{(host.Reading.Gpus.Count == 1 ? "" : "s")}";
            return host.Reading.GpuTemp is { } t ? $"{gpus} · {t:0}°C" : gpus;
        }
        return host.Reading.Cpu is { } cpu ? $"CPU {cpu:0}%" : "";
    }

    string GpuLabel(List<Reading> pts, string id)
    {
        var name = pts.SelectMany(p => p.Gpus).Where(g => g.Id == id && !string.IsNullOrEmpty(g.Name)).Select(g => g.Name).FirstOrDefault()
                   ?? reading?.Gpus.FirstOrDefault(g => g.Id == id)?.Name ?? "";
        return string.IsNullOrEmpty(name) ? $"GPU {id}" : $"GPU {id} · {name}";
    }

    Control GpuReadingsHeader(Reading r, IEnumerable<GpuReading> gpus)
    {
        var head = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        var left = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        left.Children.Add(Ui.T("Latest GPU readings", 14.5, FontWeight.SemiBold));
        left.Children.Add(Ui.T(r.Time.ToLocalTime().ToString("h:mm:ss tt", Inv), 12, fg: Ui.MutedBrush));
        head.Children.Add(left);
        var rows = gpus.ToList();
        var powers = rows.Select(g => g.P).Where(p => p.HasValue).Select(p => p!.Value).ToList();
        if (powers.Count > 0)
        {
            var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right };
            right.Children.Add(Ui.T(powers.Count == rows.Count ? "Combined draw" : $"Reported draw ({powers.Count}/{rows.Count})", 12, fg: Ui.MutedBrush));
            right.Children.Add(Ui.T(Ui.Watts(powers.Sum()), 12.5, FontWeight.SemiBold));
            Grid.SetColumn(right, 1);
            head.Children.Add(right);
        }
        return head;
    }

    Control GpuReadingsPanel(Reading r, List<Reading> pts, List<string> ids)
    {
        var sp = new StackPanel { Spacing = 8 };
        var rows = ids.Where(id => r.Gpus.Any(x => x.Id == id)).ToList();
        sp.Children.Add(GpuReadingsHeader(r, rows.Select(id => r.Gpus.First(x => x.Id == id))));
        if (rows.Count == 0) return Ui.Box(sp);
        var tableRows = rows.Select(id =>
        {
            var gpu = r.Gpus.First(x => x.Id == id);
            var vram = gpu.Mu is { } mu && gpu.Mt is > 0 ? $"{mu / 1024:0.0} / {gpu.Mt / 1024:0.0} GiB" : "—";
            return new[] { GpuLabel(pts, id), Ui.Pct(gpu.U), vram, Ui.Temp1(gpu.Temp), Ui.Temp1(gpu.HotspotTemp), Ui.Temp1(gpu.MemoryTemp), Ui.Temp1(gpu.HotspotDelta), Ui.Watts(gpu.P) };
        }).ToList();
        var g = Ui.GpuTable(Ui.GpuTableColumns(), Ui.GpuHeaders, tableRows, 12, 12);
        sp.Children.Add(GpuTableScroll(g));
        return Ui.Box(sp);
    }

    static string ContainerHealth(string? health) => health?.ToLowerInvariant() switch
    {
        "healthy" => "Healthy", "unhealthy" => "Unhealthy", "starting" => "Starting", _ => "None"
    };

    static string ContainerNet(ContainerInfo c)
    {
        var values = new[] { c.Received, c.Sent }.Where(v => v.HasValue).Select(v => v!.Value).ToList();
        return values.Count == 0 ? "—" : Ui.Rate(values.Sum());
    }

    Control ContainerRow(string[] cells, bool header, bool selected, Action? click)
    {
        var widths = new[] { 140.0, 60, 88, 96, 72, 150, 140, 84 };
        var right = new[] { false, true, true, true, false, false, false, true };
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto,Auto,Auto,Auto,Auto,Auto,Auto") };
        for (var i = 0; i < cells.Length; i++)
        {
            var tb = header ? Ui.T(cells[i], 12, fg: Ui.MutedBrush) : Ui.T(cells[i], 12.5, i == 0 ? FontWeight.Medium : null);
            tb.MinWidth = widths[i];
            tb.MinHeight = header ? 18 : 20;
            tb.TextAlignment = right[i] ? TextAlignment.Right : TextAlignment.Left;
            tb.Margin = new Thickness(0, 0, i == cells.Length - 1 ? 0 : 16, 0);
            ToolTip.SetTip(tb, cells[i]);
            Grid.SetColumn(tb, i);
            g.Children.Add(tb);
        }
        if (header) return g;
        var border = new Border
        {
            Child = g, Padding = new Thickness(6, 7), CornerRadius = new CornerRadius(6),
            Background = selected ? Ui.ControlBrush : Brushes.Transparent,
            Cursor = new Cursor(StandardCursorType.Hand)
        };
        border.PointerPressed += (_, _) => click?.Invoke();
        return border;
    }

    Control ContainersTable(Reading r, List<Reading> pts)
    {
        var latest = pts.LastOrDefault(p => p.Containers.Count > 0);
        var items = (latest?.Containers ?? r.Containers)
            .OrderByDescending(c => c.Cpu ?? -1).ThenBy(c => c.Name, StringComparer.OrdinalIgnoreCase).ToList();
        var updated = (latest?.Time ?? r.Time).ToLocalTime().ToString("h:mm:ss tt", Inv);
        var sp = new StackPanel { Spacing = 10 };
        var head = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        var titles = new StackPanel { Spacing = 3 };
        var titleRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        titleRow.Children.Add(Ui.Icon(Ico.Box, 14));
        titleRow.Children.Add(Ui.T("All Containers", 14.5, FontWeight.SemiBold));
        titles.Children.Add(titleRow);
        titles.Children.Add(Ui.T("Click on a container to view more information.", 12, fg: Ui.MutedBrush));
        head.Children.Add(titles);
        var filter = new TextBox
        {
            Watermark = "Filter…", Text = containerQuery, Width = 190, FontSize = 12.5,
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top
        };
        ToolTip.SetTip(filter, "Filter containers");
        Grid.SetColumn(filter, 1);
        head.Children.Add(filter);
        sp.Children.Add(head);
        var tableHost = new StackPanel();
        var scroll = new ScrollViewer
        {
            Content = tableHost, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled
        };
        void UpdateWidth() => tableHost.MinWidth = Math.Max(850, scroll.Viewport.Width);
        scroll.PropertyChanged += (_, e) => { if (e.Property == ScrollViewer.ViewportProperty) UpdateWidth(); };
        void Fill()
        {
            tableHost.Children.Clear();
            var q = containerQuery.Trim().ToLowerInvariant();
            if (items.Count == 0)
            {
                tableHost.Children.Add(Ui.T("No containers in the latest sample.", 12.5, fg: Ui.MutedBrush));
                return;
            }
            tableHost.Children.Add(ContainerRow(new[] { "Name", "CPU", "Memory", "Net", "Health", "Image", "Status", "Updated" }, true, false, null));
            var shown = 0;
            foreach (var c in items)
            {
                if (q != "" && !c.Name.ToLowerInvariant().Contains(q) && !c.Image.ToLowerInvariant().Contains(q)) continue;
                shown++;
                tableHost.Children.Add(new Border { Height = 1, Background = Ui.LineBrush });
                tableHost.Children.Add(ContainerRow(new[]
                {
                    c.Name, Ui.Pct(c.Cpu),
                    c.Memory is { } mem ? (mem / 1073741824.0).ToString("0.0", Inv) + " GiB" : "—",
                    ContainerNet(c), ContainerHealth(c.Health),
                    string.IsNullOrEmpty(c.Image) ? "—" : c.Image,
                    string.IsNullOrEmpty(c.Status) ? "—" : c.Status, updated
                }, false, containerFilter == c.Name, () => { containerFilter = c.Name; Render(); }));
            }
            if (shown == 0) tableHost.Children.Add(Ui.T("No containers match this filter.", 12.5, fg: Ui.MutedBrush));
        }
        filter.TextChanged += (_, _) => { containerQuery = filter.Text ?? ""; Fill(); };
        sp.Children.Add(scroll);
        Fill();
        return Ui.Box(sp);
    }

    Control SensorCard(List<Reading> pts, string title, string icon, Color color, string extreme, List<string> names, string current,
        Func<double, string> fmt, double fixedMin, double? fixedMax, Func<Reading, string?, double?> pick, Action<string> select)
    {
        var chosen = names.Contains(current) ? current : null;
        var values = pts.Select(p => pick(p, chosen)).ToArray();
        var last = values.LastOrDefault(v => v.HasValue && !double.IsNaN(v.Value));
        var card = ChartCard(title, icon, color, last.HasValue ? fmt(last.Value) : "—", null, pts,
            new[] { new VSeries(chosen ?? extreme, color, values) }, fmt, fixedMin, fixedMax, false, v => v.ToString("0.#", Inv));
        if (names.Count == 0) return card;
        var labels = new List<string> { extreme };
        labels.AddRange(names);
        var box = new ComboBox
        {
            ItemsSource = labels, SelectedIndex = chosen != null ? names.IndexOf(chosen) + 1 : 0, FontSize = 12, MinWidth = 150,
            HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 0, 0, 7)
        };
        ToolTip.SetTip(box, title);
        box.SelectionChanged += (_, _) =>
        {
            if (building || box.SelectedIndex < 0) return;
            var next = box.SelectedIndex == 0 ? "" : names[box.SelectedIndex - 1];
            if (next != (chosen ?? "")) select(next);
        };
        var wrap = new StackPanel();
        wrap.Children.Add(box);
        wrap.Children.Add(card);
        return wrap;
    }

    void BuildVitals()
    {
        pageHost.Children.Add(VitalsHostHeader());
        if (host == null && reading == null)
        {
            var note = new StackPanel { Spacing = 6 };
            note.Children.Add(Ui.T(hostError ?? "Connect a host to see system and container metrics.", 12.5, fg: hostError != null ? Ui.BadBrush : Ui.MutedBrush, wrap: true));
            note.Children.Add(Ui.T("Direct agent: enter the host address, port and password from the host’s setup.", 12, fg: Ui.MutedBrush, wrap: true));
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
            var ramSeries = new List<VSeries> { new("Used memory", Ui.MemoryColor, pts.Select(p => p.RamUsed).ToArray()) };
            if (pts.Any(p => p.CacheUsed is not null))
                ramSeries.Add(new VSeries("Cache / Buffers", Ui.FanColor, pts.Select(p => p.CacheUsed).ToArray()));
            var systemCards = new List<Control>
            {
                ChartCard("CPU usage", Ico.Cpu, Ui.CpuColor, Ui.Pct(r.Cpu), null, pts,
                    new[] { new VSeries("Total CPU", Ui.CpuColor, pts.Select(p => p.Cpu).ToArray()) }, pct, 0, 100, true),
                ChartCard("RAM usage", Ico.Memory, Ui.MemoryColor, ramCurrent is { } rc ? gib1(rc) : "—", "/ " + gib1(rt), pts,
                    ramSeries.ToArray(), gib1, 0, null)
            };
            pageHost.Children.Add(ChartGrid(systemCards));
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
            Func<double, string> axisNumber = v => v.ToString("0.#", Inv);
            pageHost.Children.Add(ChartGrid(new List<Control>
            {
                ChartCard("GPU utilization", Ico.Gpu, Ui.GpuColor, Ui.Pct(uCurrent), null, pts, Gpus(g => g.U), pct, 0, 100, true, axisNumber),
                ChartCard("VRAM usage", Ico.Memory, Ui.GpuColor, Ui.Pct(vramCurrent), null, pts, Gpus(g => Pct2(g.Mu, g.Mt)), pct, 0, 100, true, axisNumber),
                ChartCard("GPU power", Ico.Bolt, Ui.GpuColor, Ui.Watts(powerCurrent), null, pts, Gpus(g => g.P), v => v.ToString("0", Inv) + " W", 0, null, axisFmt: axisNumber),
                ChartCard("GPU temperature", Ico.Thermo, Ui.GpuColor, Ui.Temp1(tempCurrent), null, pts, Gpus(g => g.Temp), v => Ui.Temp1(v), null, null, axisFmt: axisNumber),
                ChartCard("GPU hotspot", Ico.Thermo, Ui.GpuColor, Ui.Temp1(shown.Select(id => r.Gpus.FirstOrDefault(g => g.Id == id)?.HotspotTemp).Max()), null, pts, Gpus(g => g.HotspotTemp), v => Ui.Temp1(v), null, null, axisFmt: axisNumber),
                ChartCard("GPU memory temperature", Ico.Thermo, Ui.GpuColor, Ui.Temp1(shown.Select(id => r.Gpus.FirstOrDefault(g => g.Id == id)?.MemoryTemp).Max()), null, pts, Gpus(g => g.MemoryTemp), v => Ui.Temp1(v), null, null, axisFmt: axisNumber)
            }));
        }

        // ---------------- Storage and network ----------------
        pageHost.Children.Add(SectionLabel("Storage and network", Ico.Disk));
        var diskTotal = pts.AsEnumerable().Reverse().Select(p => p.DiskTotal).FirstOrDefault(v => v is > 0);
        var diskUsed = r.DiskUsed;
        var diskByCapacity = diskTotal is > 0;
        var storageCards = new List<Control>
        {
            diskByCapacity
                ? ChartCard("Root disk usage", Ico.Disk, Ui.DiskColor, diskUsed is { } du ? $"{du:0} GiB" : Ui.Pct(r.DiskPct), $"/ {diskTotal:0} GiB", pts,
                    new[] { new VSeries("Used", Ui.DiskColor, pts.Select(p => p.DiskUsed).ToArray()) }, v => v.ToString("0", Inv) + " GiB", 0, null)
                : ChartCard("Root disk usage", Ico.Disk, Ui.DiskColor, Ui.Pct(r.DiskPct), null, pts,
                    new[] { new VSeries("Used", Ui.DiskColor, pts.Select(p => p.DiskPct).ToArray()) }, pct, 0, 100, true),
            ChartCard("Root disk I/O", Ico.Swap, Ui.CpuColor, Ui.Rate((r.DiskRead ?? 0) + (r.DiskWrite ?? 0)), null, pts,
                new[]
                {
                    new VSeries("Read", Ui.CpuColor, pts.Select(p => p.DiskRead).ToArray()),
                    new VSeries("Write", Ui.MemoryColor, pts.Select(p => p.DiskWrite).ToArray())
                }, v => Ui.Rate(v), 0, null),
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
        };
        var swapTotal = pts.AsEnumerable().Reverse().Select(p => p.SwapTotal).FirstOrDefault(v => v is > 0);
        if (swapTotal is { } swapCap)
            storageCards.Add(ChartCard("Swap usage", Ico.Swap, Ui.MemoryColor, r.SwapUsed is { } swapUsed ? gib1(swapUsed) : "—", "/ " + gib1(swapCap), pts,
                new[] { new VSeries("Used swap", Ui.MemoryColor, pts.Select(p => p.SwapTotal is > 0 ? p.SwapUsed : null).ToArray()) }, gib1, 0, null));
        pageHost.Children.Add(ChartGrid(storageCards));

        // ---------------- Sensors ----------------
        var tempNames = pts.SelectMany(p => p.Temps.Keys).Concat(r.Temps.Keys).Distinct()
            .OrderBy(n => n, StringComparer.OrdinalIgnoreCase).ToList();
        var fanNames = pts.SelectMany(p => p.Fans.Keys).Concat(r.Fans.Keys).Distinct()
            .OrderBy(n => n, StringComparer.OrdinalIgnoreCase).ToList();
        var fanTop = pts.SelectMany(p => p.Fans.Values).DefaultIfEmpty(0).Max() <= 1000 ? 1000.0 : (double?)null;
        pageHost.Children.Add(SectionLabel("Sensors", Ico.Thermo));
        pageHost.Children.Add(ChartGrid(new List<Control>
        {
            SensorCard(pts, "Temperature", Ico.Thermo, Ui.DockerColor, "Hottest sensor", tempNames, temperatureFilter,
                v => Ui.Temp1(v), 0, 100,
                (p, name) => name != null ? (p.Temps.TryGetValue(name, out var tv) ? tv : (double?)null)
                    : (p.Temps.Count > 0 ? p.Temps.Values.Max() : (double?)null),
                name => { temperatureFilter = name; Render(); }),
            SensorCard(pts, "Fan speeds", Ico.Fan, Ui.FanColor, "Fastest fan", fanNames, fanFilter,
                v => v.ToString("0", Inv) + " RPM", 0, fanTop,
                (p, name) => name != null ? (p.Fans.TryGetValue(name, out var fv) ? fv : (double?)null)
                    : (p.Fans.Count > 0 ? p.Fans.Values.Max() : (double?)null),
                name => { fanFilter = name; Render(); })
        }));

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
        var dockerNotice = r.DockerStatus switch
        {
            "disabled" => "Docker collection is disabled in the agent. Review the agent configuration.",
            "failed" => "Docker collection failed. Check Docker and the agent user's access.",
            "starting" => "Waiting for the first Docker reading.",
            "ok" when r.Containers.Count == 0 => "No running containers reported in the latest sample.",
            _ => ""
        };
        if (dockerNotice != "") pageHost.Children.Add(Ui.Box(Ui.T(dockerNotice, 12.5, fg: Ui.MutedBrush)));
        if (r.DockerMetadataStatus == "failed")
            pageHost.Children.Add(Ui.Box(Ui.T("Docker container metadata could not be collected. Check Docker and the agent user's access.", 12.5, fg: Ui.MutedBrush)));
        if (names.Count == 0 && r.Containers.Count == 0)
        {
            if (dockerNotice == "") pageHost.Children.Add(Ui.Box(Ui.T("No container metrics reported in this range.", 12.5, fg: Ui.MutedBrush)));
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
            double?[] DockerRate(Func<ContainerInfo, double?> pick) => pts.Select(p =>
            {
                var values = p.Containers.Where(c => containerFilter == "" || c.Name == containerFilter)
                    .Select(pick).Where(v => v.HasValue).Select(v => v!.Value).ToList();
                return values.Count == 0 ? (double?)null : values.Sum();
            }).ToArray();
            var cpuNow = DockerCpu().LastOrDefault(v => v.HasValue);
            var memNow = DockerMem().LastOrDefault(v => v.HasValue);
            var rx = DockerRate(c => c.Received);
            var tx = DockerRate(c => c.Sent);
            var netNow = rx.LastOrDefault(v => v.HasValue);
            var sentNow = tx.LastOrDefault(v => v.HasValue);
            pageHost.Children.Add(ChartGrid(new List<Control>
            {
                ChartCard("Docker CPU usage", Ico.Cpu, Ui.DockerColor, Ui.Pct(cpuNow), null, pts,
                    new[] { new VSeries("CPU", Ui.DockerColor, DockerCpu()) }, pct, 0, 100, true),
                ChartCard("Docker RAM usage", Ico.Memory, Ui.MemoryColor, memNow is { } mn ? gib1(mn) : "—", null, pts,
                    new[] { new VSeries("Used memory", Ui.MemoryColor, DockerMem()) }, gib1, 0, null),
                ChartCard("Docker network I/O", Ico.Network, Ui.CpuColor, Ui.Rate((netNow ?? 0) + (sentNow ?? 0)), null, pts,
                    new[] { new VSeries("Received", Ui.CpuColor, rx), new VSeries("Sent", Ui.DockerColor, tx) }, v => Ui.Rate(v), 0, null)
            }));
            pageHost.Children.Add(ContainersTable(r, pts));
        }
    }
}
