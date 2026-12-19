using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using System.Globalization;

namespace VastMonitor;

public static class Ui
{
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
    public static void ApplyTheme(bool light, ThemeDef? theme = null, double glassTransparency = 62)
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
        // toward nearly clear (never below 20% so text stays legible).
        var transparency = Math.Clamp(glassTransparency, 0, 90) / 100.0;
        var baseline = theme.GlassStrength(light);
        var opacity = Math.Clamp(baseline - transparency * Math.Max(0, baseline - 0.20), 0.20, 1.0);
        var panelAlpha = graphite ? (byte)255 : (byte)Math.Clamp(Math.Round(255 * opacity), 32, 255);
        var top = WithAlpha(Mix(PanelColor, Colors.White, light ? 0.22 : 0.12), (byte)Math.Min(255, panelAlpha + 0x12));
        var bottom = WithAlpha(PanelColor, panelAlpha);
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
            var controlAlpha = (byte)Math.Clamp(Math.Round(255 * Math.Min(1.0, opacity + 0.28)), 96, 255);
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

/// <summary>Daily earnings bars — fat rounded bars, light fill, last bar emphasised.</summary>
public sealed class BarChart : Control
{
    public double[] Values { get; set; } = Array.Empty<double>();
    public string[] Labels { get; set; } = Array.Empty<string>();
    public Func<double, string> Format { get; set; } = v => v.ToString("0", CultureInfo.InvariantCulture);
    public int LabelStep { get; set; } = 1;

    // Bars grow from the baseline on first appearance (ease-out, like the macOS chart).
    double progress = 1;
    long growStart;
    DispatcherTimer? growTimer;
    const double GrowMs = 550;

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
        if (n == 0) return;
        var slot = pw / n;
        var barW = Math.Min(slot * 0.68, 50);
        for (var i = 0; i < n; i++)
        {
            var bh = Math.Max(0, Values[i]) / topValue * ph * progress;
            var x = left + slot * i + (slot - barW) / 2;
            var rect = new Rect(x, top + ph - bh, barW, bh);
            context.DrawRectangle(i == n - 1 ? Ui.AccentBrush : new SolidColorBrush(Ui.AccentColor, 0.62), null, rect, 4, 4);
            if (Labels.Length > i && i % LabelStep == 0)
            {
                var ft = new FormattedText(Labels[i], CultureInfo.InvariantCulture, FlowDirection.LeftToRight, tf, 11, Ui.MutedBrush);
                context.DrawText(ft, new Point(left + slot * i + (slot - ft.Width) / 2, top + ph + 8));
            }
        }
    }

    public void Set(double[] values, string[] labels, int labelStep = 1)
    {
        Values = values; Labels = labels; LabelStep = labelStep; InvalidateVisual();
    }
}

/// <summary>Sparkline-style history plot with gridline labels, soft fill and a marker on the latest point.</summary>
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
