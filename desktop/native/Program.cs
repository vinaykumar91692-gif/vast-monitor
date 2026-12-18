using Avalonia;
using Avalonia.Controls.ApplicationLifetimes;

namespace VastMonitor;

internal static class Program
{
    [STAThread]
    public static void Main(string[] args) => BuildAvaloniaApp().StartWithClassicDesktopLifetime(args);

    public static AppBuilder BuildAvaloniaApp()
        => AppBuilder.Configure<App>().UsePlatformDetect().LogToTrace();
}

public class App : Application
{
    public override void Initialize()
    {
        Styles.Add(new Avalonia.Themes.Fluent.FluentTheme());
    }

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            desktop.MainWindow = new MainWindow();
            if (Environment.GetCommandLineArgs().Contains("--smoke"))
            {
                // Headless CI check: create the window, let it render, then exit cleanly.
                var timer = new Avalonia.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
                timer.Tick += (_, _) => { timer.Stop(); desktop.Shutdown(0); };
                timer.Start();
            }
        }
        base.OnFrameworkInitializationCompleted();
    }
}
