using System;
using System.Runtime.InteropServices;

namespace Tiptop.Setup;

static class Native
{
    /// From installer.iss: 1 with the progress of 1000. From a second window that was started: 2.
    public static readonly uint Message = RegisterWindowMessage("Tiptop-Setup");

    /// The window that is open already comes to the front.
    public static void CallOther()
    {
        AllowSetForegroundWindow(-1);
        PostMessage(new IntPtr(0xFFFF), Message, new IntPtr(2), IntPtr.Zero);
    }

    /// Windows 11 rounds the corners and draws the edge. Older ones don't know it, and that is all right.
    public static void Round(IntPtr window, bool isDark)
    {
        int round = 2, dark = isDark ? 1 : 0;
        DwmSetWindowAttribute(window, 33, ref round, 4);
        DwmSetWindowAttribute(window, 20, ref dark, 4);
    }

    /// All of the window. 0: gone.
    public static void Opacity(IntPtr window, double opacity)
    {
        const int style = -20, layered = 0x80000;
        SetWindowLong(window, style, GetWindowLong(window, style) | layered);
        SetLayeredWindowAttributes(window, 0, (byte)Math.Round(opacity * 255), 2);
    }

    [DllImport("user32", CharSet = CharSet.Unicode)] static extern uint RegisterWindowMessage(string name);
    [DllImport("user32")] static extern bool PostMessage(IntPtr window, uint message, IntPtr first, IntPtr second);
    [DllImport("user32")] public static extern bool AllowSetForegroundWindow(int process);
    [DllImport("user32")] static extern int GetWindowLong(IntPtr window, int which);
    [DllImport("user32")] static extern int SetWindowLong(IntPtr window, int which, int value);
    [DllImport("user32")] static extern bool SetLayeredWindowAttributes(IntPtr window, uint key, byte opacity, uint flags);
    /// Tiptop keeps its window out of sight until its first picture is there.
    public static bool IsSeen(IntPtr window) => window != IntPtr.Zero && (DwmGetWindowAttribute(window, 14, out var cloaked, 4) != 0 || cloaked == 0);

    [DllImport("dwmapi")] static extern int DwmGetWindowAttribute(IntPtr window, int which, out int value, int size);
    [DllImport("dwmapi")] static extern int DwmSetWindowAttribute(IntPtr window, int which, ref int value, int size);
}
