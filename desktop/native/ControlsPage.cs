using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using System.Globalization;
using System.Text.Json.Nodes;

namespace VastMonitor;

// Controls page — GPU power limits and fan control (mirrors the macOS Controls page).
// Rows are built once per structure and then updated in place: a speed change or a poll
// never rebuilds the page (no flicker on the other cards).
public sealed partial class MainWindow
{
    static readonly (string Code, string Title)[] FanRoleOptions =
    {
        ("", "Automatic"), ("cpu", "CPU fan"), ("cpu_opt", "CPU optional fan"), ("chassis", "Chassis fan"),
        ("chassis1", "Chassis fan 1"), ("chassis2", "Chassis fan 2"), ("chassis3", "Chassis fan 3"), ("chassis4", "Chassis fan 4"),
        ("aio", "AIO pump"), ("water", "Water pump"), ("gpu", "GPU fan"), ("chipset", "Chipset fan"),
        ("m2", "M.2 fan"), ("vrm", "VRM fan"), ("psu", "PSU fan"),
    };

    static string FanRoleLabel(string code) => FanRoleOptions.FirstOrDefault(o => o.Code == code && code.Length > 0).Title ?? "";

    bool FanRoleTaken(string? role, string id) => !string.IsNullOrEmpty(role) &&
        fansInfo?.Fans.Any(f => f.Kind != "gpu" && f.Id != id && f.Role == role) == true;

    string controlsSignature = "";
    bool controlsRenderPending;
    readonly List<Action> controlsSync = new();

    bool ControlsBusy => controlsBusyKey.Length > 0;

    /// Rebuild the Controls page only once the slider drag has finished.
    void FlushControlsRender()
    {
        if (!controlsRenderPending) return;
        controlsRenderPending = false;
        Render();
    }

    string ControlsSignature()
    {
        var power = powerInfo == null ? "none" : $"{powerInfo.Control}:{powerInfo.Reason}:{string.Join(",", powerInfo.Gpus.Select(g => g.Index))}";
        var fans = fansInfo == null ? "none" : $"{fansInfo.Control}:{fansInfo.ExclusiveFanRoles}:{fansInfo.Reason}:" +
            string.Join(",", fansInfo.Fans.Select(f => $"{f.Id},{f.Kind},{f.Detail}"));
        return $"{hostInfo?.Source}|{host?.Info.Ip}|{power}|{fans}|{(store.ShowFanRpm ? 1 : 0)}|{controlsError}";
    }

    /// Update the existing Controls rows in place; only a structural change (new fans, roles, errors) rebuilds.
    void RefreshControls()
    {
        if (page != "controls" || controlDragging) return;
        if (controlsSync.Count == 0 || ControlsSignature() != controlsSignature) { Render(); return; }
        foreach (var sync in controlsSync) sync();
    }

    void BuildControls()
    {
        controlsSync.Clear();
        controlsSignature = ControlsSignature();
        pageHost.Children.Add(VitalsHostHeader(false));
        var refreshWarning = Ui.T("", 12.5, fg: Ui.BadBrush, wrap: true);
        void UpdateRefreshWarning()
        {
            refreshWarning.IsVisible = controlsRefreshError.Length > 0;
            refreshWarning.Text = $"Could not refresh controls. {controlsRefreshError}";
        }
        UpdateRefreshWarning();
        controlsSync.Add(UpdateRefreshWarning);
        pageHost.Children.Add(refreshWarning);
        if (host == null && reading == null)
        {
            var note = new StackPanel { Spacing = 6 };
            note.Children.Add(Ui.T("Connect a host to control GPU power limits and fan speeds.", 13.5, FontWeight.Medium));
            note.Children.Add(Ui.T("Controls work with a Direct agent host that has the control helper enabled.", 12, fg: Ui.MutedBrush, wrap: true));
            pageHost.Children.Add(Ui.Box(note));
            return;
        }
        pageHost.Children.Add(PowerLimitsCard());
        pageHost.Children.Add(FansCard());
    }

    static void SetToggle(Button button, bool active)
    {
        button.Background = active ? Ui.AccentBrush : Ui.ControlBrush;
        button.Foreground = active ? Ui.BgBrush : Ui.InkBrush;
    }

    void ResetControls()
    {
        ++controlsRevision;
        controlsLoading = controlDragging = controlsRenderPending = false;
        controlsFetched = DateTime.MinValue;
        controlsBusyKey = controlsError = controlsRefreshError = controlsSignature = "";
        powerInfo = null; fansInfo = null;
        powerDraft.Clear(); fanDraft.Clear(); controlsSync.Clear();
    }

    long BeginControlsChange(string row)
    {
        var revision = ++controlsRevision;
        controlsLoading = false;
        controlsBusyKey = row;
        RefreshControls();
        return revision;
    }

    void EndControlsChange(long revision)
    {
        if (controlsRevision != revision) return;
        controlsBusyKey = "";
        RefreshControls();
    }

    async Task LoadControlsAsync(bool force = false)
    {
        if (demo) return;
        var client = host;
        if (client == null || hostInfo?.Source != "agent") return;
        if (ControlsBusy || controlDragging) return;
        if (controlsLoading || (!force && (DateTime.Now - controlsFetched).TotalSeconds < 15)) return;
        var revision = ++controlsRevision;
        controlsLoading = true;
        controlsFetched = DateTime.Now;
        try
        {
            var power = await client.PowerAsync();
            var fans = await client.FansAsync();
            if (controlsRevision != revision || controlDragging) return;
            controlsRefreshError = "";
            powerInfo = power; fansInfo = fans;
        }
        catch (Exception ex)
        {
            if (controlsRevision == revision) controlsRefreshError = ex.Message;
        }
        finally
        {
            if (controlsRevision == revision)
            {
                controlsLoading = false;
                RefreshControls();
            }
        }
    }

    async Task ApplyPowerAsync(int index, double? watts, bool reset)
    {
        if (ControlsBusy) return;
        controlsError = "";
        if (demo && powerInfo != null)
        {
            var gpu = powerInfo.Gpus.FirstOrDefault(g => g.Index == index);
            if (gpu != null) { gpu.Limit = reset ? gpu.DefaultLimit : Math.Round(watts ?? gpu.Limit); powerDraft.Remove(index); }
            RefreshControls();
            return;
        }
        if (host is not { } client) return;
        var revision = BeginControlsChange($"p{index}");
        try
        {
            var result = await client.SetPowerAsync(index, watts, reset);
            if (controlsRevision != revision) return;
            powerInfo = result;
            powerDraft.Remove(index);
        }
        catch (Exception ex) { if (controlsRevision == revision) controlsError = ex.Message; }
        finally { EndControlsChange(revision); }
    }

    async Task SetFanAsync(string id, string mode, double? percent = null)
    {
        var body = new JsonObject { ["id"] = id, ["mode"] = mode };
        if (percent is { } value) body["percent"] = Math.Round(value);
        await ChangeFansAsync(body);
    }

    /// <summary>One slider per GPU drives every fan of that GPU; the agent applies the speed to all of them.</summary>
    async Task SetGpuFansAsync(int gpu, string mode, double? percent = null)
    {
        var body = new JsonObject { ["gpu"] = gpu, ["mode"] = mode };
        if (percent is { } value) body["percent"] = Math.Round(value);
        await ChangeFansAsync(body);
    }

    static int? FanGpu(FanInfo fan)
    {
        if (!fan.Id.StartsWith("gpu", StringComparison.Ordinal)) return null;
        var head = fan.Id.Split('/')[0];
        return int.TryParse(head.AsSpan(3), out var index) ? index : null;
    }

    async Task ChangeFansAsync(JsonObject body)
    {
        if (ControlsBusy) return;
        controlsError = "";
        int? group = body["gpu"] is JsonValue gv && gv.TryGetValue<int>(out var gpu) ? gpu : null;
        var id = body["id"]?.GetValue<string>() ?? "";
        var draftKey = group is { } g ? $"gpu{g}" : id;
        if (demo && fansInfo != null)
        {
            var mode = body["mode"]?.GetValue<string>() ?? "manual";
            var percent = body["percent"]?.GetValue<double>();
            foreach (var fan in fansInfo.Fans)
            {
                if (group is { } index ? fan.Kind != "gpu" || FanGpu(fan) != index : fan.Id != id) continue;
                fan.Mode = mode;
                if (mode == "manual" && percent is { } p) fan.Percent = p;
            }
            fanDraft.Remove(draftKey);
            RefreshControls();
            return;
        }
        if (host is not { } client) return;
        var revision = BeginControlsChange(draftKey);
        try
        {
            var result = await client.SetFanAsync(body);
            if (controlsRevision != revision) return;
            fansInfo = result;
        }
        catch (Exception ex) { if (controlsRevision == revision) controlsError = ex.Message; }
        finally
        {
            if (controlsRevision == revision) fanDraft.Remove(draftKey);
            EndControlsChange(revision);
        }
    }

    /// <summary>Name a motherboard fan ("cpu", "chassis1", …; "" = automatic from labels). Stored on the host.</summary>
    async Task SetFanRoleAsync(string id, string role)
    {
        if (ControlsBusy || fansInfo?.ExclusiveFanRoles != true) return;
        var desired = role.Length == 0 ? fansInfo?.Fans.FirstOrDefault(f => f.Id == id)?.RoleAuto : role;
        if (desired != null && FanRoleTaken(desired, id))
        {
            controlsError = $"{FanRoleLabel(desired)} is already assigned to another controller.";
            RefreshControls();
            return;
        }
        controlsError = "";
        if (demo && fansInfo != null)
        {
            var fan = fansInfo.Fans.FirstOrDefault(f => f.Id == id);
            if (fan != null)
            {
                var (autoRole, autoTitle) = Demo.FanAuto(id);
                fan.RoleSaved = role.Length > 0 ? role : null;
                fan.Role = role.Length > 0 ? role : autoRole;
                fan.Title = role.Length > 0 ? FanRoleLabel(role) : autoTitle;
            }
            RefreshControls();
            return;
        }
        if (host is not { } client) return;
        var revision = BeginControlsChange($"role:{id}");
        try
        {
            var result = await client.SetFanAsync(new JsonObject { ["id"] = id, ["role"] = role });
            if (controlsRevision == revision) fansInfo = result;
        }
        catch (Exception ex) { if (controlsRevision == revision) controlsError = ex.Message; }
        finally { EndControlsChange(revision); }
    }

    Control PowerLimitsCard()
    {
        var sp = new StackPanel { Spacing = 10 };
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        head.Children.Add(Ui.T("GPU power limits", 14.5, FontWeight.SemiBold));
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
        var index = gpu.Index;
        var sp = new StackPanel { Spacing = 6 };
        var info = new StackPanel { Spacing = 1 };
        info.Children.Add(Ui.T($"GPU {index} · {gpu.Name}", 13, FontWeight.Medium));
        var meta = Ui.T(PowerMeta(gpu), 11.5, fg: Ui.MutedBrush);
        info.Children.Add(meta);
        PowerGpu? Live() => powerInfo?.Gpus.FirstOrDefault(g => g.Index == index);
        if (!control)
        {
            var line = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
            line.Children.Add(info);
            var val = Ui.T($"{Math.Round(gpu.Limit):0} W", 13, FontWeight.SemiBold);
            Grid.SetColumn(val, 1);
            line.Children.Add(val);
            sp.Children.Add(line);
            controlsSync.Add(() =>
            {
                var live = Live(); if (live == null) return;
                meta.Text = PowerMeta(live);
                val.Text = $"{Math.Round(live.Limit):0} W";
            });
            return sp;
        }
        var top = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        top.Children.Add(info);
        var draftStart = powerDraft.TryGetValue(index, out var startDraft) ? startDraft : gpu.Limit;
        var readout = Ui.T($"{Math.Round(draftStart):0} W", 13, FontWeight.SemiBold);
        readout.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(readout, 1);
        top.Children.Add(readout);
        sp.Children.Add(top);

        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto,Auto") };
        var slider = new ValueSlider { Minimum = Math.Min(gpu.Min, gpu.Max), Maximum = Math.Max(gpu.Min, gpu.Max), Value = draftStart, Height = 24, VerticalAlignment = VerticalAlignment.Center };
        var apply = Ui.Btn("Apply", () => { }, true, 12);
        var reset = Ui.Btn("Reset", () => { }, false, 12);
        apply.Margin = new Thickness(8, 0, 0, 0);
        reset.Margin = new Thickness(6, 0, 0, 0);
        void Update()
        {
            var live = Live(); if (live == null) return;
            var busy = ControlsBusy;
            var draft = powerDraft.TryGetValue(index, out var kept) ? kept : live.Limit;
            meta.Text = PowerMeta(live);
            readout.Text = $"{Math.Round(draft):0} W";
            if (Math.Abs(slider.Value - draft) > 0.01) slider.Value = draft;
            slider.IsEnabled = !busy;
            apply.IsEnabled = Math.Abs(draft - live.Limit) >= 0.5 && !busy;
            reset.IsEnabled = Math.Abs(live.Limit - live.DefaultLimit) >= 0.5 && !busy;
        }
        slider.ValueChanged = v =>
        {
            var value = Math.Round(v / 5) * 5;
            slider.Value = value;
            powerDraft[index] = value;
            readout.Text = $"{value:0} W";
            var live = Live();
            if (live != null) apply.IsEnabled = Math.Abs(value - live.Limit) >= 0.5 && !ControlsBusy;
        };
        slider.DragStart = () => { controlDragging = true; };
        slider.DragEnd = () => { controlDragging = false; FlushControlsRender(); RefreshControls(); };
        slider.DragCancel = () => { controlDragging = false; FlushControlsRender(); RefreshControls(); };
        apply.Click += (_, _) => _ = ApplyPowerAsync(index, powerDraft.TryGetValue(index, out var w) ? w : (Live()?.Limit ?? 0), false);
        reset.Click += (_, _) => _ = ApplyPowerAsync(index, null, true);
        row.Children.Add(Ui.PointerHost(slider));
        Grid.SetColumn(apply, 1);
        row.Children.Add(apply);
        Grid.SetColumn(reset, 2);
        row.Children.Add(reset);
        sp.Children.Add(row);
        controlsSync.Add(Update);
        Update();
        return sp;
    }

    static string PowerMeta(PowerGpu gpu) =>
        $"Limit {Math.Round(gpu.Limit):0} W · Default {Math.Round(gpu.DefaultLimit):0} W · Range {Math.Round(gpu.Min):0}–{Math.Round(gpu.Max):0} W";

    Control FansCard()
    {
        var sp = new StackPanel { Spacing = 10 };
        var head = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        var headLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        headLeft.Children.Add(Ui.T("Fans", 14.5, FontWeight.SemiBold));
        head.Children.Add(headLeft);
        var headRight = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        headRight.Children.Add(Ui.T("Show RPM", 11.5, fg: Ui.MutedBrush));
        var toggle = Ui.Btn(store.ShowFanRpm ? "On" : "Off", () => { store.ShowFanRpm = !store.ShowFanRpm; Store.Save(store); Render(); }, store.ShowFanRpm, 11.5);
        toggle.Padding = new Thickness(12, 4);
        Avalonia.Automation.AutomationProperties.SetName(toggle, "Show RPM");
        headRight.Children.Add(toggle);
        Grid.SetColumn(headRight, 1);
        head.Children.Add(headRight);
        sp.Children.Add(head);

        if (host != null && hostInfo?.Source == "beszel")
        {
            sp.Children.Add(Ui.T("Power and fan controls need a Direct agent host.", 12.5, fg: Ui.MutedBrush, wrap: true));
        }
        else if (fansInfo is { } info)
        {
            var gpuFans = info.Fans.Where(f => f.Kind == "gpu").ToList();
            var otherFans = info.Fans.Where(f => f.Kind != "gpu").ToList();
            var gpuKeys = gpuFans.Select(f => FanGpu(f) ?? 0).Distinct().OrderBy(k => k).ToList();
            if (info.Fans.Count == 0) sp.Children.Add(Ui.T("No fan sensors reported.", 12.5, fg: Ui.MutedBrush));
            else
            {
                if (gpuKeys.Count > 0)
                {
                    for (var g = 0; g < gpuKeys.Count; g++)
                    {
                        var key = gpuKeys[g];
                        var fans = gpuFans.Where(f => (FanGpu(f) ?? 0) == key).ToList();
                        if (g > 0) sp.Children.Add(Ui.Divider());
                        sp.Children.Add(GpuFanGroupRow(key, fans, info.Control));
                    }
                    if (otherFans.Count > 0) sp.Children.Add(Ui.Divider());
                }
                for (var i = 0; i < otherFans.Count; i++)
                {
                    if (i > 0) sp.Children.Add(Ui.Divider());
                    var fan = otherFans[i];
                    sp.Children.Add(fan.Controllable && info.Control ? FanControlRow(fan) : fan.Controllable ? FanReadoutRow(fan) : FanReadOnlyRow(fan));
                }
            }
            if (!info.ExclusiveFanRoles && otherFans.Count > 0) sp.Children.Add(Ui.T("Update the Vast Monitor agent to change fan types.", 12, fg: Ui.MutedBrush, wrap: true));
            if (info.ExclusiveFanRoles && otherFans.Count > 0) sp.Children.Add(Ui.T("Choose a fan name to set its type. Each fan type can be used once per host.", 12, fg: Ui.MutedBrush, wrap: true));
            if (!info.Control && info.Reason.Length > 0) sp.Children.Add(Ui.T(info.Reason, 12, fg: Ui.MutedBrush, wrap: true));
            if (controlsError.Length > 0) sp.Children.Add(Ui.T(controlsError, 12, fg: Ui.BadBrush, wrap: true));
        }
        else sp.Children.Add(Ui.T(controlsError.Length > 0 ? controlsError : "Reading host fans…", 12.5,
            fg: controlsError.Length > 0 ? Ui.BadBrush : Ui.MutedBrush, wrap: true));
        return Ui.Box(sp);
    }

    /// Fan name as a menu (Automatic / CPU fan / chassis fan / pump / …) with the chip below.
    Control FanInfoBlock(FanInfo fan)
    {
        var info = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
        var name = Ui.T(fan.Title, 13, FontWeight.Medium);
        if (fansInfo?.ExclusiveFanRoles != true)
        {
            info.Children.Add(name);
            if (fan.Detail.Length > 0) info.Children.Add(Ui.T(fan.Detail, 11.5, fg: Ui.MutedBrush));
            controlsSync.Add(() =>
            {
                var live = fansInfo?.Fans.FirstOrDefault(f => f.Id == fan.Id);
                if (live != null) name.Text = live.Title;
            });
            return info;
        }
        var chevron = Ui.T(" ▾", 10, fg: Ui.MutedBrush);
        var label = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        label.Children.Add(name);
        label.Children.Add(chevron);
        var menu = new MenuFlyout();
        FanInfo? Live() => fansInfo?.Fans.FirstOrDefault(f => f.Id == fan.Id);
        var items = new List<(string Code, string Title, MenuItem Item)>();
        foreach (var (code, title) in FanRoleOptions)
        {
            var item = new MenuItem();
            item.Click += (_, _) => { if ((Live()?.RoleSaved ?? "") != code) _ = SetFanRoleAsync(fan.Id, code); };
            items.Add((code, title, item));
            menu.Items.Add(item);
        }
        var button = new Button
        {
            Content = label, Background = Brushes.Transparent, BorderThickness = new Thickness(0),
            Padding = new Thickness(0), Focusable = false, Flyout = menu,
            Cursor = new Cursor(StandardCursorType.Hand), HorizontalAlignment = HorizontalAlignment.Left,
        };
        void Update()
        {
            var live = Live(); if (live == null) return;
            name.Text = live.Title;
            Avalonia.Automation.AutomationProperties.SetName(button, "Identify " + live.Title);
            button.IsEnabled = !ControlsBusy;
            foreach (var (code, title, item) in items)
            {
                var taken = FanRoleTaken(code.Length == 0 ? live.RoleAuto : code, live.Id);
                var baseTitle = code.Length == 0 && FanRoleLabel(live.RoleAuto ?? "") is { Length: > 0 } auto
                    ? $"Automatic ({auto})" : title;
                var itemTitle = taken ? $"{baseTitle} (in use)" : baseTitle;
                item.Header = (live.RoleSaved ?? "") == code ? "✓ " + itemTitle : itemTitle;
                item.IsEnabled = !taken && !ControlsBusy;
            }
        }
        controlsSync.Add(Update);
        Update();
        ToolTip.SetTip(button, "Identify fan");
        info.Children.Add(button);
        if (fan.Detail.Length > 0) info.Children.Add(Ui.T(fan.Detail, 11.5, fg: Ui.MutedBrush));
        return info;
    }

    Control GpuFanGroupRow(int gpuIndex, List<FanInfo> fans, bool control)
    {
        var model = fans.Select(f => f.Detail).FirstOrDefault(d => d.Length > 0) ?? "";
        var title = Ui.T(model.Length > 0 ? $"GPU {gpuIndex} · {model}" : $"GPU {gpuIndex}", 13, FontWeight.Medium);
        title.VerticalAlignment = VerticalAlignment.Center;
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        row.Children.Add(title);
        List<FanInfo> Live() => fansInfo?.Fans.Where(f => f.Kind == "gpu" && FanGpu(f) == gpuIndex).ToList() ?? new List<FanInfo>();
        if (!control)
        {
            var plain = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
            var valueText = Ui.T("", 13, FontWeight.SemiBold);
            plain.Children.Add(valueText);
            var plainRpm = Ui.T("", 11.5, fg: Ui.MutedBrush);
            plainRpm.MinWidth = 62; plainRpm.TextAlignment = TextAlignment.Right;
            plain.Children.Add(plainRpm);
            Grid.SetColumn(plain, 1);
            row.Children.Add(plain);
            controlsSync.Add(() =>
            {
                var current = Live(); if (current.Count == 0) return;
                var percents = current.Where(f => f.Percent.HasValue).Select(f => f.Percent!.Value).ToList();
                var mean = percents.Count > 0 ? percents.Average() : Math.Min(current.Max(f => f.Min ?? 0), current.Min(f => f.Max ?? 100));
                var rpms = current.Where(f => f.Rpm.HasValue).Select(f => f.Rpm!.Value).ToList();
                valueText.Text = $"{Math.Round(mean):0} %";
                plainRpm.Text = rpms.Count > 0 ? $"{Math.Round(rpms.Average()):0} RPM" : "—";
                plainRpm.IsVisible = store.ShowFanRpm;
            });
            return row;
        }
        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        var autoBtn = Ui.Btn("Auto", () => { }, false, 11.5);
        var manualBtn = Ui.Btn("Manual", () => { }, false, 11.5);
        autoBtn.Padding = new Thickness(10, 4);
        manualBtn.Padding = new Thickness(10, 4);
        var readout = Ui.T("", 12.5, FontWeight.SemiBold);
        readout.MinWidth = 40; readout.TextAlignment = TextAlignment.Right;
        var slider = new ValueSlider { Width = 130, Height = 24, VerticalAlignment = VerticalAlignment.Center };
        var rpmText = Ui.T("", 11.5, fg: Ui.MutedBrush);
        rpmText.MinWidth = 62; rpmText.TextAlignment = TextAlignment.Right;
        var draftKey = $"gpu{gpuIndex}";
        void Update()
        {
            var current = Live(); if (current.Count == 0) return;
            var manual = current.Any(f => f.Mode == "manual");
            var lower = Math.Min(current.Max(f => f.Min ?? 0), current.Min(f => f.Max ?? 100));
            var upper = Math.Max(current.Max(f => f.Min ?? 0), current.Min(f => f.Max ?? 100));
            var percents = current.Where(f => f.Percent.HasValue).Select(f => f.Percent!.Value).ToList();
            var mean = percents.Count > 0 ? percents.Average() : lower;
            var busy = ControlsBusy;
            var value = Math.Clamp(fanDraft.TryGetValue(draftKey, out var draft) ? draft : mean, lower, upper);
            slider.Minimum = lower; slider.Maximum = upper;
            if (Math.Abs(slider.Value - value) > 0.01) slider.Value = value;
            readout.Text = $"{Math.Round(value):0} %";
            SetToggle(autoBtn, !manual); SetToggle(manualBtn, manual);
            autoBtn.IsEnabled = !busy; manualBtn.IsEnabled = !busy;
            slider.IsEnabled = manual && !busy;
            var rpms = current.Where(f => f.Rpm.HasValue).Select(f => f.Rpm!.Value).ToList();
            rpmText.Text = rpms.Count > 0 ? $"{Math.Round(rpms.Average()):0} RPM" : "—";
            rpmText.IsVisible = store.ShowFanRpm;
        }
        slider.ValueChanged = v =>
        {
            var rounded = Math.Round(v / 5) * 5;
            slider.Value = rounded;
            fanDraft[draftKey] = rounded;
            readout.Text = $"{rounded:0} %";
        };
        slider.DragStart = () => { controlDragging = true; };
        slider.DragCancel = () => { fanDraft.Remove(draftKey); controlDragging = false; FlushControlsRender(); RefreshControls(); };
        slider.DragEnd = () =>
        {
            controlDragging = false;
            FlushControlsRender();
            var current = Live(); if (current.Count == 0) return;
            var lower = Math.Min(current.Max(f => f.Min ?? 0), current.Min(f => f.Max ?? 100));
            var upper = Math.Max(current.Max(f => f.Min ?? 0), current.Min(f => f.Max ?? 100));
            var mean = current.Where(f => f.Percent.HasValue).Select(f => f.Percent!.Value).DefaultIfEmpty(lower).Average();
            var percent = Math.Round(fanDraft.TryGetValue(draftKey, out var kept) ? kept : mean);
            _ = SetGpuFansAsync(gpuIndex, "manual", Math.Clamp(percent, lower, upper));
        };
        autoBtn.Click += (_, _) => { if (Live().Any(f => f.Mode == "manual")) _ = SetGpuFansAsync(gpuIndex, "auto"); };
        manualBtn.Click += (_, _) =>
        {
            var current = Live(); if (current.Count == 0 || current.Any(f => f.Mode == "manual")) return;
            var lower = Math.Min(current.Max(f => f.Min ?? 0), current.Min(f => f.Max ?? 100));
            var upper = Math.Max(current.Max(f => f.Min ?? 0), current.Min(f => f.Max ?? 100));
            var mean = current.Where(f => f.Percent.HasValue).Select(f => f.Percent!.Value).DefaultIfEmpty(lower).Average();
            var percent = Math.Round(fanDraft.TryGetValue(draftKey, out var kept) ? kept : mean);
            _ = SetGpuFansAsync(gpuIndex, "manual", Math.Clamp(percent, lower, upper));
        };
        right.Children.Add(autoBtn);
        right.Children.Add(manualBtn);
        right.Children.Add(Ui.PointerHost(slider));
        right.Children.Add(readout);
        right.Children.Add(rpmText);
        Grid.SetColumn(right, 1);
        row.Children.Add(right);
        controlsSync.Add(Update);
        Update();
        return row;
    }

    Control FanReadoutRow(FanInfo fan)
    {
        var id = fan.Id;
        var info = FanInfoBlock(fan);
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        row.Children.Add(info);
        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        var percentText = Ui.T("", 13, FontWeight.SemiBold);
        var rpmText = Ui.T("", 11.5, fg: Ui.MutedBrush);
        rpmText.MinWidth = 62; rpmText.TextAlignment = TextAlignment.Right;
        right.Children.Add(percentText);
        right.Children.Add(rpmText);
        Grid.SetColumn(right, 1);
        row.Children.Add(right);
        controlsSync.Add(() =>
        {
            var live = fansInfo?.Fans.FirstOrDefault(f => f.Id == id); if (live == null) return;
            percentText.Text = live.Percent is { } pct ? $"{Math.Round(pct):0} %" : "";
            rpmText.Text = live.Rpm is { } rpm ? $"{Math.Round(rpm):0} RPM" : "—";
            percentText.IsVisible = live.Percent.HasValue;
            rpmText.IsVisible = store.ShowFanRpm;
        });
        return row;
    }

    Control FanControlRow(FanInfo fan)
    {
        var id = fan.Id;
        var info = FanInfoBlock(fan);
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        row.Children.Add(info);
        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        var readout = Ui.T("", 12.5, FontWeight.SemiBold);
        readout.MinWidth = 40; readout.TextAlignment = TextAlignment.Right;
        var autoBtn = Ui.Btn("Auto", () => { }, false, 11.5);
        var manualBtn = Ui.Btn("Manual", () => { }, false, 11.5);
        autoBtn.Padding = new Thickness(10, 4);
        manualBtn.Padding = new Thickness(10, 4);
        var slider = new ValueSlider { Width = 130, Height = 24, VerticalAlignment = VerticalAlignment.Center };
        var rpmText = Ui.T("", 11.5, fg: Ui.MutedBrush);
        rpmText.MinWidth = 62; rpmText.TextAlignment = TextAlignment.Right;
        FanInfo? Live() => fansInfo?.Fans.FirstOrDefault(f => f.Id == id);
        void Update()
        {
            var live = Live(); if (live == null) return;
            var manual = live.Mode == "manual";
            var lower = Math.Min(live.Min ?? 0, live.Max ?? 100);
            var upper = Math.Max(live.Min ?? 0, live.Max ?? 100);
            var busy = ControlsBusy;
            var value = Math.Clamp(fanDraft.TryGetValue(id, out var draft) ? draft : (live.Percent ?? lower), lower, upper);
            slider.Minimum = lower; slider.Maximum = upper;
            if (Math.Abs(slider.Value - value) > 0.01) slider.Value = value;
            readout.Text = $"{Math.Round(value):0} %";
            SetToggle(autoBtn, !manual); SetToggle(manualBtn, manual);
            autoBtn.IsEnabled = !busy; manualBtn.IsEnabled = !busy;
            slider.IsEnabled = manual && !busy;
            rpmText.Text = live.Rpm is { } rpm ? $"{Math.Round(rpm):0} RPM" : "—";
            rpmText.IsVisible = store.ShowFanRpm;
        }
        slider.ValueChanged = v =>
        {
            var rounded = Math.Round(v / 5) * 5;
            slider.Value = rounded;
            fanDraft[id] = rounded;
            readout.Text = $"{rounded:0} %";
        };
        slider.DragStart = () => { controlDragging = true; };
        slider.DragCancel = () => { fanDraft.Remove(id); controlDragging = false; FlushControlsRender(); RefreshControls(); };
        slider.DragEnd = () =>
        {
            controlDragging = false;
            FlushControlsRender();
            var live = Live(); if (live == null) return;
            var lower = Math.Min(live.Min ?? 0, live.Max ?? 100);
            var upper = Math.Max(live.Min ?? 0, live.Max ?? 100);
            var percent = Math.Round(fanDraft.TryGetValue(id, out var kept) ? kept : (live.Percent ?? lower));
            _ = SetFanAsync(id, "manual", Math.Clamp(percent, lower, upper));
        };
        autoBtn.Click += (_, _) => { if (Live()?.Mode == "manual") _ = SetFanAsync(id, "auto"); };
        manualBtn.Click += (_, _) =>
        {
            var live = Live(); if (live == null || live.Mode == "manual") return;
            var lower = Math.Min(live.Min ?? 0, live.Max ?? 100);
            var upper = Math.Max(live.Min ?? 0, live.Max ?? 100);
            var percent = Math.Round(fanDraft.TryGetValue(id, out var kept) ? kept : (live.Percent ?? lower));
            _ = SetFanAsync(id, "manual", Math.Clamp(percent, lower, upper));
        };
        right.Children.Add(autoBtn);
        right.Children.Add(manualBtn);
        right.Children.Add(Ui.PointerHost(slider));
        right.Children.Add(readout);
        right.Children.Add(rpmText);
        Grid.SetColumn(right, 1);
        row.Children.Add(right);
        controlsSync.Add(Update);
        Update();
        return row;
    }

    Control FanReadOnlyRow(FanInfo fan)
    {
        var id = fan.Id;
        var info = FanInfoBlock(fan);
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        row.Children.Add(info);
        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        right.Children.Add(Ui.T("Read only", 11.5, fg: Ui.MutedBrush));
        var rpmText = Ui.T(fan.Rpm is { } start ? $"{Math.Round(start):0} RPM" : "—", 12.5, fg: Ui.MutedBrush);
        rpmText.MinWidth = 62; rpmText.TextAlignment = TextAlignment.Right;
        right.Children.Add(rpmText);
        Grid.SetColumn(right, 1);
        row.Children.Add(right);
        controlsSync.Add(() =>
        {
            var live = fansInfo?.Fans.FirstOrDefault(f => f.Id == id); if (live == null) return;
            rpmText.Text = live.Rpm is { } rpm ? $"{Math.Round(rpm):0} RPM" : "—";
        });
        return row;
    }
}
