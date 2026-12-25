using Avalonia;
using Avalonia.Animation;
using Avalonia.Animation.Easings;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Styling;
using Avalonia.Threading;
using System.Globalization;

namespace VastMonitor;

public sealed partial class MainWindow : Window
{
    readonly Store.Data store;
    string? storageError;
    string page = "overview";
    int span = 30;
    Snapshot? snap;
    VastApi? api;
    string? error;
    bool busy;
    HostClient? host;
    HostInfo? hostInfo;
    Reading? reading;
    string? hostError;
    readonly AlertNotifier notifier = new();
    readonly AlertNotifier fleetNotifier = new();
    readonly HostFleet fleet = new();
    readonly UpdateChecker updates = new();
    readonly List<Reading> vitalsHistory = new();
    Button notifyBtn = null!, themeBtn = null!;
    ScrollViewer? scrollHost;
    ScrollViewer? gpuTableScroll;
    readonly Dictionary<string, double> gpuTableOffsets = new();
    DispatcherTimer? pollTimer;
    DispatcherTimer? refreshTimer;

    TextBlock titleBlock = null!, statusText = null!, timeText = null!, noticeText = null!;
    readonly StackPanel pageHost = new() { Spacing = 15 };
    readonly Dictionary<string, Button> navButtons = new();
    readonly Dictionary<string, (TextBlock text, Control icon)> navParts = new();
    Border? navPill;
    bool pendingPill;
    double pillX, pillW;
    string? lastPillPage, lastRenderedPage;
    bool animatePage = true, chartAnimating, hadData;
    Button accountBtn = null!, exportBtn = null!;
    ComboBox currencyBox = null!, periodBox = null!;
    StackPanel? machineList;
    string search = "";
    string sortMode = "Name";
    string statusFilter = "Any status";
    bool building;
    readonly bool demo = Environment.GetCommandLineArgs().Contains("--demo");
    string demoHostId = "demo-1";

    public MainWindow()
    {
        Store.SaveFailed += OnStoreSaveFailed;
        Store.SaveSucceeded += OnStoreSaveSucceeded;
        Store.TryLoad(out var loaded, out var loadError);
        store = loaded;
        if (!string.IsNullOrEmpty(loadError)) storageError = loadError;
        Title = "Vast Monitor";
        Width = 1340; Height = 900; MinWidth = 1060; MinHeight = 700;
        Background = Ui.WindowBrush;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Money.Currency = store.Currency == "USD" ? "USD" : "INR";
        Ui.ApplyTheme(store.Theme == "light", ThemeCatalog.Named(store.ColorTheme), store.GlassTransparency);
        fleet.Updated += OnFleetUpdated;
        BuildChrome();
        Closed += (_, _) =>
        {
            pollTimer?.Stop(); refreshTimer?.Stop(); fleet.Stop(); fleet.Updated -= OnFleetUpdated; Tray.Shutdown();
            Store.SaveFailed -= OnStoreSaveFailed;
            Store.SaveSucceeded -= OnStoreSaveSucceeded;
        };
        _ = InitAsync();
    }

    void OnStoreSaveFailed(string message)
    {
        storageError = message;
        RefreshStorageNotice();
    }

    void OnStoreSaveSucceeded()
    {
        if (storageError == null) return;
        storageError = null;
        RefreshStorageNotice();
    }

    void RefreshStorageNotice()
    {
        if (noticeText == null || building) return;
        noticeText.Foreground = Ui.BadBrush;
        noticeText.Text = string.Join("   ·   ", CurrentNotes());
        noticeText.IsVisible = CurrentNotes().Count > 0;
    }

    List<string> CurrentNotes()
    {
        var notes = new List<string>();
        if (storageError != null) notes.Add(storageError);
        if (error != null) notes.Add(error);
        if (snap != null) notes.AddRange(snap.Errors);
        return notes;
    }

    Button IconBtn(string icon, Action click, string tip)
    {
        var b = new Button
        {
            Content = Ui.Icon(icon, 15), Background = Brushes.Transparent, Padding = new Thickness(7, 6),
            CornerRadius = new CornerRadius(99), BorderThickness = new Thickness(0), Focusable = false,
            VerticalAlignment = VerticalAlignment.Center
        };
        ToolTip.SetTip(b, tip);
        Avalonia.Automation.AutomationProperties.SetName(b, tip);
        b.Click += (_, _) => click();
        return b;
    }

    void RefreshNotifyButton()
    {
        if (notifyBtn == null) return;
        notifyBtn.Content = Ui.Icon(Ico.Bell, 15, store.AlertsEnabled ? Ui.InkBrush : Ui.MutedBrush);
        notifyBtn.Opacity = store.AlertsEnabled ? 1.0 : 0.55;
        ToolTip.SetTip(notifyBtn, store.AlertsEnabled ? "Alerts on — click to mute" : "Alerts off — click to enable");
    }

    void ToggleTheme()
    {
        store.Theme = Ui.Light ? "dark" : "light";
        Store.Save(store);
        Ui.ApplyTheme(store.Theme == "light", ThemeCatalog.Named(store.ColorTheme), store.GlassTransparency);
        RebuildKeepingScroll();
    }

    void RebuildKeepingScroll()
    {
        var y = scrollHost?.Offset.Y ?? 0;
        BuildChrome();
        Render();
        if (y > 0)
            Dispatcher.UIThread.Post(() => { if (scrollHost != null) scrollHost.Offset = new Vector(0, y); }, DispatcherPriority.Background);
    }

    void BuildChrome()
    {
        Background = Ui.WindowBrush;
        if (Application.Current != null) Application.Current.RequestedThemeVariant = Ui.Light ? ThemeVariant.Light : ThemeVariant.Dark;
        navButtons.Clear();
        navParts.Clear();
        if (scrollHost != null) scrollHost.Content = null; // pageHost must be detached before it moves to the new tree

        var root = new Grid { RowDefinitions = new RowDefinitions("Auto,Auto,Auto,*"), Margin = new Thickness(34, 0, 34, 0) };

        // ---- header (macOS-matched: brand capsule, icon tabs, capsule tool cluster) ----
        var header = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto,*"), Height = 67 };
        var brand = new Border
        {
            Background = Ui.PanelBrush, CornerRadius = new CornerRadius(99), Padding = new Thickness(6, 5, 15, 5),
            HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center,
            BorderBrush = Ui.GlassLineBrush, BorderThickness = new Thickness(1)
        };
        var brandRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 9 };
        brandRow.Children.Add(new Border
        {
            Width = 26, Height = 26, CornerRadius = new CornerRadius(9), Background = Ui.AccentBrush,
            Child = new TextBlock { Text = "V", FontSize = 14, FontWeight = FontWeight.Bold, Foreground = Ui.BgBrush, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center }
        });
        brandRow.Children.Add(Ui.T("Vast Monitor", 13.5, FontWeight.SemiBold));
        brand.Child = brandRow;
        header.Children.Add(brand);

        var nav = new Border { Background = Ui.PanelBrush, CornerRadius = new CornerRadius(99), Padding = new Thickness(4), VerticalAlignment = VerticalAlignment.Center, BorderBrush = Ui.GlassLineBrush, BorderThickness = new Thickness(1) };
        var navLayer = new Grid();
        var navStack = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        navPill = new Border
        {
            Background = Ui.AccentBrush, CornerRadius = new CornerRadius(99), HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Stretch, IsHitTestVisible = false, Opacity = 0, Width = 0, Margin = new Thickness(0)
        };
        navLayer.Children.Add(navPill);
        navLayer.Children.Add(navStack);
        pendingPill = true;
        pillX = -1; pillW = -1;
        navStack.LayoutUpdated += (_, _) =>
        {
            if (!navButtons.TryGetValue(page, out var tab) || tab.Bounds.Width <= 0) return;
            var bx = tab.Bounds.X; var bw = tab.Bounds.Width;
            if (pendingPill || Math.Abs(bx - pillX) > 0.5 || Math.Abs(bw - pillW) > 0.5)
            {
                pendingPill = false;
                PlaceNavPill(false);
            }
        };
        foreach (var (key, label, icon) in new[]
                 {
                     ("overview", "Overview", Ico.Grid), ("machines", "Machines", Ico.Monitor), ("vitals", "Vitals", Ico.Pulse),
                     ("controls", "Controls", Ico.Sliders),
                     ("earnings", "Earnings", Ico.Bars), ("alerts", "Alerts", Ico.Bell), ("settings", "Settings", Ico.Gear)
                 })
        {
            var k = key;
            var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
            var ic = Ui.Icon(icon, 13);
            var tx = Ui.T(label, 12, FontWeight.Medium);
            content.Children.Add(ic); content.Children.Add(tx);
            var b = new Button
            {
                Content = content, Background = Brushes.Transparent, Padding = new Thickness(11, 6),
                CornerRadius = new CornerRadius(99), BorderThickness = new Thickness(0), Focusable = false
            };
            Avalonia.Automation.AutomationProperties.SetName(b, label);
            b.Click += (_, _) => Navigate(k);
            navButtons[key] = b;
            navParts[key] = (tx, ic);
            navStack.Children.Add(b);
        }
        nav.Child = navLayer;
        Grid.SetColumn(nav, 1);
        header.Children.Add(nav);

        var rightCap = new Border
        {
            Background = Ui.PanelBrush, CornerRadius = new CornerRadius(99), Padding = new Thickness(4),
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center,
            BorderBrush = Ui.GlassLineBrush, BorderThickness = new Thickness(1)
        };
        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        themeBtn = IconBtn(Ui.Light ? Ico.Moon : Ico.Sun, ToggleTheme, Ui.Light ? "Switch to dark appearance" : "Switch to light appearance");
        right.Children.Add(themeBtn);
        notifyBtn = IconBtn(Ico.Bell, ToggleAlerts, "Alerts on/off");
        right.Children.Add(notifyBtn);
        accountBtn = Ui.Btn("Connect Vast.ai", ShowConnectDialog, false, 12);
        accountBtn.CornerRadius = new CornerRadius(99);
        accountBtn.Padding = new Thickness(12, 5);
        right.Children.Add(accountBtn);
        rightCap.Child = right;
        Grid.SetColumn(rightCap, 2);
        header.Children.Add(rightCap);
        Grid.SetRow(header, 0);
        root.Children.Add(header);

        // ---- title row (title in a glass capsule, round refresh button like macOS) ----
        var titleRow = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto"), Margin = new Thickness(0, 10, 0, 12) };
        var titleStack = new StackPanel { Spacing = 5 };
        titleBlock = Ui.T("Host overview", 27, FontWeight.SemiBold);
        var titleCapsule = new Border
        {
            Background = Ui.PanelBrush, CornerRadius = new CornerRadius(16), Padding = new Thickness(16, 4, 16, 6),
            HorizontalAlignment = HorizontalAlignment.Left, BorderBrush = Ui.GlassLineBrush, BorderThickness = new Thickness(1), Child = titleBlock
        };
        timeText = Ui.T("", 12, fg: Ui.MutedBrush);
        var statusRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(8, 0, 0, 0) };
        statusText = Ui.T("", 12, FontWeight.Medium, Ui.MutedBrush);
        statusRow.Children.Add(statusText);
        statusRow.Children.Add(timeText);
        titleStack.Children.Add(titleCapsule);
        titleStack.Children.Add(statusRow);
        titleRow.Children.Add(titleStack);

        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        var refreshCap = new Border { Background = Ui.PanelBrush, CornerRadius = new CornerRadius(99), Padding = new Thickness(3), BorderBrush = Ui.GlassLineBrush, BorderThickness = new Thickness(1) };
        refreshCap.Child = IconBtn(Ico.Refresh, () =>
        {
            if (page == "controls") { _ = PollAsync(); _ = LoadControlsAsync(true); }
            else _ = RefreshAsync();
        }, "Refresh");
        actions.Children.Add(refreshCap);
        currencyBox = new ComboBox { ItemsSource = new[] { "₹ INR", "$ USD" }, FontSize = 12, MinWidth = 88 };
        currencyBox.SelectedIndex = Money.Inr ? 0 : 1;
        currencyBox.SelectionChanged += (_, _) =>
        {
            if (building || currencyBox.SelectedIndex < 0) return;
            Money.Currency = currencyBox.SelectedIndex == 0 ? "INR" : "USD";
            store.Currency = Money.Currency; Store.Save(store);
            Render();
        };
        actions.Children.Add(currencyBox);
        periodBox = new ComboBox { ItemsSource = new[] { "Last 7 days", "Last 14 days", "Last 30 days", "Last 90 days" }, FontSize = 12, MinWidth = 120 };
        periodBox.SelectedIndex = span == 7 ? 0 : span == 14 ? 1 : span == 30 ? 2 : 3;
        periodBox.SelectionChanged += (_, _) =>
        {
            if (building || periodBox.SelectedIndex < 0) return;
            span = periodBox.SelectedIndex switch { 0 => 7, 1 => 14, 2 => 30, _ => 90 };
            _ = RefreshAsync();
        };
        actions.Children.Add(periodBox);
        exportBtn = Ui.Btn("Export", ExportCsv, false, 12);
        actions.Children.Add(exportBtn);
        Grid.SetColumn(actions, 1);
        titleRow.Children.Add(actions);
        Grid.SetRow(titleRow, 1);
        root.Children.Add(titleRow);

        noticeText = Ui.T("", 12, fg: Ui.BadBrush, wrap: true);
        noticeText.Margin = new Thickness(0, 0, 0, 8);
        noticeText.IsVisible = false;
        Grid.SetRow(noticeText, 2);
        root.Children.Add(noticeText);

        var scroll = new ScrollViewer { Content = pageHost, Margin = new Thickness(0, 0, 0, 16), VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        scrollHost = scroll;
        Grid.SetRow(scroll, 3);
        root.Children.Add(scroll);

        Content = root;
    }

    protected override void OnOpened(EventArgs e)
    {
        base.OnOpened(e);
        try
        {
            Tray.OnOpen = RestoreFromTray;
            Tray.OnExit = ExitFromTray;
            Tray.Initialize(TryGetPlatformHandle()?.Handle ?? IntPtr.Zero);
        }
        catch { }
    }

    void RestoreFromTray()
    {
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Show();
        Activate();
    }

    void ExitFromTray()
    {
        if (Application.Current?.ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop) desktop.Shutdown();
        else Close();
    }

    void ToggleAlerts()
    {
        store.AlertsEnabled = !store.AlertsEnabled;
        Store.Save(store);
        RefreshNotifyButton();
    }

    void EvaluateAlerts()
    {
        var rules = store.Rules;
        var fresh = notifier.Evaluate(AlertEngine.Evaluate(snap, reading, rules), rules.Cooldown);
        foreach (var item in fresh)
            if (rules.Enabled) Tray.Show(item.Title, item.Detail);
    }

    void EvaluateFleetAlerts()
    {
        var rules = store.Rules;
        var fresh = fleetNotifier.Evaluate(AlertEngine.EvaluateFleet(HostRows(), rules), rules.Cooldown);
        foreach (var item in fresh)
            if (rules.Enabled) Tray.Show("Vast Monitor", $"{item.Title}: {item.Detail}");
    }

    void OnFleetUpdated()
    {
        EvaluateFleetAlerts();
        if (page == "overview" || page == "alerts") Render();
    }

    void RestartFleet()
    {
        if (demo) return;
        fleet.Start(store.Hosts, store.SelectedHost);
    }

    List<HostRow> HostRows()
    {
        if (demo) return Demo.HostRows(reading, demoHostId);
        return store.Hosts.Select(h =>
        {
            var id = HostKey(h);
            var fallback = string.IsNullOrEmpty(h.Name) ? $"{h.Ip}:{h.Port}" : h.Name;
            if (id == store.SelectedHost)
            {
                var name = !string.IsNullOrEmpty(host?.Info.Name) ? host!.Info.Name : !string.IsNullOrEmpty(reading?.Name) ? reading!.Name : fallback;
                return new HostRow { Id = id, Name = name, Address = $"{h.Ip}:{h.Port}", Selected = true, Reading = reading, Error = hostError ?? "" };
            }
            var entry = fleet.GetEntry(id);
            return new HostRow { Id = id, Name = entry?.Name ?? fallback, Address = $"{h.Ip}:{h.Port}", Selected = false, Reading = entry?.Reading, Error = entry?.Error ?? "" };
        }).ToList();
    }

    void ApplyDemoHost(string id, DateTime? now = null)
    {
        demoHostId = id;
        var t = now ?? DateTime.Now;
        vitalsHistory.Clear();
        foreach (var r in Demo.HistoryFor(t, id)) vitalsHistory.Add(r);
        reading = vitalsHistory.Count > 0 ? vitalsHistory[^1] : null;
        hostError = id == "demo-3" ? "The agent did not respond." : null;
        powerInfo = id == "demo-3" ? null : Demo.PowerFor(id);
        fansInfo = id == "demo-3" ? null : Demo.FansFor(id);
        controlsError = id == "demo-3" ? "The agent did not respond." : "";
    }

    void SelectDemoHost(string id)
    {
        if (id == demoHostId) return;
        ApplyDemoHost(id);
        Render();
    }

    async Task OpenHostAsync(HostRow row)
    {
        if (!row.Selected)
        {
            if (demo) SelectDemoHost(row.Id);
            else
            {
                var target = store.Hosts.FirstOrDefault(h => HostKey(h) == row.Id);
                if (target != null) await SelectHostAsync(target);
            }
        }
        Navigate("vitals");
    }

    async Task SelectHostAsync(HostInfo target)
    {
        var key = HostKey(target);
        if (key == store.SelectedHost) return;
        pollTimer?.Stop();
        host = null; hostInfo = null; reading = null; hostError = null;
        vitalsHistory.Clear();
        ResetControls();
        ResetVitalsFilters();
        store.SelectedHost = key;
        Store.Save(store);
        RestartFleet();
        Render();
        await ConnectHostAsync(target, null);
    }

    // ------------------------------------------------------------------ startup

    async Task InitAsync()
    {
        await LoadRateAsync();
        if (demo)
        {
            var now = DateTime.Now;
            snap = Demo.Snapshot(now);
            ApplyDemoHost(demoHostId, now);
            notifier.Evaluate(AlertEngine.Evaluate(snap, reading, store.Rules));
            fleetNotifier.Evaluate(AlertEngine.EvaluateFleet(HostRows(), store.Rules));
            Render();
            return;
        }
        Render();
        if (!string.IsNullOrEmpty(store.VastKey))
        {
            api = new VastApi(store.VastKey!);
            await RefreshAsync();
        }
        RestartFleet();
        if (!string.IsNullOrEmpty(store.SelectedHost))
        {
            hostInfo = store.Hosts.FirstOrDefault(h => HostKey(h) == store.SelectedHost);
            if (hostInfo != null) _ = ConnectHostAsync(hostInfo, null);
        }
        refreshTimer = new DispatcherTimer { Interval = TimeSpan.FromMinutes(Math.Clamp(store.RefreshMinutes, 1, 60)) };
        refreshTimer.Tick += (_, _) => { if (api != null && !busy) _ = RefreshAsync(); };
        refreshTimer.Start();
        if (store.AutoUpdate) _ = updates.CheckAsync();
    }

    async Task LoadRateAsync()
    {
        try
        {
            using var http = new System.Net.Http.HttpClient { Timeout = TimeSpan.FromSeconds(8) };
            using var resp = await http.GetAsync("https://open.er-api.com/v6/latest/USD", System.Net.Http.HttpCompletionOption.ResponseHeadersRead);
            resp.EnsureSuccessStatusCode();
            var txt = await HttpBody.ReadTextAsync(resp.Content, 64 * 1024);
            var node = System.Text.Json.Nodes.JsonNode.Parse(txt);
            var rate = Json.Num(Json.Field(Json.Field(node, "rates"), "INR"));
            var date = Json.Text(Json.Field(node, "time_last_update_utc"));
            if (rate is > 0)
            {
                Money.Rate = rate.Value;
                var parts = date.Split(' ');
                Money.RateDate = date.Length >= 16 && DateTime.TryParse(date.Replace("  ", " "), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var dt) ? dt.ToString("yyyy-MM-dd") : "";
            }
        }
        catch { }
    }

    static string HostKey(HostInfo h) => Store.HostKey(h);

    async Task RefreshAsync()
    {
        if (busy || api == null) return;
        busy = true;
        try
        {
            snap = await api.SnapshotAsync(span);
            error = null;
        }
        catch (Exception ex) { error = ex.Message; }
        finally { busy = false; }
        EvaluateAlerts();
        Render();
    }

    void Navigate(string next)
    {
        page = next;
        animatePage = true;
        if (next == "controls" && host != null && hostInfo?.Source == "agent" && !ControlsBusy && !controlDragging &&
            (DateTime.Now - controlsFetched).TotalSeconds >= 15)
            _ = LoadControlsAsync();
        Render();
        Dispatcher.UIThread.Post(() => { if (scrollHost != null) scrollHost.Offset = new Vector(0, 0); }, DispatcherPriority.Background);
    }

    static Transitions NavTransitions() => new()
    {
        new ThicknessTransition { Property = Layoutable.MarginProperty, Duration = TimeSpan.FromMilliseconds(380), Easing = new CubicEaseOut() },
        new DoubleTransition { Property = Layoutable.WidthProperty, Duration = TimeSpan.FromMilliseconds(380), Easing = new CubicEaseOut() }
    };

    /// <summary>Slide the selected pill under the active tab (matched-geometry style).</summary>
    void PlaceNavPill(bool animate)
    {
        if (navPill == null || !navButtons.TryGetValue(page, out var button)) return;
        var width = button.Bounds.Width;
        if (width <= 0) { pendingPill = true; return; }
        if (!animate) navPill.Transitions = null;
        pillX = button.Bounds.X;
        pillW = width;
        navPill.Margin = new Thickness(pillX, 0, 0, 0);
        navPill.Width = width;
        navPill.Opacity = 1;
        if (!animate) Dispatcher.UIThread.Post(() => { if (navPill != null) navPill.Transitions = NavTransitions(); });
    }

    // ------------------------------------------------------------------ render

    void Render()
    {
        if (building) return;
        building = true;
        try
        {
            foreach (var (k, b) in navButtons)
            {
                b.Background = Brushes.Transparent;
                var sel = k == page;
                if (navParts.TryGetValue(k, out var part))
                {
                    part.text.Foreground = sel ? Ui.BgBrush : Ui.InkBrush;
                    Ui.Recolor(part.icon, sel ? Ui.BgBrush : Ui.InkBrush);
                }
            }
            RefreshNotifyButton();
            titleBlock.Text = page switch { "machines" => "Machines", "vitals" => "Vitals", "controls" => "Controls", "earnings" => "Earnings", "alerts" => "Alerts", "settings" => "Settings", _ => "Host overview" };
            var filters = page != "vitals" && page != "controls" && page != "settings";
            currencyBox.IsVisible = filters; periodBox.IsVisible = filters; exportBtn.IsVisible = filters;
            accountBtn.Content = snap != null && !string.IsNullOrEmpty(snap.Account) ? "Account #" + snap.Account : !demo && !string.IsNullOrEmpty(store.VastKey) ? "Saved Vast.ai account" : "Connect Vast.ai";
            var mode = snap == null ? "" : demo ? "Sample data" : error != null ? "Stale" : snap.Errors.Count > 0 ? "Partial" : "Live";
            statusText.Text = mode;
            statusText.Foreground = demo ? Ui.MutedBrush : mode == "Live" ? Ui.GoodBrush : mode == "Stale" ? Ui.BadBrush : Ui.MutedBrush;
            timeText.Text = snap?.UpdatedAt != null ? "Updated " + snap.UpdatedAt.Value.ToLocalTime().ToString("h:mm tt") : "";
            var notes = CurrentNotes();
            noticeText.Foreground = Ui.BadBrush;
            noticeText.Text = string.Join("   ·   ", notes);
            noticeText.IsVisible = notes.Count > 0;

            // Never rebuild the Controls page mid-drag: replacing the captured slider cancels the drag
            // and drops the draft. Finish the drag first, then rebuild (FlushControlsRender).
            if (page == "controls" && controlDragging && lastRenderedPage == "controls" && pageHost.Children.Count > 0)
            {
                controlsRenderPending = true;
                return;
            }

            var hasData = snap != null || reading != null;
            var enter = animatePage || page != lastRenderedPage || (!hadData && hasData);
            animatePage = false;
            hadData = hasData;
            chartAnimating = enter;
            if (gpuTableScroll != null && lastRenderedPage != null)
                gpuTableOffsets[lastRenderedPage] = gpuTableScroll.Offset.X;
            gpuTableScroll = null;
            pageHost.Children.Clear();
            switch (page)
            {
                case "overview": BuildOverview(); break;
                case "machines": BuildMachines(); break;
                case "earnings": BuildEarnings(); break;
                case "alerts": BuildAlerts(); break;
                case "vitals": BuildVitals(); break;
                case "controls": BuildControls(); break;
                case "settings": BuildSettings(); break;
            }
            if (enter)
                for (var i = 0; i < pageHost.Children.Count; i++)
                    Anim.Enter(pageHost.Children[i], 12, 300, Math.Min(i, 5) * 45);
            var moved = page != lastPillPage;
            lastPillPage = page;
            lastRenderedPage = page;
            PlaceNavPill(moved);
        }
        finally { building = false; }
    }

    // ------------------------------------------------------------------ overview

    void BuildOverview()
    {
        if (snap == null)
        {
            pageHost.Children.Add(Ui.Box(WelcomePanel()));
            pageHost.Children.Add(VitalsPanel());
            if (HostRows().Count > 1) pageHost.Children.Add(HostsPanel());
            return;
        }
        pageHost.Children.Add(SummaryPanel());
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions("*,380") };
        var chart = ChartPanel(250);
        chart.Margin = new Thickness(0, 0, 15, 0);
        grid.Children.Add(chart);
        var side = SidebarPanel();
        Grid.SetColumn(side, 1);
        grid.Children.Add(side);
        pageHost.Children.Add(grid);
        pageHost.Children.Add(VitalsPanel());
        if (HostRows().Count > 1) pageHost.Children.Add(HostsPanel());
    }

    Control HostsPanel()
    {
        var rows = HostRows();
        var sp = new StackPanel { Spacing = 12 };
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        head.Children.Add(Ui.Icon(Ico.Server, 15));
        head.Children.Add(Ui.T("Hosts", 15, FontWeight.SemiBold));
        head.Children.Add(Ui.T($"{rows.Count} saved", 13, fg: Ui.MutedBrush));
        sp.Children.Add(head);

        var table = new StackPanel { Spacing = 0, MinWidth = 820 };
        var cols = "*,104,78,78,78,78,78,78,86";

        Grid MakeRow(Control[] cells)
        {
            var g = new Grid { ColumnDefinitions = new ColumnDefinitions(cols) };
            for (var i = 0; i < cells.Length; i++)
            {
                cells[i].Margin = new Thickness(0, 0, i == cells.Length - 1 ? 0 : 12, 0);
                Grid.SetColumn(cells[i], i);
                g.Children.Add(cells[i]);
            }
            return g;
        }

        Control Hdr(string text, bool right = true)
        {
            var tb = Ui.T(text, 12, fg: Ui.MutedBrush);
            if (right) tb.TextAlignment = TextAlignment.Right;
            return tb;
        }
        Control Val(string text)
        {
            var tb = Ui.T(text, 13);
            tb.TextAlignment = TextAlignment.Right;
            return tb;
        }

        var hdr = MakeRow(new[]
        {
            Hdr("Host", false), Hdr("Status", false),
            Hdr("CPU"), Hdr("RAM"), Hdr("GPU"), Hdr("GPU temp"), Hdr("Power"), Hdr("Root disk"), Hdr("Updated")
        });
        hdr.Margin = new Thickness(0, 0, 0, 6);
        table.Children.Add(hdr);

        foreach (var row in rows)
        {
            table.Children.Add(new Border { Height = 1, Background = Ui.LineBrush });
            var r = row.Reading;
            var hostStack = new StackPanel { Spacing = 2 };
            var nameRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            nameRow.Children.Add(Ui.T(row.Name, 13, FontWeight.SemiBold));
            if (row.Selected)
                nameRow.Children.Add(Ui.Icon("M22 11.08V12a10 10 0 1 1-5.93-9.14 M22 4L12 14.01l-3-3", 12, Ui.GoodBrush, 2.2));
            hostStack.Children.Add(nameRow);
            hostStack.Children.Add(Ui.T(row.Address, 11.5, fg: Ui.MutedBrush));

            var chip = StatusChip(row.StatusLabel, row.StatusColor);
            chip.HorizontalAlignment = HorizontalAlignment.Left;
            if (!string.IsNullOrEmpty(row.Error)) ToolTip.SetTip(chip, row.Error);

            var updatedText = r != null ? r.Time.ToLocalTime().ToString("h:mm tt", CultureInfo.InvariantCulture) : "—";
            var updated = Ui.T(updatedText, 11.5, fg: Ui.MutedBrush);
            updated.TextAlignment = TextAlignment.Right;

            var grid = MakeRow(new Control[]
            {
                hostStack, chip,
                Val(Ui.Pct(r?.Cpu)), Val(Ui.Pct(r?.RamPct)), Val(Ui.Pct(r?.GpuPeak)),
                Val(Ui.Temp1(r?.GpuTemp)), Val(Ui.Watts(r?.Power)), Val(Ui.Pct(r?.DiskPct)),
                updated
            });
            var btn = new Button
            {
                Content = grid, Background = Brushes.Transparent, BorderThickness = new Thickness(0),
                Padding = new Thickness(0, 8), CornerRadius = new CornerRadius(6), Focusable = false,
                HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Cursor = new Avalonia.Input.Cursor(Avalonia.Input.StandardCursorType.Hand)
            };
            var captured = row;
            btn.Click += (_, _) => _ = OpenHostAsync(captured);
            table.Children.Add(btn);
        }

        var scroll = new ScrollViewer
        {
            Content = table, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled
        };
        scroll.PropertyChanged += (_, e) => { if (e.Property == ScrollViewer.ViewportProperty) table.MinWidth = Math.Max(820, scroll.Viewport.Width); };
        sp.Children.Add(scroll);
        return Ui.Box(sp);
    }

    Control WelcomePanel()
    {
        var sp = new StackPanel { Spacing = 10 };
        sp.Children.Add(Ui.T("Connect your Vast.ai account", 19, FontWeight.SemiBold));
        sp.Children.Add(Ui.T("Add an API key with read access to your account, machines and earnings. It is stored on this PC only.", 13, fg: Ui.MutedBrush, wrap: true));
        var btnRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        btnRow.Children.Add(Ui.Btn("Connect Vast.ai", ShowConnectDialog, true, 13));
        sp.Children.Add(btnRow);
        return sp;
    }

    double? Today()
    {
        if (snap == null) return null;
        return snap.Days.TryGetValue(snap.Last, out var v) ? v[0] + v[1] + v[2] + v[3] : null;
    }

    double? Total()
    {
        if (snap?.Summary == null) return null;
        var s = snap.Summary;
        return s[0] + s[1] + s[2] + s[3];
    }

    Control SummaryPanel()
    {
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions("*,*,*,*") };
        var used = snap!.Machines.Where(m => m.Used != null).Sum(m => m.Used ?? 0);
        var totalGpus = snap.Machines.Where(m => m.N != null).Sum(m => m.N ?? 0);
        var known = snap.Machines.Count > 0 && snap.Machines.All(m => m.N != null && m.Used != null);
        var todayValue = Today();
        var periodValue = Total();
        var cells = new (string, string, string)[]
        {
            ("Today", Money.Fmt(todayValue), "Since 00:00 UTC"),
            ("Period earnings", Money.Fmt(periodValue), $"Last {snap.Span} days"),
            ("Account balance", Money.Fmt(snap.Balance), Money.Inr ? "Vast.ai · INR estimate" : "Reported by Vast.ai"),
            ("GPUs rented", known ? $"{used:0} / {totalGpus:0}" : "—", snap.Machines.Count > 0 ? $"{snap.Machines.Count} machine{(snap.Machines.Count == 1 ? "" : "s")}" : "Fleet unavailable")
        };
        for (var i = 0; i < 4; i++)
        {
            var cell = new StackPanel { Spacing = 2 };
            cell.Children.Add(Ui.T(cells[i].Item1, 13, FontWeight.Medium));
            var figure = Ui.T(cells[i].Item2, 26, FontWeight.SemiBold);
            if (i == 0) Anim.Number(figure, "summary.today", todayValue, v => Money.Fmt(v));
            else if (i == 1) Anim.Number(figure, "summary.period", periodValue, v => Money.Fmt(v));
            else if (i == 2) Anim.Number(figure, "summary.balance", snap.Balance, v => Money.Fmt(v));
            cell.Children.Add(figure);
            cell.Children.Add(Ui.T(cells[i].Item3, 12, fg: Ui.MutedBrush));
            Control content = cell;
            if (i > 0)
                content = new Border { BorderBrush = Ui.LineBrush, BorderThickness = new Thickness(1, 0, 0, 0), Padding = new Thickness(18, 0, 0, 0), Child = cell };
            Grid.SetColumn(content, i);
            grid.Children.Add(content);
        }
        return new Border { Background = Ui.PanelBrush, CornerRadius = new CornerRadius(20), Padding = new Thickness(19, 16, 19, 16), Child = grid };
    }

    Control ChartPanel(double height)
    {
        var sp = new StackPanel { Spacing = 8 };
        var head = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        head.Children.Add(Ui.T("Daily earnings", 16.5, FontWeight.Bold));
        var axis = Ui.T((Money.Inr ? "INR" : "USD") + " · UTC", 12, fg: Ui.MutedBrush);
        Grid.SetColumn(axis, 1);
        head.Children.Add(axis);
        sp.Children.Add(head);
        var chart = new BarChart { Height = height };
        var days = Enumerable.Range(snap!.First, snap.Span).ToArray();
        var vals = days.Select(d => snap.Days.TryGetValue(d, out var v) ? Money.Convert(v[0] + v[1] + v[2] + v[3]) : 0).ToArray();
        var labels = days.Select(Ui.DayLabel).ToArray();
        var step = snap.Span <= 14 ? 1 : snap.Span <= 30 ? 5 : 15;
        var culture = CultureInfo.GetCultureInfo(Money.Inr ? "en-IN" : "en-US");
        chart.Format = v => v.ToString(Money.Inr ? "C0" : "C0", culture);
        chart.Set(vals, labels, step);
        var idleAxis = (Money.Inr ? "INR" : "USD") + " · UTC";
        chart.OnHover = i => axis.Text = i is int k && k >= 0 && k < vals.Length ? Ui.DayLabel(days[k]) + "  ·  " + chart.Format(vals[k]) : idleAxis;
        if (chartAnimating) chart.Grow();
        sp.Children.Add(Ui.PointerHost(chart));
        return Ui.Box(sp);
    }

    Control SidebarPanel()
    {
        var sp = new StackPanel { Spacing = 10 };
        sp.Children.Add(Ui.T("GPU rental", 16.5, FontWeight.Bold));
        if (snap!.Machines.Count == 0) sp.Children.Add(Ui.T("No machines reported.", 12, fg: Ui.MutedBrush));
        else
        {
            var single = snap.Machines.Count == 1;
            for (var i = 0; i < Math.Min(4, snap.Machines.Count); i++)
            {
                var m = snap.Machines[i];
                if (i > 0) sp.Children.Add(Ui.Divider());
                sp.Children.Add(Ui.T(m.Name, 14.5, FontWeight.SemiBold));
                sp.Children.Add(Ui.T($"{m.Model} · {m.Status}", 12, fg: Ui.MutedBrush));
                if (m.N is > 0 && m.Used != null)
                    sp.Children.Add(new ProgressBar { Minimum = 0, Maximum = m.N.Value, Value = m.Used.Value, Height = 6, Foreground = Ui.GoodBrush, Background = Ui.ControlBrush, MinWidth = 40 });
                if (single)
                {
                    sp.Children.Add(KeyValue("GPU / hour", Money.Hourly(m.Rate)));
                    sp.Children.Add(KeyValue("Minimum bid", Money.Hourly(m.Bid)));
                    sp.Children.Add(KeyValue("Reliability", m.Reliability != null ? m.Reliability.Value.ToString("0.00", CultureInfo.InvariantCulture) + "%" : "—"));
                    sp.Children.Add(KeyValue("Temperature", Ui.Temp1(m.Temp)));
                }
            }
        }
        sp.Children.Add(Ui.Divider());
        sp.Children.Add(Ui.T("Next payout", 16.5, FontWeight.Bold));
        if (snap.NextPayout != null)
        {
            var amountRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            amountRow.Children.Add(Ui.T(Money.Fmt(snap.NextPayout.Amount), 21, FontWeight.SemiBold));
            amountRow.Children.Add(Ui.Chip("Pending"));
            sp.Children.Add(amountRow);
            sp.Children.Add(Ui.T($"{snap.NextPayout.Method} · Issued {snap.NextPayout.Date.ToString("d MMM yyyy", CultureInfo.InvariantCulture)}", 12, fg: Ui.MutedBrush));
        }
        else sp.Children.Add(Ui.T(snap.PayoutsChecked ? "No pending payout." : "Payout information unavailable.", 12, fg: Ui.MutedBrush));
        return Ui.Box(sp);
    }

    static Control KeyValue(string key, string value)
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        var k = Ui.T(key, 12.5, fg: Ui.MutedBrush);
        var v = Ui.T(value, 12.5, FontWeight.Medium);
        Grid.SetColumn(v, 1);
        g.Children.Add(k);
        g.Children.Add(v);
        return g;
    }

    // ------------------------------------------------------------------ vitals

    Control Tile(string label, string value, string detail, string? animKey = null, double? raw = null, Func<double, string>? format = null)
    {
        var sp = new StackPanel { Spacing = 1 };
        sp.Children.Add(Ui.T(label, 11, FontWeight.Medium, Ui.MutedBrush));
        var figure = Ui.T(value, 19, FontWeight.SemiBold);
        if (animKey != null && format != null) Anim.Number(figure, animKey, raw, format);
        sp.Children.Add(figure);
        sp.Children.Add(Ui.T(string.IsNullOrEmpty(detail) ? " " : detail, 11, fg: Ui.MutedBrush));
        return new Border { Background = Ui.ControlBrush, CornerRadius = new CornerRadius(10), Padding = new Thickness(10, 8), Child = sp };
    }

    Control VitalsPanel()
    {
        var sp = new StackPanel { Spacing = 10 };
        var head = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        var left = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        left.Children.Add(Ui.T("System vitals", 15, FontWeight.SemiBold));
        if (reading != null && host != null) left.Children.Add(Ui.T(host.Info.Name, 12.5, fg: Ui.MutedBrush));
        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        if (reading != null) right.Children.Add(Ui.Chip("Live", true));
        right.Children.Add(Ui.Btn(reading == null ? "Connect host" : "View vitals", () => { if (reading == null) ShowHostDialog(); else Navigate("vitals"); }));
        Grid.SetColumn(right, 1);
        head.Children.Add(left);
        head.Children.Add(right);
        sp.Children.Add(head);

        if (reading == null)
        {
            sp.Children.Add(Ui.T(hostError ?? "Connect a Linux host to see system and GPU readings.", 12, fg: hostError != null ? Ui.BadBrush : Ui.MutedBrush, wrap: true));
            return Ui.Box(sp);
        }

        var r = reading;
        var tiles = new UniformGrid { Columns = 7, Rows = 1 };
        void AddTile(int col, string label, string value, string detail, string? key = null, double? raw = null, Func<double, string>? format = null)
        {
            var t = Tile(label, value, detail, key, raw, format);
            ((Border)t).Margin = new Thickness(col == 0 ? 0 : 4, 0, col == 6 ? 0 : 4, 0);
            tiles.Children.Add(t);
        }
        AddTile(0, "CPU", Ui.Pct(r.Cpu), r.Load1 != null ? "Load " + r.Load1.Value.ToString("0.00", CultureInfo.InvariantCulture) : "", "vital.cpu", r.Cpu, v => Ui.Pct(v));
        AddTile(1, "RAM", Ui.Pct(r.RamPct), r.RamUsed != null && r.RamTotal != null ? $"{r.RamUsed:0.0} / {r.RamTotal:0.0} GiB" : "", "vital.ram", r.RamPct, v => Ui.Pct(v));
        AddTile(2, "Busiest GPU", Ui.Pct(r.GpuPeak), r.Gpus.Count > 0 ? $"{r.Gpus.Count} GPU{(r.Gpus.Count == 1 ? "" : "s")}{(r.GpuTemp != null ? " · " + Ui.Temp(r.GpuTemp) : "")}" : "", "vital.gpu", r.GpuPeak, v => Ui.Pct(v));
        AddTile(3, "GPU power", Ui.Watts(r.Power), r.Power != null ? "Combined draw" : "", "vital.power", r.Power, v => Ui.Watts(v));
        AddTile(4, "Root disk", Ui.Pct(r.DiskPct), r.DiskUsed != null && r.DiskTotal != null ? $"{r.DiskUsed:0} / {r.DiskTotal:0} GiB" : "", "vital.disk", r.DiskPct, v => Ui.Pct(v));
        AddTile(5, "Network", Ui.Rate((r.NetRx ?? 0) + (r.NetTx ?? 0)), r.NetRx != null || r.NetTx != null ? $"↓ {Ui.Rate(r.NetRx)} · ↑ {Ui.Rate(r.NetTx)}" : "", "vital.net", r.NetRx != null || r.NetTx != null ? (r.NetRx ?? 0) + (r.NetTx ?? 0) : null, v => Ui.Rate(v));
        AddTile(6, "Docker", r.Containers.Count.ToString(CultureInfo.InvariantCulture), "reporting", "vital.docker", r.Containers.Count, v => ((int)Math.Round(v)).ToString(CultureInfo.InvariantCulture));
        sp.Children.Add(tiles);

        if (r.Gpus.Count > 0)
        {
            sp.Children.Add(new Border { Height = 1, Background = Ui.LineBrush, Margin = new Thickness(0, 4) });
            sp.Children.Add(GpuReadingsHeader(r, r.Gpus));
            var rows = r.Gpus.OrderBy(x => x.Id.Length).ThenBy(x => x.Id).Take(8)
                .Select(gpu => new[]
                {
                    $"GPU {gpu.Id} · {gpu.Name}", Ui.Pct(gpu.U),
                    gpu.Mu != null && gpu.Mt is > 0 ? $"{gpu.Mu / 1024:0.0} / {gpu.Mt / 1024:0.0} GiB" : "—",
                    Ui.Temp1(gpu.Temp), Ui.Temp1(gpu.HotspotTemp), Ui.Temp1(gpu.MemoryTemp), Ui.Temp1(gpu.HotspotDelta), Ui.Watts(gpu.P)
                }).ToList();
            var g = Ui.GpuTable(Ui.GpuTableColumns(), Ui.GpuHeaders, rows, 11.5, 12);
            sp.Children.Add(GpuTableScroll(g));
        }
        if (r.Containers.Count > 0)
        {
            sp.Children.Add(Ui.Divider());
            foreach (var c in r.Containers.Take(6))
                sp.Children.Add(KeyValue(c.Name, $"{(c.Cpu != null ? c.Cpu.Value.ToString("0.0", CultureInfo.InvariantCulture) + "%" : "—")} · {(c.Memory != null ? (c.Memory.Value / 1048576).ToString("0", CultureInfo.InvariantCulture) + " MB" : "—")}"));
        }
        return Ui.Box(sp);
    }

    ScrollViewer GpuTableScroll(Grid grid)
    {
        var scroll = Ui.GpuTableScroll(grid);
        gpuTableScroll = scroll;
        var offset = gpuTableOffsets.GetValueOrDefault(page);
        scroll.AttachedToVisualTree += (_, _) => Dispatcher.UIThread.Post(() =>
        {
            if (gpuTableScroll == scroll) scroll.Offset = new Vector(offset, 0);
        }, DispatcherPriority.Background);
        return scroll;
    }

    // ------------------------------------------------------------------ machines

    void BuildMachines()
    {
        if (snap == null) { pageHost.Children.Add(Ui.Box(WelcomePanel())); return; }
        var sp = new StackPanel { Spacing = 12 };
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var searchBox = new TextBox { Watermark = "Search name, GPU, IP or ID", Text = search, Width = 300, FontSize = 12.5 };
        searchBox.TextChanged += (_, _) => { search = searchBox.Text ?? ""; FillMachines(); };
        row.Children.Add(searchBox);
        var sortBox = new ComboBox { ItemsSource = new[] { "Name", "Lowest price", "Highest reliability", "Highest earnings" }, SelectedIndex = Math.Max(0, Array.IndexOf(new[] { "Name", "Lowest price", "Highest reliability", "Highest earnings" }, sortMode)), FontSize = 12.5, MinWidth = 150 };
        sortBox.SelectionChanged += (_, _) => { if (!building && sortBox.SelectedIndex >= 0) { sortMode = (string)sortBox.SelectedItem!; FillMachines(); } };
        row.Children.Add(sortBox);
        var statusBox = new ComboBox { ItemsSource = new[] { "Any status", "Rented", "Partial", "Idle", "Online", "Offline", "Unknown" }, SelectedIndex = 0, FontSize = 12.5, MinWidth = 120 };
        statusBox.SelectionChanged += (_, _) => { if (!building && statusBox.SelectedIndex >= 0) { statusFilter = (string)statusBox.SelectedItem!; FillMachines(); } };
        row.Children.Add(statusBox);
        sp.Children.Add(row);
        machineList = new StackPanel { Spacing = 15 };
        sp.Children.Add(machineList);
        pageHost.Children.Add(Ui.Box(sp));
        FillMachines();
    }

    List<Machine> FilteredMachines()
    {
        var list = snap!.Machines.AsEnumerable();
        var q = search.Trim().ToLowerInvariant();
        if (q != "")
            list = list.Where(m => $"{m.Name} {m.Model} {m.Id} {m.Location} {m.Ip}".ToLowerInvariant().Contains(q));
        if (statusFilter != "Any status") list = list.Where(m => m.Status == statusFilter);
        list = sortMode switch
        {
            "Lowest price" => list.OrderBy(m => m.Rate ?? double.MaxValue),
            "Highest reliability" => list.OrderByDescending(m => m.Reliability ?? -1),
            "Highest earnings" => list.OrderByDescending(m => snap!.Hosts.TryGetValue(m.Id, out var v) ? v.Sum() : 0),
            _ => list.OrderBy(m => m.Name, StringComparer.OrdinalIgnoreCase)
        };
        return list.ToList();
    }

    void FillMachines()
    {
        if (machineList == null || snap == null) return;
        machineList.Children.Clear();
        var list = FilteredMachines();
        if (list.Count == 0) { machineList.Children.Add(Ui.T(snap.Machines.Count == 0 ? "No machines reported." : "No machines match these filters.", 12.5, fg: Ui.MutedBrush)); return; }
        foreach (var m in list) machineList.Children.Add(MachineCard(m));
    }

    Control MachineCard(Machine m)
    {
        var sp = new StackPanel { Spacing = 8 };
        var head = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto,Auto") };
        var name = new StackPanel { Spacing = 2 };
        name.Children.Add(Ui.T($"{m.N?.ToString() ?? "—"} × {m.Model}", 17, FontWeight.SemiBold));
        name.Children.Add(Ui.T($"{m.Name} · #{m.Id}", 12, fg: Ui.MutedBrush));
        head.Children.Add(name);
        var tags = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        tags.Children.Add(Ui.Chip(m.Status, m.Status is "Rented" or "Partial" or "Online"));
        if (!string.IsNullOrEmpty(m.Verify)) tags.Children.Add(Ui.Chip(char.ToUpperInvariant(m.Verify[0]) + m.Verify[1..]));
        if (m.Listed != null) tags.Children.Add(Ui.Chip(m.Listed == true ? "Listed" : "Unlisted"));
        Grid.SetColumn(tags, 1);
        head.Children.Add(tags);
        var price = new StackPanel { Spacing = 1, Margin = new Thickness(16, 0, 0, 0) };
        var priceText = Ui.T(Money.Hourly(m.Rate), 14.5, FontWeight.SemiBold);
        priceText.TextAlignment = TextAlignment.Right;
        var priceSub = Ui.T("per GPU / hour", 11, fg: Ui.MutedBrush);
        priceSub.TextAlignment = TextAlignment.Right;
        price.Children.Add(priceText); price.Children.Add(priceSub);
        Grid.SetColumn(price, 2);
        head.Children.Add(price);
        sp.Children.Add(head);
        sp.Children.Add(Ui.Divider());

        var specs = new Grid { ColumnDefinitions = new ColumnDefinitions("*,*,*,*,*") };
        void Spec(int col, string title, params (string, string)[] rows)
        {
            var s = new StackPanel { Spacing = 1 };
            s.Children.Add(Ui.T(title, 12.5, FontWeight.SemiBold));
            s.Children.Add(new Border { Height = 3 });
            foreach (var (k, v) in rows)
                s.Children.Add(KeyValue(k, string.IsNullOrEmpty(v) ? "—" : v));
            s.Margin = new Thickness(0, 0, col == 4 ? 0 : 14, 0);
            Grid.SetColumn(s, col);
            specs.Children.Add(s);
        }
        string N(double? v, int d = 1, string u = "") => v == null ? "—" : v.Value.ToString("F" + d, CultureInfo.InvariantCulture) + u;
        Spec(0, "GPU", ("CUDA max", N(m.Cuda)), ("Compute", N(m.Flops, 2, " TFLOPS")), ("VRAM / GPU", N(m.Vram, 1, " GB")), ("Memory BW", N(m.VramBandwidth, 1, " GB/s")), ("Driver", m.Driver));
        Spec(1, "CPU & memory", ("CPU", m.Cpu), (m.Cores == null ? "Threads" : "Cores / threads", m.Cores == null ? (m.Threads?.ToString() ?? "—") : $"{m.Cores} / {(m.Threads?.ToString() ?? "—")}"), ("RAM", N(m.Memory, 1, " GB")), ("Virtual machines", m.Vms == null ? "—" : m.Vms == true ? "Enabled" : "Disabled"));
        Spec(2, "Network", ("IP", m.Ip), ("Location", m.Location), ("Ports", m.Ports?.ToString() ?? "—"), ("Upload", N(m.Up, 0, " Mbps")), ("Download", N(m.Down, 0, " Mbps")));
        Spec(3, "Storage", ("Drive", m.DiskModel), ("Read speed", N(m.DiskSpeed, 0, " MB/s")), ("Available", N(m.Disk, 1, " GB")), ("Total", N(m.DiskTotal, 1, " GB")), ("Volume offer", m.VolumeSize == 0 ? "Off" : m.VolumeSize != null ? N(m.VolumeSize, 0, " GB") : "—"));
        Spec(4, "Motherboard", ("Model", m.Motherboard), ("PCIe", (m.PciGen != null ? "PCIe " + N(m.PciGen, 0) : "") + (m.Lanes != null ? " ×" + m.Lanes : "")), ("Bandwidth", N(m.PciBandwidth, 1, " GB/s")), ("Reliability", m.Reliability != null ? m.Reliability.Value.ToString("0.00", CultureInfo.InvariantCulture) + "%" : "—"));
        sp.Children.Add(specs);

        var chips = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 14 };
        if (m.Used != null && m.N != null) chips.Children.Add(Ui.T($"{m.Used} / {m.N} GPUs rented", 12, fg: Ui.MutedBrush));
        if (m.Temp != null) chips.Children.Add(Ui.T("GPU " + Ui.Temp1(m.Temp), 12, fg: Ui.MutedBrush));
        if (m.MinGpus != null) chips.Children.Add(Ui.T($"Min. {m.MinGpus:0} GPUs", 12, fg: Ui.MutedBrush));
        if (m.Expiry != null) chips.Children.Add(Ui.T("Offer ends " + Ui.Stamp(m.Expiry.Value), 12, fg: Ui.MutedBrush));
        if (m.AvgDay != null) chips.Children.Add(Ui.T($"Avg. {(m.AvgHour != null ? Money.Fmt(m.AvgHour) + "/hr · " : "")}{Money.Fmt(m.AvgDay)}/day", 12, fg: Ui.MutedBrush));
        sp.Children.Add(chips);
        sp.Children.Add(ContractsDisclosure(m));
        return Ui.Box(sp);
    }

    Control ContractsDisclosure(Machine m)
    {
        var panel = new StackPanel { Spacing = 4, IsVisible = false };
        var loaded = false;
        var button = Ui.Btn("Active contracts", () => { }, false, 11.5);
        button.HorizontalAlignment = HorizontalAlignment.Left;
        button.Padding = new Thickness(10, 4);
        var wrap = new StackPanel { Spacing = 6 };
        button.Click += async (_, _) =>
        {
            if (panel.IsVisible) { panel.IsVisible = false; button.Content = "Active contracts"; return; }
            panel.IsVisible = true;
            button.Content = "Hide contracts";
            if (loaded) return;
            loaded = true;
            panel.Children.Add(Ui.T("Loading active contracts…", 12, fg: Ui.MutedBrush));
            try
            {
                var list = await api!.ContractsAsync(m.Id);
                panel.Children.Clear();
                if (list.Partial) panel.Children.Add(Ui.T("Vast.ai returned partial contract details.", 11.5, fg: Ui.MutedBrush));
                if (list.Items.Count == 0) panel.Children.Add(Ui.T("No active contracts.", 12, fg: Ui.MutedBrush));
                foreach (var c in list.Items) panel.Children.Add(ContractRow(c));
            }
            catch (Exception ex)
            {
                loaded = false;
                panel.Children.Clear();
                panel.Children.Add(Ui.T(ex.Message, 12, fg: Ui.BadBrush));
            }
        };
        wrap.Children.Add(button);
        wrap.Children.Add(panel);
        return wrap;
    }

    static Control ContractRow(ContractRow c)
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto,Auto,Auto,Auto,Auto") };
        g.Children.Add(Ui.T("Contract #" + c.Id, 12.5, FontWeight.SemiBold));
        var kind = Ui.T(string.Join(" · ", new[] { c.Type, c.State }.Where(x => x.Length > 0)), 12, fg: Ui.MutedBrush);
        kind.Margin = new Thickness(10, 0, 0, 0);
        Grid.SetColumn(kind, 1);
        g.Children.Add(kind);
        void Cell(int col, string text, bool bold = false)
        {
            var t = Ui.T(text, 12.5, bold ? FontWeight.SemiBold : null);
            t.TextAlignment = TextAlignment.Right;
            t.Margin = new Thickness(10, 0, 0, 0);
            Grid.SetColumn(t, col);
            g.Children.Add(t);
        }
        Cell(2, c.Gpus != null ? $"{c.Gpus:0} GPUs" : "");
        Cell(3, c.Disk != null ? $"{c.Disk:0} GB" : "");
        Cell(4, c.End != null ? "Ends " + Ui.Stamp(c.End.Value) : "");
        Cell(5, c.Price != null ? Money.Hourly(c.Price) + "/GPU/hr" : "");
        Cell(6, c.Day != null ? Money.Fmt(c.Day) + "/day" : "", true);
        return g;
    }

    // ------------------------------------------------------------------ earnings

    void BuildEarnings()
    {
        if (snap == null) { pageHost.Children.Add(Ui.Box(WelcomePanel())); return; }
        var figs = new Grid { ColumnDefinitions = new ColumnDefinitions("*,*,*,*") };
        var s = snap.Summary ?? new double[4];
        void Fig(int col, string title, double? usd, string detail, bool lead, string key)
        {
            var fg = lead ? Ui.BgBrush : Ui.InkBrush;
            var sp = new StackPanel { Spacing = 5 };
            sp.Children.Add(Ui.T(title, 13, FontWeight.Medium, fg));
            var figure = Ui.T(Money.Fmt(usd), 26, FontWeight.SemiBold, fg);
            Anim.Number(figure, "earn." + key, usd, v => Money.Fmt(v));
            sp.Children.Add(figure);
            sp.Children.Add(Ui.T(detail, 12, fg: lead ? Ui.BgBrush : Ui.MutedBrush));
            var card = new Border { Background = lead ? Ui.AccentBrush : Ui.PanelBrush, CornerRadius = new CornerRadius(20), Padding = new Thickness(19), Child = sp, Margin = new Thickness(0, 0, col == 3 ? 0 : 14, 0) };
            Grid.SetColumn(card, col);
            figs.Children.Add(card);
        }
        Fig(0, "Period earnings", Total(), $"Last {snap.Span} days", true, "period");
        Fig(1, "GPU rental", s[0], "Compute", false, "gpu");
        Fig(2, "Storage", s[1], "Disk", false, "storage");
        Fig(3, "Bandwidth", s[2] + s[3], "Upload and download", false, "bandwidth");
        pageHost.Children.Add(figs);
        pageHost.Children.Add(ChartPanel(300));
        pageHost.Children.Add(LedgerPanel());
        pageHost.Children.Add(PayoutHistoryPanel());
    }

    Control LedgerPanel()
    {
        var sp = new StackPanel { Spacing = 8 };
        sp.Children.Add(Ui.T("Daily breakdown", 16.5, FontWeight.Bold));
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("1.4*,*,*,*,*,*") };
        var cols = new[] { "Date UTC", "GPU rental", "Storage", "Upload", "Download", "Total" };
        for (var i = 0; i < cols.Length; i++)
        {
            var t = Ui.T(cols[i], 12, fg: Ui.MutedBrush);
            if (i > 0) t.TextAlignment = TextAlignment.Right;
            Grid.SetColumn(t, i);
            g.Children.Add(t);
        }
        var r = 1;
        var rows = Enumerable.Range(snap!.First, snap.Span).Reverse().Take(40).ToList();
        g.RowDefinitions = new RowDefinitions("Auto," + string.Join(",", rows.Select(_ => "Auto")));
        foreach (var d in rows)
        {
            snap.Days.TryGetValue(d, out var v);
            var vals = v == null ? new[] { "—", "—", "—", "—", "—" } : new[] { Money.Fmt(v[0]), Money.Fmt(v[1]), Money.Fmt(v[2]), Money.Fmt(v[3]), Money.Fmt(v[0] + v[1] + v[2] + v[3]) };
            var cells = new List<string> { Ui.DayFull(d) };
            cells.AddRange(vals);
            for (var i = 0; i < cells.Count; i++)
            {
                var t = Ui.T(cells[i], 12.5, i == 5 ? FontWeight.SemiBold : null);
                t.Margin = new Thickness(0, 4, 0, 0);
                if (i > 0) t.TextAlignment = TextAlignment.Right;
                Grid.SetColumn(t, i);
                Grid.SetRow(t, r);
                g.Children.Add(t);
            }
            r++;
        }
        sp.Children.Add(g);
        return Ui.Box(sp);
    }

    Control PayoutHistoryPanel()
    {
        var sp = new StackPanel { Spacing = 8 };
        var head = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        head.Children.Add(Ui.T("Payout history", 16.5, FontWeight.Bold));
        var next = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        if (snap!.NextPayout != null)
        {
            next.Children.Add(Ui.T("Next payout", 12, fg: Ui.MutedBrush));
            next.Children.Add(Ui.T(Money.Fmt(snap.NextPayout.Amount), 13.5, FontWeight.SemiBold));
            next.Children.Add(Ui.Chip("Pending"));
            next.Children.Add(Ui.T($"{snap.NextPayout.Method} · Issued {snap.NextPayout.Date.ToString("d MMM yyyy", CultureInfo.InvariantCulture)}", 12, fg: Ui.MutedBrush));
        }
        else next.Children.Add(Ui.T(snap.PayoutsChecked ? "No pending payout." : "", 12, fg: Ui.MutedBrush));
        Grid.SetColumn(next, 1);
        head.Children.Add(next);
        sp.Children.Add(head);
        if (snap.Payouts.Count == 0) { sp.Children.Add(Ui.T(snap.PayoutsChecked ? "No payouts in this period." : "Payout history unavailable.", 12, fg: Ui.MutedBrush)); return Ui.Box(sp); }
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("1.4*,*,*,*,*") };
        var cols = new[] { "Date", "Invoice ID", "Paid date", "Service", "Amount" };
        for (var i = 0; i < cols.Length; i++)
        {
            var t = Ui.T(cols[i], 12, fg: Ui.MutedBrush);
            if (i > 0) t.TextAlignment = TextAlignment.Right;
            Grid.SetColumn(t, i);
            g.Children.Add(t);
        }
        var rows = snap.Payouts.Take(10).ToList();
        g.RowDefinitions = new RowDefinitions("Auto," + string.Join(",", rows.Select(_ => "Auto")));
        var r = 1;
        foreach (var p in rows)
        {
            var cells = new[] { p.Date.ToString("d MMM yyyy", CultureInfo.InvariantCulture), p.Id == "" ? "—" : p.Id, p.Paid != null ? p.Paid.Value.ToString("d MMM yyyy", CultureInfo.InvariantCulture) : "Pending", p.Method, Money.Fmt(p.Amount) };
            for (var i = 0; i < cells.Length; i++)
            {
                var t = Ui.T(cells[i], 12.5, i == 4 ? FontWeight.SemiBold : null);
                t.Margin = new Thickness(0, 4, 0, 0);
                if (i > 0) t.TextAlignment = TextAlignment.Right;
                Grid.SetColumn(t, i);
                Grid.SetRow(t, r);
                g.Children.Add(t);
            }
            r++;
        }
        sp.Children.Add(g);
        return Ui.Box(sp);
    }

    // ------------------------------------------------------------------ alerts

    void BuildAlerts()
    {
        if (snap == null && reading == null && HostRows().All(r => r.Reading == null)) { pageHost.Children.Add(Ui.Box(WelcomePanel())); return; }
        var items = AlertEngine.Evaluate(null, reading, store.Rules);
        items.AddRange(AlertEngine.EvaluateFleet(HostRows(), store.Rules));
        items.AddRange(AlertEngine.Evaluate(snap, null, store.Rules));
        var sp = new StackPanel { Spacing = 10 };
        sp.Children.Add(Ui.T("Active anomalies", 15, FontWeight.SemiBold));
        if (items.Count == 0) sp.Children.Add(Ui.T("No alerts in the available readings.", 12.5, fg: Ui.MutedBrush));
        foreach (var item in items)
        {
            var row = new StackPanel { Spacing = 2 };
            row.Children.Add(Ui.T(item.Title, 13, FontWeight.SemiBold));
            row.Children.Add(Ui.T(item.Detail, 12, fg: Ui.MutedBrush));
            sp.Children.Add(row);
            if (items.Count > 1) sp.Children.Add(Ui.Divider());
        }
        sp.Children.Add(Ui.Divider());
        sp.Children.Add(Ui.T(store.AlertsEnabled ? "Desktop alerts are on — new anomalies also raise a notification." : "Desktop alerts are off. Turn them on with the Alerts button in the header.", 12, fg: Ui.MutedBrush, wrap: true));
        pageHost.Children.Add(Ui.Box(sp));
    }

    // ------------------------------------------------------------------ settings

    void BuildSettings()
    {
        var sp = new StackPanel { Spacing = 15 };

        var alerts = new StackPanel { Spacing = 11 };
        alerts.Children.Add(Ui.T("Alerts", 16.5, FontWeight.Bold));
        alerts.Children.Add(ToggleRow("Desktop notifications", "Raise a notification when a machine or host crosses a threshold.", store.AlertsEnabled, v =>
        {
            store.AlertsEnabled = v;
            SaveSettings();
            RefreshNotifyButton();
        }));
        alerts.Children.Add(Ui.Divider());
        alerts.Children.Add(NumberRow("GPU temperature", "Alert when a GPU reaches this temperature.", store.GpuTemp, "°C", v => { store.GpuTemp = v; SaveSettings(); }, 50, 110));
        alerts.Children.Add(NumberRow("GPU hotspot", "Alert when a reported GPU hotspot reaches this temperature.", store.GpuHotspot, "°C", v => { store.GpuHotspot = v; SaveSettings(); }, 50, 150));
        alerts.Children.Add(NumberRow("GPU memory temperature", "Alert when reported GPU memory reaches this temperature.", store.GpuMemoryTemp, "°C", v => { store.GpuMemoryTemp = v; SaveSettings(); }, 50, 150));
        alerts.Children.Add(NumberRow("Reliability", "Alert when machine reliability drops below this value.", store.ReliabilityAlert, "%", v => { store.ReliabilityAlert = v; SaveSettings(); }, 80, 100));
        alerts.Children.Add(NumberRow("CPU usage", "Alert when host CPU usage reaches this level.", store.CpuAlert, "%", v => { store.CpuAlert = v; SaveSettings(); }, 50, 100));
        alerts.Children.Add(NumberRow("Memory usage", "Alert when host memory usage reaches this level.", store.RamAlert, "%", v => { store.RamAlert = v; SaveSettings(); }, 50, 100));
        alerts.Children.Add(NumberRow("Root disk usage", "Alert when host root disk usage reaches this level.", store.DiskAlert, "%", v => { store.DiskAlert = v; SaveSettings(); }, 50, 100));
        alerts.Children.Add(Ui.Divider());
        alerts.Children.Add(ToggleRow("Machine offline", "Alert when a machine goes offline.", store.AlertOffline, v => { store.AlertOffline = v; SaveSettings(); }));
        alerts.Children.Add(ToggleRow("Host reports", "Alert when Vast.ai reports a problem on a machine.", store.AlertReports, v => { store.AlertReports = v; SaveSettings(); }));
        alerts.Children.Add(NumberRow("Repeat alerts after", "Do not repeat the same alert more often than this.", store.CooldownHours, "h", v => { store.CooldownHours = v; SaveSettings(); }, 1, 24));
        var resetRow = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        resetRow.Children.Add(Ui.Btn("Reset alert defaults", () =>
        {
            store.AlertsEnabled = true;
            store.GpuTemp = 85; store.GpuHotspot = 100; store.GpuMemoryTemp = 100; store.ReliabilityAlert = 98; store.CpuAlert = 95; store.RamAlert = 95; store.DiskAlert = 95;
            store.AlertOffline = true; store.AlertReports = true; store.CooldownHours = 6;
            SaveSettings();
            RefreshNotifyButton();
            Render();
        }, false, 12));
        alerts.Children.Add(resetRow);
        sp.Children.Add(Ui.Box(alerts));

        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,*") };
        var refresh = new StackPanel { Spacing = 11 };
        refresh.Children.Add(Ui.T("Refresh", 16.5, FontWeight.Bold));
        refresh.Children.Add(NumberRow("Dashboard refresh", "How often account, machines and earnings reload.", store.RefreshMinutes, "min", v =>
        {
            store.RefreshMinutes = (int)Math.Round(v);
            SaveSettings();
            if (refreshTimer != null) refreshTimer.Interval = TimeSpan.FromMinutes(Math.Clamp(store.RefreshMinutes, 1, 60));
        }, 1, 60));
        refresh.Children.Add(NumberRow("Vitals poll", "Seconds between host readings.", store.PollSeconds, "s", v =>
        {
            store.PollSeconds = (int)Math.Round(v);
            SaveSettings();
            if (pollTimer != null) pollTimer.Interval = TimeSpan.FromSeconds(Math.Clamp(store.PollSeconds, 1, 30));
        }, 1, 30));
        var refreshBox = Ui.Box(refresh);
        refreshBox.Margin = new Thickness(0, 0, 15, 0);
        row.Children.Add(refreshBox);

        var display = new StackPanel { Spacing = 11 };
        display.Children.Add(Ui.T("Appearance & format", 16.5, FontWeight.Bold));
        display.Children.Add(ToggleRow("Light theme", "Switch between the dark and light house style.", Ui.Light, v =>
        {
            store.Theme = v ? "light" : "dark";
            Store.Save(store);
            Ui.ApplyTheme(v, ThemeCatalog.Named(store.ColorTheme), store.GlassTransparency);
            RebuildKeepingScroll();
        }));
        if (store.ColorTheme != "graphite")
            display.Children.Add(SliderRow("Glass transparency", "How much of the wallpaper shows through glass panels. 100% is nearly clear.", store.GlassTransparency, "%", v =>
            {
                store.GlassTransparency = Math.Round(v);
                SaveSettings();
                Ui.ApplyTheme(store.Theme == "light", ThemeCatalog.Named(store.ColorTheme), store.GlassTransparency);
            }, 0, 100));
        display.Children.Add(Ui.T("Currency and period are chosen in the header. Host connections are managed from Vitals.", 12, fg: Ui.MutedBrush, wrap: true));
        var displayBox = Ui.Box(display);
        Grid.SetColumn(displayBox, 1);
        row.Children.Add(displayBox);
        sp.Children.Add(row);

        sp.Children.Add(BuildThemesPanel());

        var upd = new StackPanel { Spacing = 11 };
        upd.Children.Add(Ui.T("Updates", 16.5, FontWeight.Bold));
        var upRow = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        var upLeft = new StackPanel { Spacing = 1 };
        upLeft.Children.Add(Ui.T("Vast Monitor " + UpdateChecker.Current, 13.5, FontWeight.Medium));
        upLeft.Children.Add(Ui.T(updates.Message ?? "Check whether a newer release is published on GitHub.", 12, fg: Ui.MutedBrush, wrap: true));
        upRow.Children.Add(upLeft);
        Button? checkBtn = null;
        checkBtn = Ui.Btn("Check for updates", async () =>
        {
            if (checkBtn != null) checkBtn.IsEnabled = false;
            await updates.CheckAsync();
            if (page == "settings") Render();
        }, false, 12);
        checkBtn.IsEnabled = !updates.Installing;
        checkBtn.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(checkBtn, 1);
        upRow.Children.Add(checkBtn);
        upd.Children.Add(upRow);
        if (updates.Update is { } found)
        {
            var linkRow = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto,Auto,Auto") };
            linkRow.Children.Add(Ui.T($"Version {found.Version} is available.", 13.5, FontWeight.Medium));
            var column = 1;
            if (found.CanInstall)
            {
                Button? install = null;
                install = Ui.Btn(updates.Installing ? "Installing…" : "Download & install", async () =>
                {
                    if (install == null || updates.Installing) return;
                    install.Content = "Installing…";
                    install.IsEnabled = false;
                    var started = await updates.InstallAsync();
                    if (started)
                    {
                        await Task.Delay(700);
                        if (Application.Current?.ApplicationLifetime is Avalonia.Controls.ApplicationLifetimes.IClassicDesktopStyleApplicationLifetime lifetime)
                            lifetime.Shutdown();
                    }
                    else if (page == "settings") Render();
                }, true, 12);
                install.IsEnabled = !updates.Installing;
                install.VerticalAlignment = VerticalAlignment.Center;
                Grid.SetColumn(install, column++);
                linkRow.Children.Add(install);
            }
            else
            {
                var download = Ui.Btn("Download", () => OpenLink(found.Url), true, 12);
                download.VerticalAlignment = VerticalAlignment.Center;
                Grid.SetColumn(download, column++);
                linkRow.Children.Add(download);
            }
            var notes = Ui.Btn("Release notes", () => OpenLink(found.Page), false, 12);
            notes.Margin = new Thickness(8, 0, 0, 8);
            notes.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(notes, column);
            linkRow.Children.Add(notes);
            upd.Children.Add(linkRow);
        }
        upd.Children.Add(Ui.Divider());
        upd.Children.Add(ToggleRow("Check automatically", "Look for a newer release when Vast Monitor starts.", store.AutoUpdate, v =>
        {
            store.AutoUpdate = v;
            SaveSettings();
        }));
        sp.Children.Add(Ui.Box(upd));

        pageHost.Children.Add(sp);
    }

    Control BuildThemesPanel()
    {
        var panel = new StackPanel { Spacing = 11 };
        panel.Children.Add(Ui.T("Themes", 16.5, FontWeight.Bold));
        panel.Children.Add(Ui.T("Nine palettes with clear header art that becomes the dashboard wallpaper. Glass panels, tabs and charts pick up the theme colour.", 12, fg: Ui.MutedBrush, wrap: true));
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions("*,*,*,*") };
        var themes = ThemeCatalog.All;
        var rows = (themes.Count + 3) / 4;
        for (var r = 0; r < rows; r++) grid.RowDefinitions.Add(new RowDefinition(GridLength.Auto));
        for (var i = 0; i < themes.Count; i++)
        {
            var card = ThemeCard(themes[i]);
            card.Margin = new Thickness(i % 4 == 0 ? 0 : 6, i >= 4 ? 10 : 0, i % 4 == 3 ? 0 : 6, 0);
            Grid.SetRow(card, i / 4);
            Grid.SetColumn(card, i % 4);
            grid.Children.Add(card);
        }
        panel.Children.Add(grid);
        return Ui.Box(panel);
    }

    Control ThemeCard(ThemeDef theme)
    {
        var selected = theme.Id == store.ColorTheme;
        var layer = new Grid();
        if (theme.Art is { } art)
            layer.Children.Add(new Image { Source = art, Stretch = Stretch.UniformToFill, Height = 92 });
        else
            layer.Children.Add(new Border { Height = 92, Background = new SolidColorBrush(theme.Panel(Ui.Light)) });
        var label = new StackPanel { Spacing = 0 };
        label.Children.Add(new TextBlock { Text = theme.Name, FontSize = 13.5, FontWeight = FontWeight.SemiBold, Foreground = Brushes.White, FontFamily = Ui.Font, TextTrimming = TextTrimming.CharacterEllipsis });
        layer.Children.Add(new Border { VerticalAlignment = VerticalAlignment.Bottom, Background = new SolidColorBrush(Color.FromArgb(180, 0, 0, 0)), Padding = new Thickness(8, 5), Child = label });
        if (selected)
        {
            layer.Children.Add(new Border
            {
                HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, 7, 7, 0), CornerRadius = new CornerRadius(99),
                Background = new SolidColorBrush(theme.Accent(Ui.Light)), Padding = new Thickness(5, 1),
                Child = new TextBlock { Text = "✓", FontSize = 12, Foreground = Ui.BgBrush, FontFamily = Ui.Font }
            });
        }
        var card = new Border
        {
            CornerRadius = new CornerRadius(13), ClipToBounds = true, Height = 94,
            BorderThickness = new Thickness(selected ? 2 : 1),
            BorderBrush = selected ? new SolidColorBrush(theme.Accent(Ui.Light)) : Ui.LineBrush,
            Child = layer
        };
        var button = new Button
        {
            Content = card, Padding = new Thickness(0), BorderThickness = new Thickness(0),
            Background = Brushes.Transparent, CornerRadius = new CornerRadius(14),
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Focusable = false
        };
        button.Click += (_, _) => SelectTheme(theme);
        return button;
    }

    void SelectTheme(ThemeDef theme)
    {
        store.ColorTheme = theme.Id;
        Store.Save(store);
        Ui.ApplyTheme(Ui.Light, theme);
        RebuildKeepingScroll();
    }

    void SaveSettings() => Store.Save(store);

    static void OpenLink(string url)
    {
        if (string.IsNullOrWhiteSpace(url)) return;
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(url) { UseShellExecute = true }); }
        catch { /* ignore an unavailable browser */ }
    }

    Control ToggleRow(string title, string detail, bool value, Action<bool> set)
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        var left = new StackPanel { Spacing = 1 };
        left.Children.Add(Ui.T(title, 13.5, FontWeight.Medium));
        left.Children.Add(Ui.T(detail, 12, fg: Ui.MutedBrush, wrap: true));
        g.Children.Add(left);
        var current = value;
        var btn = Ui.Btn(current ? "On" : "Off", () => { }, false, 12);
        btn.MinWidth = 54;
        btn.Click += (_, _) =>
        {
            current = !current;
            btn.Content = current ? "On" : "Off";
            set(current);
        };
        Grid.SetColumn(btn, 1);
        g.Children.Add(btn);
        return g;
    }

    Control NumberRow(string title, string detail, double value, string unit, Action<double> set, double min, double max)
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto,Auto") };
        var left = new StackPanel { Spacing = 1 };
        left.Children.Add(Ui.T(title, 13.5, FontWeight.Medium));
        left.Children.Add(Ui.T(detail, 12, fg: Ui.MutedBrush, wrap: true));
        g.Children.Add(left);
        var current = value;
        var box = new TextBox
        {
            Text = value.ToString("0.#", CultureInfo.InvariantCulture), Width = 66, FontSize = 12.5,
            TextAlignment = TextAlignment.Right, VerticalAlignment = VerticalAlignment.Center,
            MinHeight = 30, Padding = new Thickness(8, 4), VerticalContentAlignment = VerticalAlignment.Center
        };
        Grid.SetColumn(box, 1);
        g.Children.Add(box);
        var u = Ui.T(unit, 12.5, fg: Ui.MutedBrush);
        u.Margin = new Thickness(6, 0, 0, 0);
        u.MinWidth = 20;
        Grid.SetColumn(u, 2);
        g.Children.Add(u);
        box.LostFocus += (_, _) =>
        {
            if (double.TryParse(box.Text, NumberStyles.Float, CultureInfo.InvariantCulture, out var v) && v >= min && v <= max)
            {
                current = v;
                box.Text = v.ToString("0.#", CultureInfo.InvariantCulture);
                set(v);
            }
            else box.Text = current.ToString("0.#", CultureInfo.InvariantCulture);
        };
        return g;
    }

    Control SliderRow(string title, string detail, double value, string unit, Action<double> set, double min, double max)
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        var left = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
        left.Children.Add(Ui.T(title, 13.5, FontWeight.Medium));
        left.Children.Add(Ui.T(detail, 12, fg: Ui.MutedBrush, wrap: true));
        g.Children.Add(left);
        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        var slider = new ValueSlider { Minimum = min, Maximum = max, Value = value, Width = 180, VerticalAlignment = VerticalAlignment.Center };
        var val = Ui.T($"{Math.Round(value):0} {unit}", 12, fg: Ui.MutedBrush);
        val.MinWidth = 34;
        val.TextAlignment = TextAlignment.Right;
        slider.ValueChanged = v => { val.Text = $"{Math.Round(v):0} {unit}"; set(Math.Round(v)); };
        right.Children.Add(Ui.PointerHost(slider));
        right.Children.Add(val);
        Grid.SetColumn(right, 1);
        g.Children.Add(right);
        return g;
    }

    // ------------------------------------------------------------------ dialogs

    void ShowConnectDialog()
    {
        var connected = api != null || (demo && snap != null && !string.IsNullOrEmpty(snap.Account));
        var hasSaved = !demo && !string.IsNullOrEmpty(store.VastKey);
        var win = new Window { Title = "Vast.ai account", Width = 480, SizeToContent = SizeToContent.Height, CanResize = false, WindowStartupLocation = WindowStartupLocation.CenterOwner, Background = Ui.PanelBrush, ShowInTaskbar = false };
        var box = new StackPanel { Margin = new Thickness(22), Spacing = 12 };
        box.Children.Add(Ui.T("Vast.ai account", 19, FontWeight.SemiBold));
        var msg = Ui.T("", 12, fg: Ui.BadBrush, wrap: true);
        if (connected || hasSaved)
        {
            var cur = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
            var label = connected && !string.IsNullOrEmpty(snap?.Account) ? "Account #" + snap!.Account : "Saved Vast.ai account";
            cur.Children.Add(Ui.T(label, 13, FontWeight.Medium));
            var discBtn = Ui.Btn(connected ? "Disconnect" : "Forget connection", () =>
            {
                if (busy) return;
                if (!demo)
                {
                    var previousKey = store.VastKey;
                    store.VastKey = null;
                    if (!Store.Save(store))
                    {
                        store.VastKey = previousKey;
                        msg.Text = "Could not remove the saved Vast.ai key. Your saved file was not changed.";
                        return;
                    }
                }
                api = null;
                snap = null;
                error = null;
                EvaluateAlerts();
                Render();
                win.Close();
            }, false, 12);
            discBtn.Foreground = Ui.BadBrush;
            Grid.SetColumn(discBtn, 1);
            cur.Children.Add(discBtn);
            box.Children.Add(new Border
            {
                Background = Ui.ControlBrush,
                CornerRadius = new CornerRadius(12),
                Padding = new Thickness(12, 9),
                Child = cur
            });
        }
        box.Children.Add(Ui.T("Use a key with read access to your account, machines and earnings. Confirmed host changes also need machine_write.", 12, fg: Ui.MutedBrush, wrap: true));
        var keyBox = new TextBox { Watermark = "Paste your Vast.ai API key", PasswordChar = '•', FontSize = 13 };
        box.Children.Add(keyBox);
        box.Children.Add(msg);
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right };
        row.Children.Add(Ui.Btn("Cancel", () => win.Close()));
        row.Children.Add(Ui.Btn("Connect account", async () =>
        {
            var key = keyBox.Text?.Trim() ?? "";
            if (key.Length < 10) { msg.Text = "Enter your Vast.ai API key."; return; }
            try
            {
                var test = new VastApi(key);
                await test.GetAsync("users/current");
                var previousKey = store.VastKey;
                store.VastKey = key;
                if (!Store.Save(store))
                {
                    store.VastKey = previousKey;
                    msg.Text = "Could not save the Vast.ai key. Your saved file was not changed.";
                    return;
                }
                api = test;
                win.Close();
                await RefreshAsync();
            }
            catch (Exception ex) { msg.Text = ex.Message; }
        }, true));
        box.Children.Add(row);
        win.Content = box;
        win.ShowDialog(this);
    }

    void ShowHostDialog()
    {
        var win = new Window { Title = "Connect host", Width = 480, Height = 400, CanResize = false, WindowStartupLocation = WindowStartupLocation.CenterOwner, Background = Ui.PanelBrush, ShowInTaskbar = false };
        var box = new StackPanel { Margin = new Thickness(22), Spacing = 8 };
        box.Children.Add(Ui.T("Connect host", 19, FontWeight.SemiBold));
        box.Children.Add(Ui.T("Direct agent — install the agent on the host, then compare its Host ID before connecting.", 12, fg: Ui.MutedBrush, wrap: true));
        var ipBox = new TextBox { Watermark = "Private IPv4 address", FontSize = 13, Text = hostInfo?.Ip ?? "" };
        var portBox = new TextBox { Watermark = "Port", FontSize = 13, Text = (hostInfo?.Port ?? 9455).ToString() };
        var nameBox = new TextBox { Watermark = "Host name (optional)", FontSize = 13, Text = hostInfo?.Name ?? "" };
        var passBox = new TextBox { Watermark = "Agent password", PasswordChar = '•', FontSize = 13 };
        var msg = Ui.T("", 12, fg: Ui.BadBrush, wrap: true);
        box.Children.Add(ipBox); box.Children.Add(portBox); box.Children.Add(nameBox); box.Children.Add(passBox); box.Children.Add(msg);
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right };
        row.Children.Add(Ui.Btn("Cancel", () => win.Close()));
        row.Children.Add(Ui.Btn("Connect", async () =>
        {
            if (!TryParseIp(ipBox.Text, out _)) { msg.Text = "Enter a private IPv4 address (10.x, 172.16–31.x, 192.168.x)."; return; }
            if (!int.TryParse(portBox.Text?.Trim(), out var port) || port is < 1 or > 65535) { msg.Text = "Enter a port between 1 and 65535."; return; }
            var info = new HostInfo { Source = "agent", Ip = ipBox.Text!.Trim(), Port = port, Name = nameBox.Text?.Trim() ?? "", Secret = "" };
            try
            {
                if (string.IsNullOrEmpty(passBox.Text)) throw new HostException("Enter the agent password.");
                var fingerprint = await HostClient.DiscoverFingerprintAsync(info.Ip, info.Port);
                var code = string.Join("-", Enumerable.Range(0, 5).Select(i => fingerprint.Substring(i * 4, 4).ToUpperInvariant()));
                var confirm = new Window { Title = "Verify host ID", Width = 460, Height = 220, CanResize = false, WindowStartupLocation = WindowStartupLocation.CenterOwner, Background = Ui.PanelBrush, ShowInTaskbar = false };
                var content = new StackPanel { Margin = new Thickness(22), Spacing = 12 };
                content.Children.Add(Ui.T("Compare this Host ID with the one displayed on the host. Only continue if they match.", 13, fg: Ui.MutedBrush, wrap: true));
                content.Children.Add(Ui.T("Host ID: " + code, 16, FontWeight.SemiBold));
                var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right };
                buttons.Children.Add(Ui.Btn("Cancel", () => confirm.Close(false)));
                buttons.Children.Add(Ui.Btn("Code matches", () => confirm.Close(true), true));
                content.Children.Add(buttons); confirm.Content = content;
                if (!await confirm.ShowDialog<bool>(win)) return;
                info.Fingerprint = fingerprint;
                var client = await HostClient.ConnectAsync(info, passBox.Text ?? "");
                passBox.Text = "";
                await CompleteHostConnect(client, info);
                win.Close();
            }
            catch (Exception ex) { msg.Text = ex.Message; }
        }, true));
        box.Children.Add(row);
        win.Content = box;
        win.ShowDialog(this);
    }

    static bool TryParseIp(string? text, out string ip)
    {
        ip = (text ?? "").Trim();
        var parts = ip.Split('.');
        if (parts.Length != 4) return false;
        var nums = new int[4];
        for (var i = 0; i < 4; i++) if (!int.TryParse(parts[i], out nums[i]) || nums[i] < 0 || nums[i] > 255) return false;
        return nums[0] == 10 || nums[0] == 127 || (nums[0] == 192 && nums[1] == 168) || (nums[0] == 172 && nums[1] >= 16 && nums[1] <= 31);
    }

    async Task ConnectHostAsync(HostInfo info, string? password)
    {
        try
        {
            if (password == null && string.IsNullOrEmpty(info.Fingerprint))
            {
                var fingerprint = await HostClient.DiscoverFingerprintAsync(info.Ip, info.Port);
                var code = string.Join("-", Enumerable.Range(0, 5).Select(i => fingerprint.Substring(i * 4, 4).ToUpperInvariant()));
                var confirm = new Window { Title = "Verify saved host ID", Width = 460, Height = 220, CanResize = false, WindowStartupLocation = WindowStartupLocation.CenterOwner, Background = Ui.PanelBrush, ShowInTaskbar = false };
                var content = new StackPanel { Margin = new Thickness(22), Spacing = 12 };
                content.Children.Add(Ui.T("Compare this Host ID with the one displayed on the host. Only continue if they match.", 13, fg: Ui.MutedBrush, wrap: true));
                content.Children.Add(Ui.T("Host ID: " + code, 16, FontWeight.SemiBold));
                var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right };
                buttons.Children.Add(Ui.Btn("Cancel", () => confirm.Close(false)));
                buttons.Children.Add(Ui.Btn("Code matches", () => confirm.Close(true), true));
                content.Children.Add(buttons); confirm.Content = content;
                if (!await confirm.ShowDialog<bool>(this)) return;
                // Do not mutate the saved entry until pinned authentication succeeds.
                info = new HostInfo { Source = info.Source, Ip = info.Ip, Port = info.Port, Name = info.Name,
                    Secret = info.Secret, CredentialFormat = info.CredentialFormat, Fingerprint = fingerprint };
            }
            var client = password == null ? await HostClient.RestoreAsync(info) : await HostClient.ConnectAsync(info, password);
            await CompleteHostConnect(client, info);
        }
        catch (Exception ex) { hostError = ex.Message; Render(); }
    }

    async Task CompleteHostConnect(HostClient client, HostInfo info)
    {
        host = client;
        hostInfo = info;
        hostError = null;
        var existing = store.Hosts.FirstOrDefault(h => HostKey(h) == HostKey(info));
        if (existing != null) store.Hosts[store.Hosts.IndexOf(existing)] = info;
        else store.Hosts.Add(info);
        store.SelectedHost = HostKey(info);
        Store.Save(store);
        RestartFleet();
        vitalsHistory.Clear();
        ResetControls();
        ResetVitalsFilters();
        try { foreach (var point in (await client.HistoryAsync()).OrderBy(h => h.Time)) RecordReading(point); } catch { /* history is optional */ }
        await PollAsync();
        _ = LoadControlsAsync(true);
        pollTimer ??= new DispatcherTimer { Interval = TimeSpan.FromSeconds(Math.Clamp(store.PollSeconds, 1, 30)) };
        pollTimer.Tick -= OnPollTick;
        pollTimer.Tick += OnPollTick;
        pollTimer.Start();
    }

    void OnPollTick(object? sender, EventArgs e) => _ = PollAsync();

    async Task PollAsync()
    {
        if (host == null) return;
        try
        {
            var r = await host.LatestAsync();
            hostError = null;
            reading = r;
            RecordReading(r);
        }
        catch (Exception ex) { hostError = ex.Message; }
        EvaluateAlerts();
        if (page == "controls" && hostInfo?.Source == "agent" && !ControlsBusy && !controlDragging &&
            (DateTime.Now - controlsFetched).TotalSeconds >= 15)
            _ = LoadControlsAsync();
        if (controlDragging) return;
        if (page == "overview" || page == "vitals" || page == "alerts") Render();
    }

    void RecordReading(Reading r)
    {
        if (vitalsHistory.Count > 0 && vitalsHistory[^1].Time == r.Time) { vitalsHistory[^1] = r; return; }
        vitalsHistory.Add(r);
        if (vitalsHistory.Count > 900) vitalsHistory.RemoveRange(0, vitalsHistory.Count - 900);
    }

    // ------------------------------------------------------------------ export

    void ExportCsv()
    {
        if (snap == null) return;
        var sb = new System.Text.StringBuilder();
        if (page == "alerts")
        {
            sb.AppendLine("Machine,Status,Detail");
            foreach (var m in snap.Machines)
            {
                if (m.Online == false) sb.AppendLine($"\"{m.Name}\",offline,\"Check power and network\"");
                if (m.Temp >= 85) sb.AppendLine($"\"{m.Name}\",gpu-temp,\"{m.Temp:0.0} C\"");
            }
        }
        else
        {
            sb.AppendLine("Date UTC,GPU rental,Storage,Upload,Download,Total");
            foreach (var d in Enumerable.Range(snap.First, snap.Span).Reverse())
            {
                if (!snap.Days.TryGetValue(d, out var v)) continue;
                sb.AppendLine($"{DateTimeOffset.FromUnixTimeSeconds((long)d * 86400).UtcDateTime:yyyy-MM-dd},{v[0]:0.00},{v[1]:0.00},{v[2]:0.00},{v[3]:0.00},{v.Sum():0.00}");
            }
        }
        try
        {
            Directory.CreateDirectory(Store.Dir);
            var path = Path.Combine(Store.Dir, $"vast-{page}-{DateTime.Now:yyyyMMdd}.csv");
            File.WriteAllText(path, sb.ToString());
            noticeText.Text = "Saved " + path;
            noticeText.Foreground = Ui.GoodBrush;
            noticeText.IsVisible = true;
        }
        catch (Exception ex)
        {
            noticeText.Text = ex.Message;
            noticeText.Foreground = Ui.BadBrush;
            noticeText.IsVisible = true;
        }
    }
}
