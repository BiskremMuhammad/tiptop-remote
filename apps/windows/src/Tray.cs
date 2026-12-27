using System.Runtime.InteropServices;

namespace Tiptop;

/// The icon near the clock: this PC can be opened while the window is closed. Also hears what Windows tells a window.
sealed class Tray : IDisposable
{
    const uint Clicked = 0x8001, ShowMessage = 1, SetIcon = 2, SetTip = 4, Add = 0, Change = 1, Delete = 2, Separator = 0x800, Grey = 1;
    readonly nint window;
    readonly Native.Listener listener;
    readonly uint restarted = Native.RegisterWindowMessage("TaskbarCreated");
    readonly Func<(string Tip, (string Text, Action? Act)?[] Items)> menu;
    readonly Action open;
    Native.TrayIcon icon;

    /// Windows was locked, or is about to sleep.
    public event Action? Left;
    /// Every message about that, also when it is over.
    public event Action<uint, nint>? Heard;

    public Tray(nint window, string picture, Action open, Func<(string, (string, Action?)?[])> menu)
    {
        (this.window, this.open, this.menu) = (window, open, menu);
        listener = Hear;
        Native.SetWindowSubclass(window, listener, 1, 0);
        Native.WTSRegisterSessionNotification(window, 0);
        var size = Native.GetSystemMetrics(49);
        icon = new()
        {
            Size = Marshal.SizeOf<Native.TrayIcon>(), Window = window, Id = 1, Flags = ShowMessage | SetIcon | SetTip, Message = Clicked,
            Icon = Native.LoadImage(0, picture, 1, size, size, 0x10), Tip = "Tiptop Remote", Info = "", InfoTitle = "",
        };
        Native.Shell_NotifyIconW(Add, ref icon);
    }

    public void Update()
    {
        var tip = menu().Tip;
        icon.Tip = tip.Length > 120 ? tip[..120] : tip;
        Native.Shell_NotifyIconW(Change, ref icon);
    }

    nint Hear(nint window, uint message, nint w, nint l, nuint id, nuint data)
    {
        const uint sessionChanged = 0x2B1, power = 0x218;
        if (message == Clicked)
        {
            if ((uint)l == 0x202) open();
            else if ((uint)l == 0x205) ShowMenu();
            return 0;
        }
        // Explorer started again and forgot every icon.
        if (message == restarted) Native.Shell_NotifyIconW(Add, ref icon);
        if (message is sessionChanged or power) Heard?.Invoke(message, w);
        if (message == sessionChanged && w == 7 || message == power && w == 4) Left?.Invoke();
        return Native.DefSubclassProc(window, message, w, l);
    }

    void ShowMenu()
    {
        var items = menu().Items;
        var shown = Native.CreatePopupMenu();
        for (var i = 0; i < items.Length; i++)
        {
            if (items[i] is { } item) Native.AppendMenu(shown, item.Act == null ? Grey : 0, (nuint)(i + 1), item.Text.Replace("&", "&&"));
            else Native.AppendMenu(shown, Separator, 0, null);
        }
        Native.GetCursorPos(out var place);
        // Without this the menu stays when the person clicks elsewhere.
        Native.SetForegroundWindow(window);
        var chosen = Native.TrackPopupMenuEx(shown, 0x100 | 0x80, place.X, place.Y, window, 0);
        Native.DestroyMenu(shown);
        if (chosen > 0) items[chosen - 1]?.Act?.Invoke();
    }

    public void Dispose()
    {
        Native.Shell_NotifyIconW(Delete, ref icon);
        GC.KeepAlive(listener);
    }
}
