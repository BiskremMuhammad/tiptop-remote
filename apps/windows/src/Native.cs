using System.Runtime.InteropServices;

namespace Tiptop;

/// What only plain Windows functions offer.
static partial class Native
{
    [LibraryImport("kernel32.dll")] private static partial int GetCurrentPackageFullName(ref uint size, nint name);
    /// Whether this runs from a package, such as the Store's. 15700: from a plain folder.
    public static readonly bool IsPackaged = IsInPackage();
    static bool IsInPackage() { uint size = 0; return GetCurrentPackageFullName(ref size, 0) != 15700; }

    [LibraryImport("powrprof.dll")] public static partial int PowerDeterminePlatformRoleEx(uint version);
    [LibraryImport("user32.dll")] public static partial uint GetDoubleClickTime();
    [StructLayout(LayoutKind.Sequential)] struct LastInput { public uint Size, Time; }
    [LibraryImport("user32.dll")][return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetLastInputInfo(ref LastInput last);
    /// How long nobody used the mouse or the keyboard here, or from another device. Zero when Windows doesn't say.
    public static TimeSpan Untouched()
    {
        var last = new LastInput { Size = 8 };
        return GetLastInputInfo(ref last) ? TimeSpan.FromMilliseconds(unchecked((uint)Environment.TickCount - last.Time)) : TimeSpan.Zero;
    }
    [LibraryImport("user32.dll")] public static partial int GetSystemMetrics(int index);
    [LibraryImport("user32.dll")] public static partial uint GetDpiForWindow(nint window);
    [LibraryImport("user32.dll")][return: MarshalAs(UnmanagedType.Bool)] public static partial bool SetForegroundWindow(nint window);
    [LibraryImport("user32.dll")] public static partial nint GetForegroundWindow();
    [LibraryImport("user32.dll")][return: MarshalAs(UnmanagedType.Bool)] public static partial bool IsWindowVisible(nint window);
    /// Minimised.
    [LibraryImport("user32.dll")][return: MarshalAs(UnmanagedType.Bool)] public static partial bool IsIconic(nint window);
    [LibraryImport("user32.dll", EntryPoint = "MessageBoxW", StringMarshalling = StringMarshalling.Utf16)] public static partial int MessageBox(nint window, string text, string title, uint kind);

    [StructLayout(LayoutKind.Sequential)]
    public struct LastInput { public uint Size, Time; }
    [LibraryImport("user32.dll")][return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetLastInputInfo(ref LastInput info);

    /// Any key, click or movement on this PC counts, whichever app it goes to.
    public static TimeSpan Idle()
    {
        var last = new LastInput { Size = (uint)Marshal.SizeOf<LastInput>() };
        return GetLastInputInfo(ref last) ? TimeSpan.FromMilliseconds(unchecked((uint)Environment.TickCount - last.Time)) : TimeSpan.Zero;
    }

    /// Replaces a file, and comes back only when that is on the disk.
    public static bool Replace(string from, string to) => MoveFileEx(from, to, 1 | 8);
    [LibraryImport("kernel32.dll", EntryPoint = "MoveFileExW", StringMarshalling = StringMarshalling.Utf16)][return: MarshalAs(UnmanagedType.Bool)] private static partial bool MoveFileEx(string from, string to, uint flags);

    // MARK: Messages to a window

    public delegate nint Listener(nint window, uint message, nint w, nint l, nuint id, nuint data);
    [LibraryImport("comctl32.dll")][return: MarshalAs(UnmanagedType.Bool)] public static partial bool SetWindowSubclass(nint window, Listener listener, nuint id, nuint data);
    [LibraryImport("comctl32.dll")] public static partial nint DefSubclassProc(nint window, uint message, nint w, nint l);
    [LibraryImport("wtsapi32.dll")][return: MarshalAs(UnmanagedType.Bool)] public static partial bool WTSRegisterSessionNotification(nint window, uint flags);
    [LibraryImport("wtsapi32.dll", EntryPoint = "WTSQuerySessionInformationW")][return: MarshalAs(UnmanagedType.Bool)] private static partial bool WTSQuerySessionInformation(nint server, uint session, int what, out nint answer, out uint size);
    [LibraryImport("wtsapi32.dll")] private static partial void WTSFreeMemory(nint memory);

    /// Whether this person's desktop is behind the lock screen now. Null: Windows doesn't say.
    public static bool? IsLocked()
    {
        const uint ownSession = uint.MaxValue;
        const int sessionInfoEx = 25;
        if (!WTSQuerySessionInformation(0, ownSession, sessionInfoEx, out var answer, out var size) || answer == 0) return null;
        try
        {
            // WTSINFOEXW: the level, 4 bytes of nothing, then the session's number, its state and its flags.
            if (size < 20 || Marshal.ReadInt32(answer) != 1) return null;
            return Marshal.ReadInt32(answer, 16) switch { 0 => true, 1 => false, _ => null };
        }
        finally { WTSFreeMemory(answer); }
    }
    [LibraryImport("user32.dll", EntryPoint = "RegisterWindowMessageW", StringMarshalling = StringMarshalling.Utf16)] public static partial uint RegisterWindowMessage(string name);

    // MARK: The icon near the clock

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct TrayIcon
    {
        public int Size; public nint Window; public uint Id, Flags, Message; public nint Icon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Tip;
        public uint State, StateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string Info;
        public uint Version;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string InfoTitle;
        public uint InfoFlags; public Guid Item; public nint BalloonIcon;
    }
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern bool Shell_NotifyIconW(uint action, ref TrayIcon icon);
    [LibraryImport("user32.dll", EntryPoint = "LoadImageW", StringMarshalling = StringMarshalling.Utf16)] public static partial nint LoadImage(nint module, string name, uint kind, int width, int height, uint flags);
    [LibraryImport("user32.dll")] public static partial nint CreatePopupMenu();
    [LibraryImport("user32.dll", EntryPoint = "AppendMenuW", StringMarshalling = StringMarshalling.Utf16)][return: MarshalAs(UnmanagedType.Bool)] public static partial bool AppendMenu(nint menu, uint flags, nuint id, string? text);
    [LibraryImport("user32.dll")] public static partial int TrackPopupMenuEx(nint menu, uint flags, int x, int y, nint window, nint extra);
    [LibraryImport("user32.dll")][return: MarshalAs(UnmanagedType.Bool)] public static partial bool DestroyMenu(nint menu);
    [LibraryImport("user32.dll")][return: MarshalAs(UnmanagedType.Bool)] public static partial bool GetCursorPos(out Place place);

    [StructLayout(LayoutKind.Sequential)]
    public struct Place { public int X, Y; }

    // MARK: The clipboard

    [LibraryImport("user32.dll")] public static partial uint GetClipboardSequenceNumber();
    [LibraryImport("user32.dll")][return: MarshalAs(UnmanagedType.Bool)] public static partial bool OpenClipboard(nint window);
    [LibraryImport("user32.dll")][return: MarshalAs(UnmanagedType.Bool)] public static partial bool CloseClipboard();
    [LibraryImport("user32.dll")][return: MarshalAs(UnmanagedType.Bool)] public static partial bool EmptyClipboard();
    [LibraryImport("user32.dll")] public static partial nint GetClipboardData(uint format);
    [LibraryImport("user32.dll")] public static partial nint SetClipboardData(uint format, nint data);
    [LibraryImport("user32.dll")][return: MarshalAs(UnmanagedType.Bool)] public static partial bool IsClipboardFormatAvailable(uint format);
    [LibraryImport("user32.dll", EntryPoint = "RegisterClipboardFormatW", StringMarshalling = StringMarshalling.Utf16)] public static partial uint RegisterClipboardFormat(string name);
    [LibraryImport("shell32.dll", EntryPoint = "DragQueryFileW", StringMarshalling = StringMarshalling.Utf16)] public static partial uint DragQueryFile(nint dropped, uint index, [Out] char[]? path, uint length);
    [LibraryImport("kernel32.dll")] public static partial nint GlobalAlloc(uint flags, nuint size);
    [LibraryImport("kernel32.dll")] public static partial nint GlobalFree(nint memory);
    [LibraryImport("kernel32.dll")] public static partial nint GlobalLock(nint memory);
    [LibraryImport("kernel32.dll")][return: MarshalAs(UnmanagedType.Bool)] public static partial bool GlobalUnlock(nint memory);
    [LibraryImport("kernel32.dll")] public static partial nuint GlobalSize(nint memory);
}
