using Avalonia;
using Avalonia.Animation;
using Avalonia.Animation.Easings;
using Avalonia.Controls;
using Avalonia.Media;
using Avalonia.Media.Transformation;
using Avalonia.Threading;
using System.Globalization;

namespace VastMonitor;

/// <summary>Small motion helpers — the Avalonia counterpart of the SwiftUI animations on macOS:
/// blocks fade + slide in, figures count from their previous value, charts grow.</summary>
public static class Anim
{
    public static bool Enabled { get; set; } = true;

    // ---- entering blocks: fade + slide ---------------------------------------------------

    public static void Enter(Control control, double dy = 12, int ms = 300, int delayMs = 0)
    {
        if (!Enabled) return;
        control.Opacity = 0;
        control.RenderTransform = TransformOperations.Parse("translateY(" + dy.ToString(CultureInfo.InvariantCulture) + "px)");
        control.Transitions = new Transitions
        {
            new DoubleTransition { Property = Visual.OpacityProperty, Duration = TimeSpan.FromMilliseconds(ms), Easing = new CubicEaseOut() },
            new TransformOperationsTransition { Property = Visual.RenderTransformProperty, Duration = TimeSpan.FromMilliseconds(ms), Easing = new CubicEaseOut() }
        };
        DispatcherTimer.RunOnce(() =>
        {
            control.Opacity = 1;
            control.RenderTransform = TransformOperations.Parse("translateY(0px)");
        }, TimeSpan.FromMilliseconds(delayMs + 15));
    }

    // ---- numeric text: count from the previous value to the new one -----------------------

    sealed class Tween
    {
        public TextBlock Target = null!;
        public string Key = "";
        public double From, To;
        public Func<double, string> Format = null!;
        public long Start;
        public const long Duration = 450;
    }

    static readonly List<Tween> tweens = new();
    static readonly Dictionary<string, double> lastValues = new();
    static readonly System.Diagnostics.Stopwatch clock = System.Diagnostics.Stopwatch.StartNew();
    static DispatcherTimer? ticker;

    public static void Number(TextBlock target, string key, double? value, Func<double, string> format)
    {
        if (value is null) { target.Text = "—"; return; }
        var v = value.Value;
        if (!Enabled || !lastValues.TryGetValue(key, out var previous))
        {
            lastValues[key] = v;
            target.Text = format(v);
            return;
        }
        lastValues[key] = v;
        if (Math.Abs(previous - v) < 1e-9) { target.Text = format(v); return; }
        tweens.RemoveAll(t => t.Key == key);
        tweens.Add(new Tween { Target = target, Key = key, From = previous, To = v, Format = format, Start = clock.ElapsedMilliseconds });
        if (ticker == null)
        {
            ticker = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(16) };
            ticker.Tick += (_, _) => Tick();
        }
        if (!ticker.IsEnabled) ticker.Start();
    }

    static void Tick()
    {
        var now = clock.ElapsedMilliseconds;
        for (var i = tweens.Count - 1; i >= 0; i--)
        {
            var t = tweens[i];
            var p = Math.Clamp((now - t.Start) / (double)Tween.Duration, 0, 1);
            var eased = 1 - Math.Pow(1 - p, 3);
            t.Target.Text = t.Format(p >= 1 ? t.To : t.From + (t.To - t.From) * eased);
            if (p >= 1) tweens.RemoveAt(i);
        }
        if (tweens.Count == 0) ticker?.Stop();
    }

    public static void Reset()
    {
        tweens.Clear();
        lastValues.Clear();
    }
}
