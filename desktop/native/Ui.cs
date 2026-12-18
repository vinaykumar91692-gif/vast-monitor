using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using System.Globalization;

namespace VastMonitor;

public static class Ui
{
    public static readonly Color BgColor = Color.Parse("#000000");
    public static readonly Color PanelColor = Color.Parse("#161714");
    public static readonly Color ControlColor = Color.Parse("#1F201C");
    public static readonly Color InkColor = Color.Parse("#DFE0DD");
    public static readonly Color MutedColor = Color.Parse("#969891");
    public static readonly Color LineColor = Color.Parse("#2A2B27");
    public static readonly Color GoodColor = Color.Parse("#7CC79E");
    public static readonly Color BadColor = Color.Parse("#EF9F6C");

    public static readonly IBrush BgBrush = new SolidColorBrush(BgColor);
    public static readonly IBrush PanelBrush = new SolidColorBrush(PanelColor);
    public static readonly IBrush ControlBrush = new SolidColorBrush(ControlColor);
    public static readonly IBrush InkBrush = new SolidColorBrush(InkColor);
    public static readonly IBrush MutedBrush = new SolidColorBrush(MutedColor);
    public static readonly IBrush LineBrush = new SolidColorBrush(LineColor);
    public static readonly IBrush GoodBrush = new SolidColorBrush(GoodColor);
    public static readonly IBrush BadBrush = new SolidColorBrush(BadColor);

    public static readonly FontFamily Font = new("Segoe UI, SF Pro Text, Helvetica Neue, Arial");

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
        => new() { Background = PanelBrush, CornerRadius = new CornerRadius(20), Padding = new Thickness(pad), Child = child };

    public static Button Btn(string text, Action click, bool primary = false, double fontSize = 12)
    {
        var b = new Button
        {
            Content = text,
            FontSize = fontSize,
            FontFamily = Font,
            FontWeight = FontWeight.Medium,
            Background = primary ? InkBrush : ControlBrush,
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
        var bg = good ? new SolidColorBrush(Color.FromArgb(0x26, 0x7C, 0xC7, 0x9E)) : ControlBrush;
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
            var bh = Math.Max(0, Values[i]) / topValue * ph;
            var x = left + slot * i + (slot - barW) / 2;
            var rect = new Rect(x, top + ph - bh, barW, bh);
            context.DrawRectangle(i == n - 1 ? Ui.InkBrush : new SolidColorBrush(Ui.InkColor, 0.62), null, rect, 4, 4);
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
