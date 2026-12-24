using System.Runtime.InteropServices;
using Microsoft.UI.Dispatching;

namespace Tiptop;

/// Copy on one side, paste on the other. Text only for now. Used by both ends of a session.
sealed class ClipboardSync
{
    /// The engine sends no more than this many bytes either.
    const int Limit = 1_000_000;
    readonly Func<bool> isOn;
    readonly Action<string> send;
    readonly DispatcherQueueTimer timer;
    uint seen;
    bool stopped;

    /// `sendsCurrent`: the person opening a computer expects what they just copied to be there; the other side only sends what is
    /// copied from now on.
    public ClipboardSync(DispatcherQueue queue, bool sendsCurrent, Func<bool> isOn, Action<string> send)
    {
        (this.isOn, this.send) = (isOn, send);
        seen = Native.GetClipboardSequenceNumber() - (sendsCurrent ? 1u : 0);
        timer = queue.CreateTimer();
        timer.Interval = TimeSpan.FromMilliseconds(400);
        timer.Tick += (_, _) => Check();
        timer.Start();
        Check();
    }

    public void Stop() { stopped = true; timer.Stop(); }

    void Check()
    {
        var now = Native.GetClipboardSequenceNumber();
        if (now == seen) return;
        if (!isOn()) { seen = now; return; }
        // Another app may have it open. The next tick tries again.
        if (!ClipboardText.TryRead(out var text)) return;
        seen = now;
        if (!string.IsNullOrEmpty(text) && System.Text.Encoding.UTF8.GetByteCount(text) <= Limit) send(text);
    }

    public void Receive(string text)
    {
        if (stopped || !isOn()) return;
        if (ClipboardText.Write(text, isSecret: false)) seen = Native.GetClipboardSequenceNumber();
    }
}

static class ClipboardText
{
    const uint Unicode = 13, Movable = 2;
    /// Password managers mark what must not be shared: the first by being there, the others by holding a zero.
    static readonly uint hidden = Native.RegisterClipboardFormat("ExcludeClipboardContentFromMonitorProcessing"),
        inHistory = Native.RegisterClipboardFormat("CanIncludeInClipboardHistory"), inCloud = Native.RegisterClipboardFormat("CanUploadToCloudClipboard"),
        ignore = Native.RegisterClipboardFormat("Clipboard Viewer Ignore");

    /// `false` if the clipboard is busy. `text` is null when there is none, or when it is marked as secret.
    public static unsafe bool TryRead(out string? text)
    {
        text = null;
        if (!Native.OpenClipboard(0)) return false;
        try
        {
            if (Native.IsClipboardFormatAvailable(hidden) || Native.IsClipboardFormatAvailable(ignore) || IsZero(inHistory) || IsZero(inCloud)) return true;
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
