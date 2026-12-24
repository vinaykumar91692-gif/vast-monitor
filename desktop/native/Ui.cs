using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using System.Globalization;

namespace VastMonitor;

public static class Ui
{
    // Shared GPU readings table metrics, matching the macOS table's column widths and gaps.
    public const double GpuColumnSpacing = 20;
    public const double GpuRowSpacing = 10;
    public static readonly double[] GpuColumnWidths = { 220, 88, 116, 92, 76, 96, 60, 72 };
    public static readonly string[] GpuHeaders = { "Device", "Utilization", "VRAM", "Temperature", "Hotspot", "Memory temp", "Delta", "Power" };

    // Fill spare space without clipping device names when the viewport is narrow.
    public static ColumnDefinitions GpuTableColumns() => new ColumnDefinitions("*,Auto,Auto,Auto,Auto,Auto,Auto,Auto");

    // One row per GPU, with a divider before each row and fixed numeric column widths so
    // readings stay clearly separated on Overview and Vitals at both wide and narrow widths.
    public static Grid GpuTable(ColumnDefinitions columns, IReadOnlyList<string> headers, IReadOnlyList<string[]> rows, double headerSize = 12, double valueSize = 12)
    {
        var grid = new Grid { ColumnDefinitions = columns, MinWidth = 800 };
        var rowCount = 1 + rows.Count * 2;
        var rowDefs = new string[rowCount];
        rowDefs[0] = "Auto";
        for (var i = 1; i < rowCount; i++) rowDefs[i] = "Auto";
        grid.RowDefinitions = new RowDefinitions(string.Join(",", rowDefs));

        static TextBlock Cell(string text, double size, FontWeight? weight, double minWidth, double gap, double top, double bottom, bool right)
        {
            var tb = T(text, size, weight);
            tb.MinWidth = minWidth;
            tb.MinHeight = 20;
            tb.Margin = new Thickness(0, top, gap, bottom);
            tb.HorizontalAlignment = HorizontalAlignment.Stretch;
            if (right) tb.TextAlignment = TextAlignment.Right;
            return tb;
        }

        for (var i = 0; i < headers.Count; i++)
        {
            var tb = Cell(headers[i], headerSize, null, GpuColumnWidths[i], i == headers.Count - 1 ? 0 : GpuColumnSpacing, 0, GpuRowSpacing / 2, i > 0);
            tb.MinHeight = 18;
            tb.Foreground = MutedBrush;
            if (headers[i] == "Delta") ToolTip.SetTip(tb, "GPU hotspot minus core temperature");
            Grid.SetColumn(tb, i);
            Grid.SetRow(tb, 0);
            grid.Children.Add(tb);
        }

        var row = 1;
        foreach (var vals in rows)
        {
            var divider = new Border
            {
                Height = 1,
                Background = LineBrush,
                Margin = new Thickness(0, GpuRowSpacing / 2, 0, GpuRowSpacing / 2)
            };
            Grid.SetColumn(divider, 0);
            Grid.SetColumnSpan(divider, headers.Count);
            Grid.SetRow(divider, row++);
            grid.Children.Add(divider);

            for (var i = 0; i < vals.Length; i++)
            {
                var last = row == rowCount - 1;
                var tb = Cell(vals[i], valueSize, i == 0 ? FontWeight.Medium : null,
                    GpuColumnWidths[i], i == vals.Length - 1 ? 0 : GpuColumnSpacing, GpuRowSpacing / 2, last ? 0 : GpuRowSpacing / 2, i > 0);
                Grid.SetColumn(tb, i);
                Grid.SetRow(tb, row);
                grid.Children.Add(tb);
            }
            row++;
        }
        return grid;
    }

    public static ScrollViewer GpuTableScroll(Grid grid)
    {
        var scroll = new ScrollViewer
        {
            Content = grid,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled
        };
        void UpdateWidth() => grid.MinWidth = Math.Max(800, scroll.Viewport.Width);
        scroll.PropertyChanged += (_, e) => { if (e.Property == ScrollViewer.ViewportProperty) UpdateWidth(); };
        return scroll;
    }

    public static bool Light { get; private set; }
    public static Color BgColor { get; private set; }
    public static Color PanelColor { get; private set; }
    public static Color ControlColor { get; private set; }
    public static Color InkColor { get; private set; }
    public static Color MutedColor { get; private set; }
    public static Color LineColor { get; private set; }
    public static Color GoodColor { get; private set; }
    public static Color BadColor { get; private set; }
    public static Color GoodTint { get; private set; }
    public static Color AccentColor { get; private set; }

    public static IBrush BgBrush { get; private set; } = Brushes.Black;
    public static IBrush PanelBrush { get; private set; } = Brushes.Black;
    public static IBrush ControlBrush { get; private set; } = Brushes.Black;
    public static IBrush InkBrush { get; private set; } = Brushes.White;
    public static IBrush MutedBrush { get; private set; } = Brushes.Gray;
    public static IBrush LineBrush { get; private set; } = Brushes.DimGray;
    public static IBrush GoodBrush { get; private set; } = Brushes.ForestGreen;
    public static IBrush BadBrush { get; private set; } = Brushes.OrangeRed;
    public static IBrush AccentBrush { get; private set; } = Brushes.White;
    public static IBrush WindowBrush { get; private set; } = Brushes.Black;
    public static IBrush GlassLineBrush { get; private set; } = Brushes.Transparent;

    // Chart palette (same hues as the macOS Vitals page).
    public static readonly Color CpuColor = Color.Parse("#64A8F5");
    public static readonly Color MemoryColor = Color.Parse("#4FB594");
    public static readonly Color GpuColor = Color.Parse("#A891F5");
    public static readonly Color DiskColor = Color.Parse("#59ADB8");
    public static readonly Color DockerColor = Color.Parse("#F2995F");
    public static readonly Color FanColor = Color.Parse("#8AADC9");
    public static readonly Color[] GpuColors = { Color.Parse("#A891F5"), Color.Parse("#64A8F5"), Color.Parse("#4FB594"), Color.Parse("#F2995F"), Color.Parse("#E884B4"), Color.Parse("#3FBFC4"), Color.Parse("#E3C04D"), Color.Parse("#7C86E8") };

    static readonly SolidColorBrush BgSolid = new(Colors.Black);
    static readonly SolidColorBrush PanelSolid = new(Colors.Black);
    static readonly LinearGradientBrush PanelGradient = new()
    {
        StartPoint = new RelativePoint(0, 0, RelativeUnit.Relative), EndPoint = new RelativePoint(0, 1, RelativeUnit.Relative),
        GradientStops = { new GradientStop(Colors.Transparent, 0), new GradientStop(Colors.Transparent, 1) }
    };
    static readonly SolidColorBrush ControlSolid = new(Colors.Black);

    public static readonly FontFamily Font = new("Segoe UI, SF Pro Text, Helvetica Neue, Arial");

    static Ui() { ApplyTheme(false); }

    /// <summary>Applies the light/dark switch and the selected theme palette. Rebuild the UI afterwards.</summary>
    public static void ApplyTheme(bool light, ThemeDef? theme = null, double glassTransparency = 0)
    {
        Light = light;
        theme ??= ThemeCatalog.Named("graphite");
        var graphite = theme.Id == "graphite";
        BgColor = graphite ? Color.Parse(light ? "#E6E6E4" : "#000000") : theme.Background(light);
        PanelColor = graphite ? Color.Parse(light ? "#F3F4F2" : "#161714") : theme.Panel(light);
        ControlColor = graphite ? Color.Parse(light ? "#E5E6E1" : "#1F201C")
            : Mix(PanelColor, light ? Colors.Black : Colors.White, light ? 0.05 : 0.08);
        InkColor = Color.Parse(light ? "#161714" : "#DFE0DD");
        MutedColor = graphite ? Color.Parse(light ? "#6C6E67" : "#969891") : Mix(PanelColor, InkColor, 0.56);
        LineColor = graphite ? Color.Parse(light ? "#D5D6D0" : "#2A2B27")
            : Mix(PanelColor, light ? Colors.Black : Colors.White, light ? 0.13 : 0.14);
        AccentColor = theme.Accent(light);
        GoodColor = Color.Parse(light ? "#2F8A5C" : "#7CC79E");
        BadColor = Color.Parse(light ? "#B4532A" : "#EF9F6C");
        GoodTint = light ? Color.FromArgb(0x30, 0x2F, 0x8A, 0x5C) : Color.FromArgb(0x26, 0x7C, 0xC7, 0x9E);
        BgSolid.Color = BgColor;
        BgBrush = BgSolid;
        // Theme fill strength is the readable baseline; the Glass transparency slider moves from it
        // toward nearly clear at 100% (floor 12% so panels still read as glass).
        var transparency = Math.Clamp(glassTransparency, 0, 100) / 100.0;
        var baseline = theme.GlassStrength(light);
        const double floor = 0.12;
        var p = Math.Clamp(baseline - transparency * Math.Max(0, baseline - floor), floor, 1.0);
        // At high transparency a reader scrim (black in dark, white in light) is merged under the panel
        // tint so text stays readable over bright wallpapers while the wallpaper still shows through.
        var scrim = graphite ? 0.0 : Math.Min(0.6, transparency * (light ? 0.45 : 0.55));
        var scrimColor = light ? Colors.White : Colors.Black;
        var total = 1 - (1 - p) * (1 - scrim);
        var fillWeight = total > 1e-6 ? p / total : 1.0;
        var panelFill = scrim > 0.0001 ? Mix(scrimColor, PanelColor, fillWeight) : PanelColor;
        var opacity = total;
        var panelAlpha = graphite ? (byte)255 : (byte)Math.Clamp(Math.Round(255 * total), 24, 255);
        var topFill = Mix(scrimColor, Mix(PanelColor, Colors.White, light ? 0.22 : 0.12), fillWeight);
        var top = WithAlpha(scrim > 0.0001 ? topFill : Mix(PanelColor, Colors.White, light ? 0.22 : 0.12), (byte)Math.Min(255, panelAlpha + 0x12));
        var bottom = WithAlpha(panelFill, panelAlpha);
        if (graphite)
        {
            PanelSolid.Color = PanelColor;
            PanelBrush = PanelSolid;
            ControlSolid.Color = ControlColor;
        }
        else
        {
            PanelGradient.GradientStops[0].Color = top;
            PanelGradient.GradientStops[1].Color = bottom;
            PanelBrush = PanelGradient;
            var controlAlpha = (byte)Math.Clamp(Math.Round(255 * Math.Min(1.0, opacity + 0.28)), 56, 255);
            ControlSolid.Color = WithAlpha(ControlColor, controlAlpha);
        }
        ControlBrush = ControlSolid;
        InkBrush = new SolidColorBrush(InkColor);
        MutedBrush = new SolidColorBrush(MutedColor);
        LineBrush = new SolidColorBrush(LineColor);
        GoodBrush = new SolidColorBrush(GoodColor);
        BadBrush = new SolidColorBrush(BadColor);
        AccentBrush = new SolidColorBrush(AccentColor);
        WindowBrush = !graphite && theme.BackgroundArt(light) is { } wallpaper
            ? new ImageBrush { Source = wallpaper, Stretch = Stretch.UniformToFill }
            : BgBrush;
        GlassLineBrush = new SolidColorBrush(Color.FromArgb(light ? (byte)0x9A : (byte)0x36, 255, 255, 255));
    }

    public static Color Alpha(Color c, double a) => Color.FromArgb((byte)Math.Clamp(Math.Round(255 * a), 0, 255), c.R, c.G, c.B);

    /// <summary>Stroke icon (24×24 Feather-style path) scaled to <paramref name="size"/>.</summary>
    public static Control Icon(string data, double size = 14, IBrush? fg = null, double thickness = 2.2)
    {
        var path = new Avalonia.Controls.Shapes.Path
        {
            Data = Geometry.Parse(data), Stroke = fg ?? InkBrush, StrokeThickness = thickness,
            StrokeLineCap = PenLineCap.Round, StrokeJoin = PenLineJoin.Round, Fill = null
        };
        return new Viewbox { Width = size, Height = size, Stretch = Stretch.Uniform, Child = path, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };
    }

    public static void Recolor(Control icon, IBrush brush)
    {
        if (icon is Viewbox { Child: Avalonia.Controls.Shapes.Path p }) p.Stroke = brush;
    }

    static Color WithAlpha(Color c, byte alpha) => Color.FromArgb(alpha, c.R, c.G, c.B);

    static Color Mix(Color a, Color b, double t)
    {
        t = Math.Clamp(t, 0, 1);
        return Color.FromArgb(255,
            (byte)Math.Round(a.R + (b.R - a.R) * t),
            (byte)Math.Round(a.G + (b.G - a.G) * t),
            (byte)Math.Round(a.B + (b.B - a.B) * t));
    }

    public static TextBlock T(string text, double size = 14, FontWeight? weight = null, IBrush? fg = null, bool wrap = false)
        => new()
        {
            Text = text,
            FontSize = size,
            FontWeight = weight ?? FontWeight.Normal,
            Foreground = fg ?? InkBrush,
            FontFamily = Font,
            TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap,
            TextTrimming = wrap ? TextTrimming.None : TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center
        };

    public static Border Box(Control child, double pad = 19)
        => new()
        {
            Background = PanelBrush, CornerRadius = new CornerRadius(20), Padding = new Thickness(pad), Child = child,
            BorderBrush = new SolidColorBrush(Color.FromArgb(Light ? (byte)0x99 : (byte)0x2E, 255, 255, 255)),
            BorderThickness = new Thickness(1)
        };

    public static Button Btn(string text, Action click, bool primary = false, double fontSize = 12)
    {
        var b = new Button
        {
            Content = text,
            FontSize = fontSize,
            FontFamily = Font,
            FontWeight = FontWeight.Medium,
            Background = primary ? AccentBrush : ControlBrush,
            Foreground = primary ? BgBrush : InkBrush,
            Padding = new Thickness(12, 5),
            CornerRadius = new CornerRadius(8),
            BorderThickness = new Thickness(0),
            Focusable = false,
            VerticalAlignment = VerticalAlignment.Center
        };
        b.Click += (_, _) => click();
        return b;
    }

    public static Control Chip(string text, bool good = false)
    {
        var bg = good ? new SolidColorBrush(GoodTint) : ControlBrush;
        return new Border
        {
            CornerRadius = new CornerRadius(99), Padding = new Thickness(8, 2), Background = bg,
            Child = T(text, 11.5, FontWeight.Medium, good ? GoodBrush : InkBrush)
        };
    }

    public static Control Divider() => new Border { Height = 1, Background = LineBrush, Margin = new Thickness(0, 4) };

    /// <summary>Wraps a custom-drawn control in a transparent hit surface and forwards pointer position to it.</summary>
    public static Control PointerHost(Control inner)
    {
        var host = new Border { Background = Brushes.Transparent, Child = inner };
        if (inner is BarChart bc)
        {
            host.PointerEntered += (_, e) => bc.HoverAt(e.GetPosition(bc).X);
            host.PointerMoved += (_, e) => bc.HoverAt(e.GetPosition(bc).X);
            host.PointerExited += (_, _) => bc.HoverEnd();
        }
        else if (inner is VitalsChart vc)
        {
            host.PointerEntered += (_, e) => vc.HoverAt(e.GetPosition(vc).X);
            host.PointerMoved += (_, e) => vc.HoverAt(e.GetPosition(vc).X);
            host.PointerExited += (_, _) => vc.HoverEnd();
        }
        else if (inner is ValueSlider vs)
        {
            IPointer? dragPointer = null;
            host.PointerPressed += (_, e) =>
            {
                if (!vs.IsEffectivelyEnabled || dragPointer != null || !e.GetCurrentPoint(host).Properties.IsLeftButtonPressed) return;
                dragPointer = e.Pointer;
                e.Pointer.Capture(host); vs.DragStart?.Invoke(); vs.DragAt(e.GetPosition(vs).X);
            };
            host.PointerMoved += (_, e) => { if (e.Pointer == dragPointer && vs.IsEffectivelyEnabled) vs.DragAt(e.GetPosition(vs).X); };
            host.PointerReleased += (_, e) =>
            {
                if (e.Pointer != dragPointer) return;
                dragPointer = null;
                e.Pointer.Capture(null);
                if (vs.IsEffectivelyEnabled) vs.DragEnd?.Invoke(); else vs.DragCancel?.Invoke();
            };
            host.PointerCaptureLost += (_, _) =>
            {
                if (dragPointer == null) return;
                dragPointer = null;
                vs.DragCancel?.Invoke();
            };
        }
        return host;
    }

    public static string Pct(double? v) => v == null ? "—" : string.Create(CultureInfo.InvariantCulture, $"{v.Value:0}%");
    public static string Temp(double? v) => v == null ? "—" : string.Create(CultureInfo.InvariantCulture, $"{v.Value:0} °C");
    public static string Temp1(double? v) => v == null ? "—" : string.Create(CultureInfo.InvariantCulture, $"{v.Value:0.0} °C");
    public static string Watts(double? v) => v == null ? "—" : string.Create(CultureInfo.InvariantCulture, $"{v.Value:0} W");
    public static string Num(double? v, int digits = 1, string suffix = "") => v == null ? "—" : v.Value.ToString("F" + Math.Max(0, digits), CultureInfo.InvariantCulture) + suffix;
    public static string Rate(double? mbPerSec) => mbPerSec == null ? "—" : (Math.Abs(mbPerSec.Value) >= 1 ? string.Create(CultureInfo.InvariantCulture, $"{mbPerSec.Value:0.0} MB/s") : string.Create(CultureInfo.InvariantCulture, $"{mbPerSec.Value * 1000:0} KB/s"));
    public static string Bytes(double? bytesPerSec)
    {
        if (bytesPerSec == null) return "—";
        var v = bytesPerSec.Value;
        if (Math.Abs(v) >= 1_000_000) return string.Create(CultureInfo.InvariantCulture, $"{v / 1_000_000:0.0} MB/s");
        if (Math.Abs(v) >= 1_000) return string.Create(CultureInfo.InvariantCulture, $"{v / 1_000:0} KB/s");
        return string.Create(CultureInfo.InvariantCulture, $"{v:0} B/s");
    }

    public static string DateUtc(long unix) => DateTimeOffset.FromUnixTimeSeconds(unix).UtcDateTime.ToString("d MMM yyyy", CultureInfo.InvariantCulture);
    public static string DayLabel(int epochDay) => DateTimeOffset.FromUnixTimeSeconds((long)epochDay * 86400).UtcDateTime.ToString("d MMM", CultureInfo.InvariantCulture);
    public static string DayFull(int epochDay) => DateTimeOffset.FromUnixTimeSeconds((long)epochDay * 86400).UtcDateTime.ToString("d MMM yyyy", CultureInfo.InvariantCulture);
    public static string Stamp(double unix) => DateTimeOffset.FromUnixTimeSeconds((long)unix).UtcDateTime.ToString("d MMM yyyy, HH:mm 'UTC'", CultureInfo.InvariantCulture);
}

/// <summary>Feather-style 24×24 stroke icon paths used in the header, tabs and section titles.</summary>
public static class Ico
{
    public const string Grid = "M3 3h7v7H3zM14 3h7v7h-7zM14 14h7v7h-7zM3 14h7v7H3z";
    public const string Monitor = "M2 4h20v13H2zM8 21h8M12 17v4";
    public const string Pulse = "M2 12h4l3-8 5 16 3-8h5";
    public const string Bars = "M5 20V10M12 20V4M19 20v-7";
    public const string Bell = "M6 8a6 6 0 0 1 12 0c0 7 3 8 3 8H3s3-1 3-8M10.3 21a2 2 0 0 0 3.4 0";
    public const string Gear = "M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6zM19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4 0v-.09a1.65 1.65 0 0 0-1-1.51 1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09a1.65 1.65 0 0 0 1.51-1 1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33h.08a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51h.08a1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82v.08a1.65 1.65 0 0 0 1.51 1H21a2 2 0 1 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z";
    public const string Sun = "M12 17a5 5 0 1 0 0-10 5 5 0 0 0 0 10zM12 1v2M12 21v2M4.22 4.22l1.42 1.42M18.36 18.36l1.42 1.42M1 12h2M21 12h2M4.22 19.78l1.42-1.42M18.36 5.64l1.42-1.42";
    public const string Moon = "M21 12.79A9 9 0 1 1 11.21 3 7 7 0 0 0 21 12.79z";
    public const string Refresh = "M23 4v6h-6M1 20v-6h6M3.51 9a9 9 0 0 1 14.85-3.36L23 10M1 14l4.64 4.36A9 9 0 0 0 20.49 15";
    public const string Server = "M3 4h18v6H3zM3 14h18v6H3zM7 7h.01M7 17h.01";
    public const string Cpu = "M6 6h12v12H6zM9 1v3M15 1v3M9 20v3M15 20v3M20 9h3M20 14h3M1 9h3M1 14h3";
    public const string Memory = "M4 6h16v12H4zM8 10h8v4H8zM7 3v3M12 3v3M17 3v3M7 18v3M12 18v3M17 18v3";
    public const string Gpu = "M2 7h20v10H2zM6 10.5h5v3H6zM15 10.5h3v3h-3zM6 17v3M18 17v3";
    public const string Bolt = "M13 2L4 14h6l-1 8 9-12h-6z";
    public const string Disk = "M4 5h16v14H4zM4 15h16M8 17.5h.01M11 17.5h.01";
    public const string Network = "M9 3h6v4H9zM3 17h6v4H3zM15 17h6v4h-6zM12 7v4M6 17v-3h12v3M12 14v-3";
    public const string Box = "M21 16V8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73l7 4a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16zM3.27 6.96L12 12.01l8.73-5.05M12 22.08V12";
    public const string Thermo = "M14 14.76V3.5a2.5 2.5 0 0 0-5 0v11.26a4.5 4.5 0 1 0 5 0z";
    public const string Trend = "M23 6l-9.5 9.5-5-5L1 18M17 6h6v6";
    public const string Ellipsis = "M5 12h.01M12 12h.01M19 12h.01";
    public const string Swap = "M17 1l4 4-4 4M21 5H3M7 23l-4-4 4-4M3 19h18";
    public const string Fan = "M12 12c0-3 1.5-6 4.5-6 1.7 0 3 1.3 3 3 0 3-3 3-7.5 3zM12 12c3 0 6 1.5 6 4.5 0 1.7-1.3 3-3 3-3 0-3-3-3-7.5zM12 12c0 3-1.5 6-4.5 6-1.7 0-3-1.3-3-3 0-3 3-3 7.5-3zM12 12c-3 0-6-1.5-6-4.5C6 5.8 7.3 4.5 9 4.5c3 0 3 3 3 7.5z";
    public const string Sliders = "M4 21v-7M4 10V3M12 21v-9M12 8V3M20 21v-5M20 12V3M1 14h6M9 8h6M17 16h6";
}

/// <summary>Daily earnings bars — fat rounded bars, light fill, last bar emphasised, hover readout.</summary>
public sealed class BarChart : Control
{
    public double[] Values { get; set; } = Array.Empty<double>();
    public string[] Labels { get; set; } = Array.Empty<string>();
    public Func<double, string> Format { get; set; } = v => v.ToString("0", CultureInfo.InvariantCulture);
    public int LabelStep { get; set; } = 1;
    public Action<int?>? OnHover;

    // Bars grow from the baseline on first appearance (ease-out, like the macOS chart).
    double progress = 1;
    long growStart;
    DispatcherTimer? growTimer;
    const double GrowMs = 550;
    int hover = -1;
    double layoutLeft, layoutSlot, layoutTop, layoutPh;
    int layoutN;

    public void Grow()
    {
        if (!Anim.Enabled) { progress = 1; InvalidateVisual(); return; }
        progress = 0;
        growStart = Environment.TickCount64;
        growTimer ??= CreateGrowTimer();
        growTimer.Start();
        InvalidateVisual();
    }

    DispatcherTimer CreateGrowTimer()
    {
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(15) };
        timer.Tick += (_, _) =>
        {
            var t = Math.Clamp((Environment.TickCount64 - growStart) / GrowMs, 0, 1);
            progress = 1 - Math.Pow(1 - t, 3);
            if (t >= 1) timer.Stop();
            InvalidateVisual();
        };
        return timer;
    }

    public void HoverAt(double x)
    {
        var i = layoutN > 0 && layoutSlot > 0 ? (int)Math.Floor((x - layoutLeft) / layoutSlot) : -1;
        if (i < 0 || i >= layoutN) i = -1;
        if (i == hover) return;
        hover = i;
        OnHover?.Invoke(hover < 0 ? null : hover);
        InvalidateVisual();
    }

    public void HoverEnd()
    {
        if (hover == -1) return;
        hover = -1;
        OnHover?.Invoke(null);
        InvalidateVisual();
    }

    public override void Render(DrawingContext context)
    {
        var w = Bounds.Width; var h = Bounds.Height;
        if (w < 80 || h < 60) return;
        double left = 62, top = 8, bottom = 24, right = 4;
        var pw = w - left - right; var ph = h - top - bottom;
        if (pw <= 10 || ph <= 10) return;
        var n = Values.Length;
        double max = 0.0001;
        foreach (var v in Values) if (v > max) max = v;
        var power = Math.Pow(10, Math.Floor(Math.Log10(max / 4)));
        var unit = power;
        foreach (var c in new[] { 1.0, 2, 2.5, 5, 10 }) { if (c * power >= max / 4) { unit = c * power; break; } }
        var step = Math.Ceiling(max / 4 / unit) * unit;
        var topValue = step * 4;
        var linePen = new Pen(Ui.LineBrush, 1);
        var tf = new Typeface(Ui.Font, FontStyle.Normal, FontWeight.Normal);
        for (var i = 0; i <= 4; i++)
        {
            var y = top + ph * (1 - i / 4.0);
            context.DrawLine(linePen, new Point(left, y), new Point(w - right, y));
            var ft = new FormattedText(Format(i * step), CultureInfo.InvariantCulture, FlowDirection.LeftToRight, tf, 11, Ui.MutedBrush);
            context.DrawText(ft, new Point(left - 8 - ft.Width, y - ft.Height / 2));
        }
        layoutLeft = left; layoutPh = ph; layoutTop = top; layoutN = n;
        layoutSlot = n > 0 ? pw / n : 0;
        if (n == 0) return;
        var slot = layoutSlot;
        var barW = Math.Min(slot * 0.68, 50);
        for (var i = 0; i < n; i++)
        {
            var bh = Math.Max(0, Values[i]) / topValue * ph * progress;
            var x = left + slot * i + (slot - barW) / 2;
            var rect = new Rect(x, top + ph - bh, barW, bh);
            var strong = i == hover || (hover < 0 && i == n - 1);
            context.DrawRectangle(strong ? Ui.AccentBrush : new SolidColorBrush(Ui.AccentColor, 0.62), null, rect, 4, 4);
            if (Labels.Length > i && i % LabelStep == 0)
            {
                var ft = new FormattedText(Labels[i], CultureInfo.InvariantCulture, FlowDirection.LeftToRight, tf, 11, Ui.MutedBrush);
                context.DrawText(ft, new Point(left + slot * i + (slot - ft.Width) / 2, top + ph + 8));
            }
        }
        if (hover >= 0 && hover < n)
        {
            var cx = left + slot * hover + slot / 2;
            var dash = new Pen(Ui.MutedBrush, 1) { DashStyle = new DashStyle(new double[] { 3, 3 }, 0) };
            context.DrawLine(dash, new Point(cx, top), new Point(cx, top + ph));
        }
    }

    public void Set(double[] values, string[] labels, int labelStep = 1)
    {
        Values = values; Labels = labels; LabelStep = labelStep; hover = -1; InvalidateVisual();
    }
}

/// <summary>Sparkline-style history plot with gridline labels, soft fill and a marker on the latest point (kept for compatibility).</summary>
public sealed class LineChart : Control
{
    public double?[] Values { get; set; } = Array.Empty<double?>();
    public double? FixedMin { get; set; }
    public double? FixedMax { get; set; }
    public Func<double, string> Format { get; set; } = v => v.ToString("0", CultureInfo.InvariantCulture);

    public override void Render(DrawingContext context)
    {
        var w = Bounds.Width; var h = Bounds.Height;
        if (w < 70 || h < 50) return;
        double left = 44, top = 6, bottom = 6, right = 6;
        var pw = w - left - right; var ph = h - top - bottom;
        if (pw <= 10 || ph <= 10) return;
        var tf = new Typeface(Ui.Font, FontStyle.Normal, FontWeight.Normal);

        double? lo = null, hi = null;
        foreach (var v in Values) if (v is { } x) { if (lo == null || x < lo) lo = x; if (hi == null || x > hi) hi = x; }
        double min, max;
        if (lo == null) { min = 0; max = 1; }
        else
        {
            min = FixedMin ?? lo.Value;
            max = FixedMax ?? hi!.Value;
            if (FixedMin == null && FixedMax == null)
            {
                var pad = (max - min) * 0.18 + 0.5;
                min -= pad; max += pad;
            }
            else if (FixedMax == null) max = hi!.Value + (max - min) * 0.15 + 0.5;
            if (max - min < 1e-6) max = min + 1;
        }
        if (max < min) max = min + 1;

        var gridPen = new Pen(Ui.LineBrush, 1);
        for (var i = 0; i <= 3; i++)
        {
            var y = top + ph * (1 - i / 3.0);
            context.DrawLine(gridPen, new Point(left, y), new Point(w - right, y));
            var label = Format(min + (max - min) * i / 3.0);
            var ft = new FormattedText(label, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, tf, 10, Ui.MutedBrush);
            context.DrawText(ft, new Point(left - 6 - ft.Width, y - ft.Height / 2));
        }

        var n = Values.Length;
        if (n < 2) return;
        var segments = new List<List<Point>>();
        List<Point>? current = null;
        for (var i = 0; i < n; i++)
        {
            var v = Values[i];
            if (v == null) { current = null; continue; }
            if (current == null) { current = new List<Point>(); segments.Add(current); }
            var x = left + pw * i / (n - 1);
            var y = top + ph * (1 - (Math.Clamp(v.Value, min, max) - min) / (max - min));
            current.Add(new Point(x, y));
        }
        if (segments.Count == 0) return;

        if (segments.Count == 1 && segments[0].Count >= 2)
        {
            var pts = segments[0];
            var geo = new StreamGeometry();
            using (var g = geo.Open())
            {
                g.BeginFigure(new Point(pts[0].X, top + ph), true);
                foreach (var p in pts) g.LineTo(p);
                g.LineTo(new Point(pts[^1].X, top + ph));
                g.EndFigure(true);
            }
            context.DrawGeometry(new SolidColorBrush(Ui.InkColor, Ui.Light ? 0.10 : 0.14), null, geo);
        }
        var pen = new Pen(Ui.AccentBrush, 1.8);
        foreach (var pts in segments)
            for (var i = 1; i < pts.Count; i++) context.DrawLine(pen, pts[i - 1], pts[i]);
        var last = segments[^1][^1];
        context.DrawEllipse(Ui.AccentBrush, null, last, 3, 3);
    }
}

/// <summary>Vitals time-series chart: multi-series lines, soft fill for single series, y-grid labels, time x-axis and a hover tooltip (macOS VitalsChart parity).</summary>
public sealed class VitalsChart : Control
{
    public sealed class LineSeries
    {
        public string Name = "";
        public Color Color;
        public double?[] Values = Array.Empty<double?>();
    }

    public List<LineSeries> Series { get; set; } = new();
    public DateTime[] Times { get; set; } = Array.Empty<DateTime>();
    public Func<double, string> Format { get; set; } = v => v.ToString("0", CultureInfo.InvariantCulture);
    public Func<double, string>? AxisFormat { get; set; }
    public double? FixedMin { get; set; }
    public double? FixedMax { get; set; }
    public bool LiveTime { get; set; }
    public bool Percent { get; set; }
    public Action<int?>? OnHover;

    int hover = -1;
    double plotLeft, plotW, plotTop, plotH;
    int count;
    double yMin, yMax;

    public void HoverAt(double x)
    {
        var i = count > 1 && plotW > 0 ? (int)Math.Round((x - plotLeft) / plotW * (count - 1)) : -1;
        if (i < 0 || i >= count) i = -1;
        if (i == hover) return;
        hover = i;
        OnHover?.Invoke(hover < 0 ? null : hover);
        InvalidateVisual();
    }

    public void HoverEnd()
    {
        if (hover == -1) return;
        hover = -1;
        OnHover?.Invoke(null);
        InvalidateVisual();
    }

    public override void Render(DrawingContext context)
    {
        var w = Bounds.Width; var h = Bounds.Height;
        if (w < 80 || h < 60) return;
        count = Times.Length;
        double left = 40, top = 8, bottom = 20, right = 8;
        plotLeft = left; plotW = w - left - right; plotTop = top; plotH = h - top - bottom;
        if (plotW <= 10 || plotH <= 10 || count == 0) return;
        var tf = new Typeface(Ui.Font, FontStyle.Normal, FontWeight.Normal);

        double? lo = null, hi = null;
        foreach (var ser in Series)
            foreach (var v in ser.Values)
                if (v is { } x && !double.IsNaN(x)) { if (lo == null || x < lo) lo = x; if (hi == null || x > hi) hi = x; }
        double min, max;
        if (lo == null) { min = 0; max = 1; }
        else
        {
            min = FixedMin ?? (lo.Value < 0 ? Math.Floor(lo.Value / 10) * 10 : 0);
            max = FixedMax ?? 0;
            if (FixedMax == null)
            {
                var peak = Math.Max(hi!.Value, Percent ? 100 : 1);
                if (Percent && peak >= 100) max = 100;
                else
                {
                    var mag = Math.Pow(10, Math.Floor(Math.Log10(peak)));
                    var stp = mag / 2;
                    max = Math.Ceiling(peak / stp) * stp;
                }
            }
            if (max - min < 1e-6) max = min + 1;
        }
        if (max <= min) max = min + 1;
        yMin = min; yMax = max;

        var gridPen = new Pen(Ui.LineBrush, 1);
        var axisFmt = AxisFormat ?? Format;
        for (var i = 0; i <= 3; i++)
        {
            var y = top + plotH * (1 - i / 3.0);
            context.DrawLine(gridPen, new Point(left, y), new Point(w - right, y));
            var ft = new FormattedText(axisFmt(min + (max - min) * i / 3.0), CultureInfo.InvariantCulture, FlowDirection.LeftToRight, tf, 10, Ui.MutedBrush);
            context.DrawText(ft, new Point(left - 6 - ft.Width, y - ft.Height / 2));
        }
        // time labels: 4 evenly spaced
        for (var i = 0; i < 4; i++)
        {
            var idx = (int)Math.Round((count - 1) * i / 3.0);
            var label = Times[idx].ToLocalTime().ToString(LiveTime ? "h:mm:ss tt" : "h:mm tt");
            var ft = new FormattedText(label, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, tf, 9.5, Ui.MutedBrush);
            var x = left + (count > 1 ? plotW * idx / (count - 1) : 0);
            var tx = Math.Clamp(x - ft.Width / 2, 0, Math.Max(0, w - ft.Width));
            context.DrawText(ft, new Point(tx, top + plotH + 7));
        }
        if (count < 2) return;

        double X(int i) => left + plotW * i / (count - 1);
        double Y(double v) => top + plotH * (1 - (Math.Clamp(v, min, max) - min) / (max - min));

        // single series: soft gradient fill under the line
        if (Series.Count == 1)
        {
            var ser = Series[0];
            var geo = new StreamGeometry();
            using (var g = geo.Open())
            {
                var started = false;
                for (var i = 0; i < count; i++)
                {
                    var v = i < ser.Values.Length ? ser.Values[i] : null;
                    if (v is not { } val || double.IsNaN(val)) { started = false; continue; }
                    if (!started) { g.BeginFigure(new Point(X(i), top + plotH), true); started = true; }
                    g.LineTo(new Point(X(i), Y(val)));
                }
                if (started) { g.LineTo(new Point(X(count - 1), top + plotH)); g.EndFigure(true); }
            }
            var fill = new LinearGradientBrush
            {
                StartPoint = new RelativePoint(0, 0, RelativeUnit.Relative), EndPoint = new RelativePoint(0, 1, RelativeUnit.Relative),
                GradientStops = { new GradientStop(Ui.Alpha(ser.Color, 0.30), 0), new GradientStop(Ui.Alpha(ser.Color, 0.02), 1) }
            };
            context.DrawGeometry(fill, null, geo);
        }

        foreach (var ser in Series)
        {
            var pen = new Pen(new SolidColorBrush(ser.Color), 1.75) { LineJoin = PenLineJoin.Round, LineCap = PenLineCap.Round };
            Point? prev = null;
            for (var i = 0; i < count; i++)
            {
                var v = i < ser.Values.Length ? ser.Values[i] : null;
                if (v is not { } val || double.IsNaN(val)) { prev = null; continue; }
                var pt = new Point(X(i), Y(val));
                if (prev is { } p) context.DrawLine(pen, p, pt);
                prev = pt;
            }
            // latest point marker
            for (var i = count - 1; i >= 0; i--)
            {
                var v = i < ser.Values.Length ? ser.Values[i] : null;
                if (v is { } val && !double.IsNaN(val)) { context.DrawEllipse(new SolidColorBrush(ser.Color), null, new Point(X(i), Y(val)), 3, 3); break; }
            }
        }

        if (hover >= 0 && hover < count)
        {
            var cx = X(hover);
            var dash = new Pen(Ui.MutedBrush, 1) { DashStyle = new DashStyle(new double[] { 3, 3 }, 0) };
            context.DrawLine(dash, new Point(cx, top), new Point(cx, top + plotH));
            foreach (var ser in Series)
            {
                var v = hover < ser.Values.Length ? ser.Values[hover] : null;
                if (v is { } val && !double.IsNaN(val))
                    context.DrawEllipse(new SolidColorBrush(ser.Color), new Pen(new SolidColorBrush(Ui.PanelColor), 1.5), new Point(cx, Y(val)), 4.2, 4.2);
            }
            DrawTooltip(context, tf, cx, w, top);
        }
    }

    void DrawTooltip(DrawingContext context, Typeface tf, double cx, double w, double top)
    {
        var tipW = 196.0;
        var rows = Series.Count;
        var tipH = 24 + rows * 17 + 8;
        var x = cx + 10 + tipW <= w ? cx + 10 : Math.Max(0, cx - tipW - 10);
        var y = top + 2;
        var rect = new Rect(x, y, tipW, tipH);
        var bg = new SolidColorBrush(Ui.Alpha(Ui.PanelColor, Ui.Light ? 0.96 : 0.94));
        var border = new Pen(Ui.LineBrush, 1);
        context.DrawRectangle(bg, border, rect, 8, 8);
        var when = Times[hover].ToLocalTime().ToString("MMM d 'at' h:mm:ss tt", CultureInfo.InvariantCulture);
        var head = new FormattedText(when, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, tf, 10.5, Ui.MutedBrush);
        context.DrawText(head, new Point(x + 9, y + 6));
        var ry = y + 24;
        foreach (var ser in Series)
        {
            var v = hover < ser.Values.Length ? ser.Values[hover] : null;
            var text = v is { } val && !double.IsNaN(val) ? Format(val) : "—";
            var valFt = new FormattedText(text, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, tf, 10.5, Ui.InkBrush);
            context.DrawText(valFt, new Point(x + tipW - 9 - valFt.Width, ry));
            var dot = new SolidColorBrush(ser.Color);
            context.DrawEllipse(dot, null, new Point(x + 12, ry + valFt.Height / 2), 3, 3);
            var name = ser.Name;
            var maxName = tipW - 9 - 22 - valFt.Width - 8;
            var nameFt = new FormattedText(name, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, tf, 10.5, Ui.InkBrush) { MaxTextWidth = Math.Max(20, maxName), Trimming = TextTrimming.CharacterEllipsis };
            context.DrawText(nameFt, new Point(x + 20, ry));
            ry += 17;
        }
    }
}

/// <summary>Compact theme-accent slider used on the Settings page (no OS-default blue, no ticks).</summary>
public sealed class ValueSlider : Control
{
    public double Minimum = 0, Maximum = 100, Value = 0;
    public Action<double>? ValueChanged;
    public Action? DragStart, DragEnd, DragCancel;
    public ValueSlider() { Height = 24; Cursor = new Cursor(StandardCursorType.Hand); }
    const double Pad = 8;

    public void DragAt(double x)
    {
        var t = Math.Clamp((x - Pad) / Math.Max(1, Bounds.Width - Pad * 2), 0, 1);
        var v = Math.Round(Minimum + t * (Maximum - Minimum));
        if (Math.Abs(v - Value) < 0.001) return;
        Value = v; InvalidateVisual(); ValueChanged?.Invoke(v);
    }

    public override void Render(DrawingContext context)
    {
        var w = Bounds.Width; var h = Bounds.Height;
        if (w < 30) return;
        var cy = h / 2;
        var t = Math.Clamp((Value - Minimum) / Math.Max(1e-6, Maximum - Minimum), 0, 1);
        var x = Pad + (w - Pad * 2) * t;
        var track = new Pen(Ui.LineBrush, 4) { LineCap = PenLineCap.Round };
        context.DrawLine(track, new Point(Pad, cy), new Point(w - Pad, cy));
        if (t > 0.005)
        {
            var fill = new Pen(Ui.AccentBrush, 4) { LineCap = PenLineCap.Round };
            context.DrawLine(fill, new Point(Pad, cy), new Point(x, cy));
        }
        context.DrawEllipse(Ui.AccentBrush, new Pen(new SolidColorBrush(Ui.PanelColor), 2.5), new Point(x, cy), 8.5, 8.5);
    }
}
