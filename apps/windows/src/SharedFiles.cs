using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Tiptop.Engine;

namespace Tiptop;

/// Where received files go.
static partial class Inbox
{
#if DEMO
    public static readonly string? Folder = Demo.IsOn ? Demo.Inbox : Find();
#else
    public static readonly string? Folder = Find();
#endif

    [LibraryImport("shell32.dll")] private static partial int SHGetKnownFolderPath(in Guid folder, uint flags, nint token, out nint path);

    /// The person may have moved it to another disk.
    static string? Find()
    {
        try
        {
            if (SHGetKnownFolderPath(new Guid("374DE290-123F-4565-9164-39C4925E467B"), 0, 0, out var path) == 0) return Marshal.PtrToStringUni(path);
        }
        catch (Exception) { }
        return null;
    }

    public static void Show(string path)
    {
        try { Process.Start("explorer.exe", $"/select,\"{path}\"")?.Dispose(); } catch (Exception) { }
    }
}

/// Files to and from the open computer, as the person sees them. The same words as on the Mac.
sealed class SharedFiles(DispatcherQueue queue, Session session, string computer) : Observable(queue)
{
    static readonly TimeSpan ShownFor = TimeSpan.FromSeconds(8);
    readonly List<FileProgress> moving = [];
    /// How the last one ended, or something else to say. Goes away by itself.
    FileProgress? ended;
    string? note;
    /// Files copied over there that can be saved here.
    (uint Id, uint Count, string Name)? copied;
    /// They pressed "Get files" before anything was copied there.
    bool isHinting;
    /// The button about what was copied shows for a while. After that only Controls offers it, with a dot on its icon.
    bool isOffered;
    /// What was just saved. The other computer offers it once more by itself, and nobody has to hear of that.
    (uint Count, string Name)? saved;
    static readonly object hint = new();
    long lastMoved;

    public string Computer => computer;
    public bool IsQuiet => moving.Count == 0 && ended == null && note == null && copied == null;
    /// Something is really moving. A transfer that hangs doesn't keep the computer open.
    public bool IsBusy => moving.Count > 0 && Environment.TickCount64 - lastMoved < 60_000;

    public void Send(string[] paths) { if (paths.Length > 0) session.SendPaths(paths); }

    /// What waits over there: how many, and the name of the first.
    public (uint Count, string Name)? Offer => copied is var (_, count, name) ? (count, name) : null;
    /// Something was copied there, and not saved yet: the icon of Controls has a dot.
    public bool HasNews { get; private set; }
    public bool IsSending => moving.Any(one => one.IsSending);
    public bool IsGetting => moving.Any(one => !one.IsSending);

    public void Copied(uint id, uint count, string name)
    {
        copied = count > 0 ? (id, count, name) : null;
        var isAgain = saved == (count, name);
        saved = null;
        HasNews = isOffered = count > 0 && !isAgain;
        if (isOffered)
        {
            // The newest thing is what they look for.
            (isHinting, ended, note) = (false, null, null);
            Later(() => { if (copied?.Id == id) isOffered = false; });
        }
        Notify();
    }

    /// Saves what was copied there. Without anything it says what to do, until they do it or close that.
    public void Get()
    {
        if (copied is { } files) { Save(files.Id); return; }
        (isHinting, ended, note) = (true, null, null);
        Notify();
    }

    /// One goes over, in either direction.
    public event Action? Goes;

    public void Moved(FileProgress now)
    {
        if (now.State is not FileState.Stopped) Goes?.Invoke();
        lastMoved = Environment.TickCount64;
        moving.RemoveAll(one => one.Id == now.Id);
        // From now on the same files are news again.
        if (!now.IsSending && now.State is not FileState.Moving) saved = null;
        if (now.State is FileState.Moving) { moving.Add(now); moving.Sort((a, b) => a.Id.CompareTo(b.Id)); }
        // Whoever pressed Stop knows.
        else if (now.State is not FileState.Stopped { Why: FileProblem.Cancelled or FileProblem.Disconnected })
        {
            ended = now;
            Later(() => { if (ended == now) ended = null; });
        }
        Notify();
    }

    public void Say(string text)
    {
        note = text;
        Later(() => { if (note == text) note = null; });
        Notify();
    }

    async void Later(Action work) { await Task.Delay(ShownFor); work(); Notify(); }

    /// `id`: what the button said. Something else may have been copied since.
    void Save(uint id)
    {
        if (copied is var (_, count, name)) saved = (count, name);
        (copied, isOffered, HasNews) = (null, false, false);
        session.FetchFiles(id);
        Notify();
    }

    /// What there is to say. The same as long as only `Percent` changes.
    public object? What => moving.FirstOrDefault() is { } now ? now.Id : ended ?? note ?? (isHinting ? hint : isOffered ? copied : (object?)null);
    /// What a screen reader says when it appears, because it asks for something.
    public string? Spoken => moving.Count > 0 || ended != null || note != null ? null
        : isHinting ? FileWords.Hint(computer) : isOffered && copied is var (_, count, name) ? FileWords.Save(count, name) : null;
    public double Percent => moving.FirstOrDefault() is { Total: > 0 } now ? 100.0 * now.Bytes / now.Total : 0;

    /// One line: what is moving, how it ended, or what can be saved.
    public UIElement? Line()
    {
        if (moving.FirstOrDefault() is { } now)
        {
            var ring = new ProgressRing
            {
                Width = 14, Height = 14, MinWidth = 0, MinHeight = 0, IsIndeterminate = false, Foreground = Theme.Accent, Background = Theme.Line,
            };
            return Ui.Across(8, ring.With(down: VerticalAlignment.Center), Said($"{(now.IsSending ? "Sending" : "Saving")} {Name(now)}"), Ui.Link("Stop", () => session.StopFiles(now.Id)));
        }
        if (ended is { State: FileState.Done done } sent)
        {
            var place = sent.IsSending ? $"Downloads on {computer}" : "Downloads";
            var links = sent.LeftOut > 1 ? $", without {sent.LeftOut} links inside" : sent.LeftOut == 1 ? ", without a link inside" : "";
            var show = done.Places is [var first, ..] ? Ui.Link("Show", () => Inbox.Show(first)) : null;
            return Ui.Across(8, Said($"{Name(sent)} {(sent.Count > 1 ? "are" : "is")} in {place}{links}"), show);
        }
        if (ended is { State: FileState.Stopped stopped }) return Said($"{Name(ended)}: {Words.For(stopped.Why)}", isProblem: true);
        if (note != null) return Said(note, isProblem: true);
        if (isHinting)
        {
            var close = Ui.Quiet("", () => { isHinting = false; Notify(); }).Named("Close");
            (close.Content, close.Width, close.Padding) = (Ui.Glyph("\uE711", 11), 30, new Thickness(0));
            return Ui.Across(4, Said(FileWords.Hint(computer)), close);
        }
        if (isOffered && copied is var (id, count, name))
        {
            // In large text the file's name needs the room more than the sign does. Bold words are a little wider than usual ones.
            var hasSign = Theme.TextScale <= 1.3;
            var words = Ui.Line(FileWords.Save(count, name, words => Ui.Width(words, Theme.Small) * 1.08 <= (hasSign ? 254 : 280)), Theme.Small, Theme.Accent, Microsoft.UI.Text.FontWeights.SemiBold);
            return Ui.Link(hasSign ? Ui.Across(8, Ui.Glyph("\uE896", 18, Theme.Accent), words) : words, () => Save(id)).Named(FileWords.Save(count, name));
        }
        return null;
    }

    static TextBlock Said(string text, bool isProblem = false)
    {
        var line = Ui.Line(text, 13, isProblem ? Theme.Accent : null).With(down: VerticalAlignment.Center);
        // Leaves room for the button next to it.
        line.MaxWidth = 240;
        ToolTipService.SetToolTip(line, text);
        return line;
    }

    static string Name(FileProgress progress) => progress.Count > 1 ? $"{progress.Count} items" : $"“{progress.Name}”";
}
