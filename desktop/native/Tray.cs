using System.Diagnostics;
using System.Runtime.InteropServices;

namespace VastMonitor;

/// <summary>Windows notification-area icon (left-click restores the window, right-click menu) and desktop notifications everywhere.</summary>
public static class Tray
{
    public static Action? OnOpen;
    public static Action? OnExit;

    static IntPtr _hwnd;
    static bool _registered;
    static bool _ownWindow;
    const uint IconId = 0x5653;
    const uint CallbackMessage = 0x8001; // WM_APP + 1

    const uint WM_CONTEXTMENU = 0x007B, WM_LBUTTONUP = 0x0202, WM_LBUTTONDBLCLK = 0x0203, WM_RBUTTONUP = 0x0205;
    const uint NIN_SELECT = 0x0400, NIN_KEYSELECT = 0x0401, NIN_BALLOONUSERCLICK = 0x0405;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct NotifyIconData
    {
        public int cbSize;
        public IntPtr hWnd;
        public uint uID;
        public uint uFlags;
        public uint uCallbackMessage;
        public IntPtr hIcon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string szTip;
        public uint dwState;
        public uint dwStateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string szInfo;
        public uint uTimeoutOrVersion;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string szInfoTitle;
        public uint dwInfoFlags;
        public Guid guidItem;
        public IntPtr hBalloonIcon;
    }

    delegate IntPtr WindowProc(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct WndClassEx
    {
        public int cbSize;
        public uint style;
        public WindowProc lpfnWndProc;
        public int cbClsExtra;
        public int cbWndExtra;
        public IntPtr hInstance;
        public IntPtr hIcon;
        public IntPtr hCursor;
        public IntPtr hbrBackground;
        public IntPtr lpszMenuName;
        public string lpszClassName;
        public IntPtr hIconSm;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct NativePoint { public int X, Y; }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern bool Shell_NotifyIconW(uint message, ref NotifyIconData data);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern uint ExtractIconExW(string file, int index, out IntPtr large, out IntPtr small, uint count);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr LoadIconW(IntPtr hInstance, IntPtr iconName);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern ushort RegisterClassExW(ref WndClassEx wc);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateWindowExW(uint exStyle, string className, string windowName, uint style, int x, int y, int width, int height, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr param);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr DefWindowProcW(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool DestroyWindow(IntPtr hwnd);
    [DllImport("user32.dll")] static extern IntPtr CreatePopupMenu();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool AppendMenuW(IntPtr menu, uint flags, UIntPtr itemId, string? item);
    [DllImport("user32.dll")] static extern int TrackPopupMenuEx(IntPtr menu, uint flags, int x, int y, IntPtr hwnd, IntPtr tpm);
    [DllImport("user32.dll")] static extern bool DestroyMenu(IntPtr menu);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out NativePoint pt);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandleW(string? name);

    static readonly WindowProc Proc = WndProcImpl; // rooted: the GC must not collect the callback

    const uint NIM_ADD = 0, NIM_MODIFY = 1, NIM_DELETE = 2;
    const uint NIF_MESSAGE = 0x1, NIF_ICON = 0x2, NIF_TIP = 0x4, NIF_INFO = 0x10;
    const uint NIIF_INFO = 0x1, NIIF_RESPECT_QUIET_TIME = 0x80;
    const uint MF_STRING = 0x0, MF_SEPARATOR = 0x800;
    const uint TPM_RETURNCMD = 0x0100, TPM_RIGHTBUTTON = 0x0002, TPM_NONOTIFY = 0x0080;

    static NotifyIconData NewData() => new()
    {
        cbSize = Marshal.SizeOf<NotifyIconData>(),
        hWnd = _hwnd,
        uID = IconId,
        szTip = "",
        szInfo = "",
        szInfoTitle = ""
    };

    public static void Initialize(IntPtr fallbackWindow)
    {
        if (!OperatingSystem.IsWindows() || _registered) return;
        var own = CreateHiddenWindow();
        _ownWindow = own != IntPtr.Zero;
        _hwnd = _ownWindow ? own : fallbackWindow;
        if (_hwnd == IntPtr.Zero) return;
        var data = NewData();
        data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
        data.uCallbackMessage = CallbackMessage;
        data.hIcon = Icon();
        data.szTip = "Vast Monitor";
        _registered = Shell_NotifyIconW(NIM_ADD, ref data);
    }

    static IntPtr Icon()
    {
        try
        {
            var exe = Environment.ProcessPath;
            if (!string.IsNullOrEmpty(exe) && ExtractIconExW(exe, 0, out var large, out var small, 1) > 0)
            {
                if (small != IntPtr.Zero) return small;
                if (large != IntPtr.Zero) return large;
            }
        }
        catch { }
        return LoadIconW(IntPtr.Zero, (IntPtr)32512);
    }

    static IntPtr CreateHiddenWindow()
    {
        try
        {
            var instance = GetModuleHandleW(null);
            var wc = new WndClassEx
            {
                cbSize = Marshal.SizeOf<WndClassEx>(),
                lpfnWndProc = Proc,
                hInstance = instance,
                lpszClassName = "VastMonitorTrayWindow"
            };
            RegisterClassExW(ref wc);
            return CreateWindowExW(0, "VastMonitorTrayWindow", "Vast Monitor", 0, 0, 0, 0, 0, IntPtr.Zero, IntPtr.Zero, instance, IntPtr.Zero);
        }
        catch { return IntPtr.Zero; }
    }

    static IntPtr WndProcImpl(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        if (msg == CallbackMessage)
        {
            // Version 0: lParam is the mouse message. Version 4: low word is the event, high word the icon id.
            var ev = (uint)(lParam.ToInt64() & 0xFFFF);
            switch (ev)
            {
                case WM_LBUTTONUP:
                case WM_LBUTTONDBLCLK:
                case NIN_SELECT:
                case NIN_KEYSELECT:
                case NIN_BALLOONUSERCLICK:
                    OnOpen?.Invoke();
                    break;
                case WM_RBUTTONUP:
                case WM_CONTEXTMENU:
                    ShowMenu(hwnd);
                    break;
            }
            return IntPtr.Zero;
        }
        return DefWindowProcW(hwnd, msg, wParam, lParam);
    }

    static void ShowMenu(IntPtr hwnd)
    {
        var menu = CreatePopupMenu();
        if (menu == IntPtr.Zero) return;
        AppendMenuW(menu, MF_STRING, (UIntPtr)1, "Open Vast Monitor");
        AppendMenuW(menu, MF_SEPARATOR, UIntPtr.Zero, null);
        AppendMenuW(menu, MF_STRING, (UIntPtr)2, "Quit Vast Monitor");
        GetCursorPos(out var pt);
        SetForegroundWindow(hwnd);
        var command = TrackPopupMenuEx(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY, pt.X, pt.Y, hwnd, IntPtr.Zero);
        DestroyMenu(menu);
        if (command == 1) OnOpen?.Invoke();
        else if (command == 2) OnExit?.Invoke();
    }

    public static void Show(string title, string body)
    {
        if (OperatingSystem.IsWindows())
        {
            if (_hwnd == IntPtr.Zero || !_registered) return;
            var data = NewData();
            data.uFlags = NIF_INFO;
            data.szInfoTitle = Shorten(title, 63);
            data.szInfo = Shorten(body, 255);
            data.dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
            Shell_NotifyIconW(NIM_MODIFY, ref data);
            return;
        }
        try
        {
            ProcessStartInfo info;
            if (OperatingSystem.IsMacOS())
                info = new ProcessStartInfo("osascript", new[] { "-e", $"display notification \"{Escape(body)}\" with title \"{Escape(title)}\"" });
            else
                info = new ProcessStartInfo("notify-send", new[] { title, body });
            info.UseShellExecute = false;
            info.RedirectStandardOutput = true;
            info.RedirectStandardError = true;
            Process.Start(info);
        }
        catch { /* notifications are best-effort */ }
    }

    public static void Shutdown()
    {
        if (!OperatingSystem.IsWindows()) return;
        if (_registered)
        {
            var data = NewData();
            Shell_NotifyIconW(NIM_DELETE, ref data);
            _registered = false;
        }
        if (_ownWindow && _hwnd != IntPtr.Zero)
        {
            DestroyWindow(_hwnd);
            _hwnd = IntPtr.Zero;
            _ownWindow = false;
        }
    }

    static string Shorten(string value, int max) => value.Length <= max ? value : value[..(max - 1)] + "…";

    static string Escape(string value) => value.Replace("\\", "\\\\").Replace("\"", "\\\"");
}
