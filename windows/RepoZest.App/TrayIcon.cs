using System.Runtime.InteropServices;

namespace RepoZest.App;

/// The notification area icon: click to open, right-click for a short menu, and the system notification it can raise.
sealed class TrayIcon : IDisposable
{
    const uint CallbackMessage = 0x8001, WmLeftUp = 0x0202, WmRightUp = 0x0205, BalloonClicked = 0x0405;
    const uint Add = 0, Modify = 1, Delete = 2, FlagMessage = 1, FlagIcon = 2, FlagTip = 4, FlagInfo = 0x10;

    readonly IntPtr _window, _icon;
    readonly SubclassProc _proc;   // held so it is not collected while Windows still calls it
    readonly Action _open;
    readonly Func<IReadOnlyList<(string Text, Action? Run)>> _menu;
    bool _gone;
    // Broadcast when File Explorer restarts: the new taskbar has no icon until it is added again.
    readonly uint _taskbarCreated = RegisterWindowMessage("TaskbarCreated");
    string _tip = "RepoZest";

    public TrayIcon(IntPtr window, string iconPath, Action open, Func<IReadOnlyList<(string Text, Action? Run)>> menu)
    {
        (_window, _open, _menu) = (window, open, menu);
        _icon = LoadImage(IntPtr.Zero, iconPath, 1, 16, 16, 0x10);
        _proc = OnMessage;
        SetWindowSubclass(window, _proc, 1, IntPtr.Zero);
        AddIcon();
    }

    void AddIcon()
    {
        var data = Data(FlagMessage | FlagIcon | FlagTip);
        data.Tip = _tip;
        Shell_NotifyIcon(Add, ref data);
    }

    public void SetTip(string tip)
    {
        var data = Data(FlagTip);
        data.Tip = _tip = Cut(tip, 127);
        Shell_NotifyIcon(Modify, ref data);
    }

    public void Notify(string title, string text)
    {
        var data = Data(FlagInfo);
        data.InfoTitle = Cut(title, 63);
        data.Info = Cut(text, 255);
        Shell_NotifyIcon(Modify, ref data);
    }

    static string Cut(string text, int max) => text.Length <= max ? text : text[..max];

    IconData Data(uint flags) => new()
    {
        Size = Marshal.SizeOf<IconData>(), Window = _window, Id = 1, Flags = flags, Callback = CallbackMessage, Icon = _icon,
        Tip = "", Info = "", InfoTitle = "",
    };

    IntPtr OnMessage(IntPtr window, uint message, IntPtr w, IntPtr l, nuint id, IntPtr reference)
    {
        if (message == CallbackMessage)
        {
            var what = (uint)(l.ToInt64() & 0xFFFF);
            if (what is WmLeftUp or BalloonClicked) _open();
            else if (what == WmRightUp) ShowMenu();
            return IntPtr.Zero;
        }
        if (message == _taskbarCreated && !_gone) AddIcon();
        return DefSubclassProc(window, message, w, l);
    }

    void ShowMenu()
    {
        var menu = CreatePopupMenu();
        var items = _menu();
        // No action means a line to read, not to choose; an empty one is a separator.
        for (var i = 0; i < items.Count; i++)
            AppendMenu(menu, items[i].Text.Length == 0 ? 0x800u : items[i].Run is null ? 0x1u : 0u, (nuint)(i + 1), items[i].Text.Replace("&", "&&"));
        GetCursorPos(out var at);
        SetForegroundWindow(_window);   // so the menu closes when the user clicks elsewhere
        var chosen = TrackPopupMenu(menu, 0x100 /* return the command */, at.X, at.Y, 0, _window, IntPtr.Zero);
        DestroyMenu(menu);
        if (chosen > 0 && chosen <= items.Count) items[chosen - 1].Run?.Invoke();
    }

    public void Dispose()
    {
        if (_gone) return;
        _gone = true;
        var data = Data(0);
        Shell_NotifyIcon(Delete, ref data);
        RemoveWindowSubclass(_window, _proc, 1);
        if (_icon != IntPtr.Zero) DestroyIcon(_icon);
    }

    delegate IntPtr SubclassProc(IntPtr window, uint message, IntPtr w, IntPtr l, nuint id, IntPtr reference);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct IconData
    {
        public int Size;
        public IntPtr Window;
        public uint Id, Flags, Callback;
        public IntPtr Icon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Tip;
        public uint State, StateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string Info;
        public uint Version;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string InfoTitle;
        public uint InfoFlags;
        public Guid Item;
        public IntPtr BalloonIcon;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct Point { public int X, Y; }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, EntryPoint = "Shell_NotifyIconW")] static extern bool Shell_NotifyIcon(uint message, ref IconData data);
    [DllImport("comctl32.dll")] static extern bool SetWindowSubclass(IntPtr window, SubclassProc proc, nuint id, IntPtr reference);
    [DllImport("comctl32.dll")] static extern bool RemoveWindowSubclass(IntPtr window, SubclassProc proc, nuint id);
    [DllImport("comctl32.dll")] static extern IntPtr DefSubclassProc(IntPtr window, uint message, IntPtr w, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "LoadImageW")] static extern IntPtr LoadImage(IntPtr instance, string name, uint type, int width, int height, uint flags);
    [DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr icon);
    [DllImport("user32.dll")] static extern IntPtr CreatePopupMenu();
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "AppendMenuW")] static extern bool AppendMenu(IntPtr menu, uint flags, nuint id, string text);
    [DllImport("user32.dll")] static extern int TrackPopupMenu(IntPtr menu, uint flags, int x, int y, int reserved, IntPtr window, IntPtr rect);
    [DllImport("user32.dll")] static extern bool DestroyMenu(IntPtr menu);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "RegisterWindowMessageW")] static extern uint RegisterWindowMessage(string name);
}
