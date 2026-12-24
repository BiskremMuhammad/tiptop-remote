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
    long lastMoved;

    public string Computer => computer;
    public bool IsQuiet => moving.Count == 0 && ended == null && note == null && copied == null;
    /// Something is really moving. A transfer that hangs doesn't keep the computer open.
    public bool IsBusy => moving.Count > 0 && Environment.TickCount64 - lastMoved < 60_000;

    public void Send(string[] paths) { if (paths.Length > 0) session.SendPaths(paths); }

    public void Copied(uint id, uint count, string name) { copied = count > 0 ? (id, count, name) : null; Notify(); }

    public void Moved(FileProgress now)
    {
        lastMoved = Environment.TickCount64;
        moving.RemoveAll(one => one.Id == now.Id);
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
    void Save(uint id) { copied = null; session.FetchFiles(id); Notify(); }

    /// What there is to say. The same as long as only `Percent` changes.
    public object? What => moving.FirstOrDefault() is { } now ? now.Id : ended ?? note ?? (object?)copied;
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
        if (copied is var (id, count, name)) return Ui.Link($"Save {(count > 1 ? $"{count} copied files" : $"“{name}”")} here", () => Save(id));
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
