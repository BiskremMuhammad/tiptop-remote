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
    [LibraryImport("user32.dll")] public static partial int GetSystemMetrics(int index);
    [LibraryImport("user32.dll")] public static partial uint GetDpiForWindow(nint window);
    /// The window is there and draws, and nobody sees it.
    public static void Cloak(nint window, bool on) { var value = on ? 1 : 0; DwmSetWindowAttribute(window, 13, ref value, 4); }
    [LibraryImport("dwmapi.dll")] private static partial int DwmSetWindowAttribute(nint window, int what, ref int value, int size);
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

    /// Seconds since Windows started, without those that it slept.
    public static double Awake() => QueryUnbiasedInterruptTime(out var time) ? time / 1e7 : 0;
    [LibraryImport("kernel32.dll")][return: MarshalAs(UnmanagedType.Bool)] private static partial bool QueryUnbiasedInterruptTime(out ulong time);

    /// Replaces a file, and comes back only when that is on the disk.
    public static bool Replace(string from, string to) => MoveFileEx(from, to, 1 | 8);
    [LibraryImport("kernel32.dll", EntryPoint = "MoveFileExW", StringMarshalling = StringMarshalling.Utf16)][return: MarshalAs(UnmanagedType.Bool)] private static partial bool MoveFileEx(string from, string to, uint flags);

    [StructLayout(LayoutKind.Sequential)]
    struct Contrast { public uint Size, Flags; public nint Scheme; }
    [LibraryImport("user32.dll", EntryPoint = "SystemParametersInfoW")][return: MarshalAs(UnmanagedType.Bool)] private static partial bool SystemParametersInfo(uint what, uint size, ref Contrast contrast, uint flags);

    public static bool IsHighContrast()
    {
        var contrast = new Contrast { Size = (uint)Marshal.SizeOf<Contrast>() };
        return SystemParametersInfo(0x42, contrast.Size, ref contrast, 0) && (contrast.Flags & 1) != 0;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct RawDevice { public nint Handle; public uint Kind; }
    [LibraryImport("user32.dll")] private static unsafe partial uint GetRawInputDeviceList(RawDevice* list, ref uint count, uint size);
    [LibraryImport("user32.dll", EntryPoint = "GetRawInputDeviceInfoW")] private static unsafe partial uint GetRawInputDeviceInfo(nint device, uint what, byte* info, ref uint size);

    public static bool HasTouch => GetSystemMetrics(95) > 0;

    /// One of those that Windows itself understands, with its pinch. Null: Windows doesn't say.
    public static unsafe bool? HasTouchpad()
    {
        const uint failed = uint.MaxValue, deviceInfo = 0x2000000B;
        uint count = 0, each = (uint)sizeof(RawDevice);
        if (GetRawInputDeviceList(null, ref count, each) == failed) return null;
        // Room for some that are plugged in right now.
        var all = new RawDevice[count + 8];
        count = (uint)all.Length;
        uint got;
        fixed (RawDevice* list = all) got = GetRawInputDeviceList(list, ref count, each);
        if (got == failed) return null;
        var info = stackalloc byte[32];
        foreach (var device in all.AsSpan(0, (int)got))
        {
            // Neither a mouse nor a keyboard. It then says what it is: 13 and 5 are a touchpad.
            if (device.Kind != 2) continue;
            uint size = 32;
            *(uint*)info = size;
            if (GetRawInputDeviceInfo(device.Handle, deviceInfo, info, ref size) is 0 or failed) continue;
            if (*(ushort*)(info + 20) == 13 && *(ushort*)(info + 22) == 5) return true;
        }
        return false;
    }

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

    [LibraryImport("user32.dll")] public static partial int ClientToScreen(nint window, ref Place place);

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
