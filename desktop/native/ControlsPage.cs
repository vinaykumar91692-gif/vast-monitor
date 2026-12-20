using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using System.Globalization;
using System.Text.Json.Nodes;

namespace VastMonitor;

// Controls page — GPU power limits and fan control (mirrors the macOS Controls page).
public sealed partial class MainWindow
{
    void BuildControls()
    {
        pageHost.Children.Add(VitalsHostHeader(false));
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
        if (page == "controls") Render();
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
        if (page == "controls") Render();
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
        if (controlsBusy) return;
        controlsError = "";
        int? group = body["gpu"] is JsonValue gv && gv.TryGetValue<double>(out var gd) ? (int)Math.Round(gd) : null;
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
            Render();
            return;
        }
        if (host == null) return;
        controlsBusy = true;
        try
        {
            fansInfo = await host.SetFanAsync(body);
            fanDraft.Remove(draftKey);
        }
        catch (Exception ex) { controlsError = ex.Message; }
        finally { controlsBusy = false; }
        if (page == "controls") Render();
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

    Control FansCard()
    {
        var sp = new StackPanel { Spacing = 10 };
        var head = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        var headLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        headLeft.Children.Add(Ui.T("Fans", 14.5, FontWeight.SemiBold));
        if (controlsBusy) headLeft.Children.Add(Ui.T("Applying…", 11.5, fg: Ui.MutedBrush));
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
            if (!info.Control && info.Reason.Length > 0) sp.Children.Add(Ui.T(info.Reason, 12, fg: Ui.MutedBrush, wrap: true));
            if (controlsError.Length > 0) sp.Children.Add(Ui.T(controlsError, 12, fg: Ui.BadBrush, wrap: true));
        }
        else sp.Children.Add(Ui.T(controlsError.Length > 0 ? controlsError : "Reading host fans…", 12.5,
            fg: controlsError.Length > 0 ? Ui.BadBrush : Ui.MutedBrush, wrap: true));
        return Ui.Box(sp);
    }

    (StackPanel info, string title, string detail) FanInfoBlock(FanInfo fan)
    {
        var info = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
        info.Children.Add(Ui.T(fan.Title, 13, FontWeight.Medium));
        if (fan.Detail.Length > 0) info.Children.Add(Ui.T(fan.Detail, 11.5, fg: Ui.MutedBrush));
        return (info, fan.Title, fan.Detail);
    }

    Control GpuFanGroupRow(int gpuIndex, List<FanInfo> fans, bool control)
    {
        var manual = fans.Any(f => f.Mode == "manual");
        var lower = Math.Min(fans.Max(f => f.Min ?? 0), fans.Min(f => f.Max ?? 100));
        var upper = Math.Max(fans.Max(f => f.Min ?? 0), fans.Min(f => f.Max ?? 100));
        var percents = fans.Where(f => f.Percent.HasValue).Select(f => f.Percent!.Value).ToList();
        var mean = percents.Count > 0 ? percents.Average() : lower;
        var draftKey = $"gpu{gpuIndex}";
        var value = Math.Clamp(fanDraft.TryGetValue(draftKey, out var draft) ? draft : mean, lower, upper);
        var model = fans.Select(f => f.Detail).FirstOrDefault(d => d.Length > 0) ?? "";
        var rpms = fans.Where(f => f.Rpm.HasValue).Select(f => f.Rpm!.Value).ToList();

        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        var title = Ui.T(model.Length > 0 ? $"GPU {gpuIndex} · {model}" : $"GPU {gpuIndex}", 13, FontWeight.Medium);
        title.VerticalAlignment = VerticalAlignment.Center;
        row.Children.Add(title);
        if (!control)
        {
            var plain = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
            plain.Children.Add(Ui.T($"{Math.Round(mean):0} %", 13, FontWeight.SemiBold));
            if (store.ShowFanRpm && rpms.Count > 0)
            {
                var rpmText = Ui.T($"{Math.Round(rpms.Average()):0} RPM", 11.5, fg: Ui.MutedBrush);
                rpmText.MinWidth = 62;
                rpmText.TextAlignment = TextAlignment.Right;
                plain.Children.Add(rpmText);
            }
            Grid.SetColumn(plain, 1);
            row.Children.Add(plain);
            return row;
        }
        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        var autoBtn = Ui.Btn("Auto", () => { }, !manual, 11.5);
        var manualBtn = Ui.Btn("Manual", () => { }, manual, 11.5);
        autoBtn.Padding = new Thickness(10, 4);
        manualBtn.Padding = new Thickness(10, 4);
        var readout = Ui.T($"{Math.Round(value):0} %", 12.5, FontWeight.SemiBold);
        readout.MinWidth = 40;
        readout.TextAlignment = TextAlignment.Right;
        var slider = new ValueSlider
        {
            Minimum = lower, Maximum = upper, Value = value, Width = 130, Height = 24,
            VerticalAlignment = VerticalAlignment.Center, IsEnabled = manual && !controlsBusy
        };
        slider.ValueChanged = v =>
        {
            var rounded = Math.Round(v / 5) * 5;
            slider.Value = rounded;
            fanDraft[draftKey] = rounded;
            readout.Text = $"{rounded:0} %";
        };
        slider.DragStart = () => { controlDragging = true; };
        slider.DragEnd = () =>
        {
            controlDragging = false;
            var percent = Math.Round(fanDraft.TryGetValue(draftKey, out var kept) ? kept : mean);
            _ = SetGpuFansAsync(gpuIndex, "manual", Math.Clamp(percent, lower, upper));
        };
        autoBtn.Click += (_, _) => { if (manual) _ = SetGpuFansAsync(gpuIndex, "auto"); };
        manualBtn.Click += (_, _) =>
        {
            if (manual) return;
            var percent = Math.Round(fanDraft.TryGetValue(draftKey, out var kept) ? kept : mean);
            _ = SetGpuFansAsync(gpuIndex, "manual", Math.Clamp(percent, lower, upper));
        };
        right.Children.Add(autoBtn);
        right.Children.Add(manualBtn);
        right.Children.Add(Ui.PointerHost(slider));
        right.Children.Add(readout);
        if (store.ShowFanRpm && rpms.Count > 0)
        {
            var rpmText = Ui.T($"{Math.Round(rpms.Average()):0} RPM", 11.5, fg: Ui.MutedBrush);
            rpmText.MinWidth = 62;
            rpmText.TextAlignment = TextAlignment.Right;
            right.Children.Add(rpmText);
        }
        Grid.SetColumn(right, 1);
        row.Children.Add(right);
        return row;
    }

    Control FanReadoutRow(FanInfo fan)
    {
        var (info, _, _) = FanInfoBlock(fan);
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        row.Children.Add(info);
        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        if (fan.Percent is { } pct) right.Children.Add(Ui.T($"{Math.Round(pct):0} %", 13, FontWeight.SemiBold));
        if (store.ShowFanRpm && fan.Rpm is { } rpm)
        {
            var text = Ui.T($"{Math.Round(rpm):0} RPM", 11.5, fg: Ui.MutedBrush);
            text.MinWidth = 62;
            text.TextAlignment = TextAlignment.Right;
            right.Children.Add(text);
        }
        Grid.SetColumn(right, 1);
        row.Children.Add(right);
        return row;
    }

    Control FanControlRow(FanInfo fan)
    {
        var manual = fan.Mode == "manual";
        var lower = Math.Min(fan.Min ?? 0, fan.Max ?? 100);
        var upper = Math.Max(fan.Min ?? 0, fan.Max ?? 100);
        var value = Math.Clamp(fanDraft.TryGetValue(fan.Id, out var draft) ? draft : (fan.Percent ?? lower), lower, upper);
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        var info = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
        info.Children.Add(Ui.T(fan.Title, 13, FontWeight.Medium));
        if (fan.Detail.Length > 0) info.Children.Add(Ui.T(fan.Detail, 11.5, fg: Ui.MutedBrush));
        row.Children.Add(info);
        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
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
            _ = SetFanAsync(fan.Id, "manual", Math.Clamp(percent, lower, upper));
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
        if (store.ShowFanRpm && fan.Rpm is { } rpm)
        {
            var text = Ui.T($"{Math.Round(rpm):0} RPM", 11.5, fg: Ui.MutedBrush);
            text.MinWidth = 62;
            text.TextAlignment = TextAlignment.Right;
            right.Children.Add(text);
        }
        Grid.SetColumn(right, 1);
        row.Children.Add(right);
        return row;
    }

    Control FanReadOnlyRow(FanInfo fan)
    {
        var (info, _, _) = FanInfoBlock(fan);
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        row.Children.Add(info);
        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        right.Children.Add(Ui.T("Read only", 11.5, fg: Ui.MutedBrush));
        if (fan.Rpm is { } rpm)
        {
            var text = Ui.T($"{Math.Round(rpm):0} RPM", 12.5, fg: Ui.MutedBrush);
            text.MinWidth = 62;
            text.TextAlignment = TextAlignment.Right;
            right.Children.Add(text);
        }
        Grid.SetColumn(right, 1);
        row.Children.Add(right);
        return row;
    }
}
