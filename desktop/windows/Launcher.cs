using System;
using System.IO;
using System.IO.Compression;
using System.Diagnostics;
using System.Reflection;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("Vast Monitor")]
[assembly: AssemblyProduct("Vast Monitor")]
[assembly: AssemblyVersion("2.2.0.0")]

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
            string root = Path.Combine(Path.GetTempPath(), "VastMonitor-" + Guid.NewGuid().ToString("N"));
            try {
                Directory.CreateDirectory(root);
                using (Stream data = Assembly.GetExecutingAssembly().GetManifestResourceStream("window.zip"))
                using (ZipArchive zip = new ZipArchive(data, ZipArchiveMode.Read)) {
                    zip.ExtractToDirectory(root);
                }
                var start = new ProcessStartInfo(Path.Combine(root, "pythonw.exe"),
                    "-I -B app\\window.py" + (test ? " --self-test" : ""));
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
            } finally {
                try { Directory.Delete(root, true); } catch (IOException) {} catch (UnauthorizedAccessException) {}
            }
        }
    }
}
