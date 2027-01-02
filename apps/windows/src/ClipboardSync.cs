using System.Runtime.InteropServices;
using Microsoft.UI.Dispatching;

namespace Tiptop;

/// Copy text on one side, paste it on the other. Used by both ends of a session.
sealed class ClipboardSync
{
    /// The engine sends no more than this many bytes either.
    const int Limit = 1_000_000;
    readonly Func<bool> isOn;
    readonly Action<string> send;
    readonly Action<string[]>? copied;
    readonly Func<bool?>? isLocked;
    readonly DispatcherQueueTimer timer;
    uint seen;
    readonly uint first;
    bool stopped, wasOn, wasLocked;

    /// `sendsCurrent`: the person opening a computer expects what they just copied to be there; the other side only sends what is
    /// copied from now on. `copied`: these files were copied here, or with an empty list, something else was.
    /// `isLocked`: while it is, nothing that is newly copied goes out, also not later. What comes in does.
    public ClipboardSync(DispatcherQueue queue, bool sendsCurrent, Func<bool> isOn, Action<string> send, Action<string[]>? copied = null, Func<bool?>? isLocked = null)
    {
        (this.isOn, this.send, this.copied, this.isLocked) = (isOn, send, copied, isLocked);
        wasOn = isOn();
        first = Native.GetClipboardSequenceNumber();
        seen = first - (sendsCurrent ? 1u : 0);
        timer = queue.CreateTimer();
        timer.Interval = TimeSpan.FromMilliseconds(400);
        timer.Tick += (_, _) => Check();
        timer.Start();
        Check();
    }

    /// What went out last was copied after this began, and not before.
    public bool IsFresh => seen != first;

    public void Stop() { stopped = true; timer.Stop(); }

    void Check()
    {
        var (now, on) = (Native.GetClipboardSequenceNumber(), isOn());
        // Turned off: what was copied before isn't shared any more either.
        if (wasOn && !on) copied?.Invoke([]);
        wasOn = on;
        // It may have been copied since the last look, and unlocked after that.
        // Without an answer it is as it was at the last look.
        var locked = isLocked != null && (isLocked() ?? wasLocked);
        var mayBeFromThen = locked || wasLocked;
        wasLocked = locked;
        if (now == seen) return;
        if (mayBeFromThen) { seen = now; copied?.Invoke([]); return; }
        if (!on) { seen = now; return; }
        // Another app may have it open. The next tick tries again.
        if (!ClipboardText.TryRead(out var text, out var files)) return;
        seen = now;
        copied?.Invoke(files);
        if (files.Length > 0) return;
        if (!string.IsNullOrEmpty(text) && System.Text.Encoding.UTF8.GetByteCount(text) <= Limit) send(text);
    }

    /// Whether it is on the clipboard now.
    public bool Receive(string text)
    {
        if (stopped || !isOn()) return false;
        if (!ClipboardText.Write(text, isSecret: false)) return false;
        seen = Native.GetClipboardSequenceNumber();
        // It took the place of files that were copied here.
        copied?.Invoke([]);
        return true;
    }
}

static class ClipboardText
{
    const uint Unicode = 13, Files = 15, Movable = 2;
    /// Password managers mark what must not be shared: the first by being there, the others by holding a zero.
    static readonly uint hidden = Native.RegisterClipboardFormat("ExcludeClipboardContentFromMonitorProcessing"),
        inHistory = Native.RegisterClipboardFormat("CanIncludeInClipboardHistory"), inCloud = Native.RegisterClipboardFormat("CanUploadToCloudClipboard"),
        ignore = Native.RegisterClipboardFormat("Clipboard Viewer Ignore");

    /// `false` if the clipboard is busy. `text` is null when there is none, or when it is marked as secret.
    public static bool TryRead(out string? text) => TryRead(out text, out _);

    public static unsafe bool TryRead(out string? text, out string[] files)
    {
        (text, files) = (null, []);
        if (!Native.OpenClipboard(0)) return false;
        try
        {
            if (Native.IsClipboardFormatAvailable(hidden) || Native.IsClipboardFormatAvailable(ignore) || IsZero(inHistory) || IsZero(inCloud)) return true;
            if (Native.GetClipboardData(Files) is not 0 and var dropped) files = Paths(dropped);
            var data = Native.GetClipboardData(Unicode);
            var start = data == 0 ? 0 : Native.GlobalLock(data);
            if (start == 0) return true;
            var all = new ReadOnlySpan<char>((void*)start, (int)Math.Min(Native.GlobalSize(data) / 2, int.MaxValue));
            var end = all.IndexOf('\0');
            // The other computer may use other line ends.
            text = (end < 0 ? all : all[..end]).ToString().ReplaceLineEndings("\n");
            Native.GlobalUnlock(data);
            return true;
        }
        finally { Native.CloseClipboard(); }
    }

    static string[] Paths(nint dropped)
    {
        var paths = new string[Native.DragQueryFile(dropped, uint.MaxValue, null, 0)];
        for (var i = 0u; i < paths.Length; i++)
        {
            var path = new char[Native.DragQueryFile(dropped, i, null, 0) + 1];
            paths[i] = new(path, 0, (int)Native.DragQueryFile(dropped, i, path, (uint)path.Length));
        }
        return paths;
    }

    /// Unreadable counts as a zero.
    static bool IsZero(uint format)
    {
        if (!Native.IsClipboardFormatAvailable(format)) return false;
        var data = Native.GetClipboardData(format);
        var start = data == 0 ? 0 : Native.GlobalLock(data);
        if (start == 0) return true;
        var value = Native.GlobalSize(data) >= 4 ? Marshal.ReadInt32(start) : 0;
        Native.GlobalUnlock(data);
        return value == 0;
    }

    /// `isSecret`: Windows' clipboard history, its cloud and our own sharing then leave it alone.
    public static bool Write(string text, bool isSecret)
    {
        if (!Native.OpenClipboard(0)) return false;
        try
        {
            if (!Native.EmptyClipboard()) return false;
            var done = Put(Unicode, MemoryMarshal.AsBytes((text.ReplaceLineEndings("\r\n") + '\0').AsSpan()));
            ReadOnlySpan<byte> zero = [0, 0, 0, 0];
            if (isSecret) foreach (var format in (uint[])[hidden, inHistory, inCloud]) done &= Put(format, zero);
            return done;
        }
        finally { Native.CloseClipboard(); }
    }

    static unsafe bool Put(uint format, ReadOnlySpan<byte> bytes)
    {
        var data = Native.GlobalAlloc(Movable, (nuint)bytes.Length);
        var start = data == 0 ? 0 : Native.GlobalLock(data);
        if (start == 0) return false;
        bytes.CopyTo(new Span<byte>((void*)start, bytes.Length));
        Native.GlobalUnlock(data);
        // From here on it belongs to Windows.
        if (Native.SetClipboardData(format, data) != 0) return true;
        Native.GlobalFree(data);
        return false;
    }
}
