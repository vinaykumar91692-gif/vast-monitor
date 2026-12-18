using System;
using System.IO;
using System.Diagnostics;
using System.Threading;
using System.Windows.Forms;

[assembly: System.Reflection.AssemblyTitle("Vast Monitor")]
[assembly: System.Reflection.AssemblyProduct("Vast Monitor")]

internal static class Launcher {
    [STAThread]
    static int Main(string[] args) {
        bool test = args.Length == 1 && args[0] == "--self-test";
        bool first;
        using (var mutex = new Mutex(true, test ? null : @"Local\VastMonitor.Desktop", out first)) {
            if (!first) {
                MessageBox.Show("Vast Monitor is already running. Switch to its window or wait a moment for it to close.", "Vast Monitor");
                return 0;
            }
            string root = AppContext.BaseDirectory;
            string python = Path.Combine(root, "pythonw.exe");
            string script = Path.Combine(root, "app", "window.py");
            if (!File.Exists(python) || !File.Exists(script)) {
                if (!test) MessageBox.Show("Vast Monitor is missing application files. Run the installer again.", "Vast Monitor");
                return 1;
            }
            try {
                var start = new ProcessStartInfo(python, "-I -B \"" + script + "\"" + (test ? " --self-test" : ""));
                start.UseShellExecute = false;
                start.WorkingDirectory = root;
                start.CreateNoWindow = true;
                using (Process child = Process.Start(start)) {
                    child.WaitForExit();
                    if (!test && child.ExitCode != 0)
                        MessageBox.Show(child.ExitCode == 2 ? "Install Microsoft Edge, Chrome or Brave to open the desktop window." :
                            "The desktop window could not start. Close Vast Monitor and try again.", "Vast Monitor");
                    return child.ExitCode;
                }
            } catch (Exception e) {
                if (!test) MessageBox.Show(e.Message, "Vast Monitor");
                return 1;
            }
        }
    }
}
