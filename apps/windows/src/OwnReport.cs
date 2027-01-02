using Tiptop.Engine;


namespace Tiptop;

/// The weekly report of this copy. See `WeeklyReport` for the rules. The engine brings it to the server, and says nothing there about this app or this PC.
static class OwnReport
{
    /// Null without an account server.
    public static WeeklyReport? Make(MainWindow window, AppModel model, Func<NewVersions?> versions)
    {
#if DEMO
        if (Demo.IsOn) return Demo.Report(window);
#endif
        if (model.Folder is not { } folder || AccountModel.Built("TiptopServer") is not { } server) return null;
        // One with a higher number was found before. Then "nothing newer" may also mean that it was taken back.
        WeeklyNote.Version Version() => versions() is { IsNewest: true } && model.Settings.Updates.Highest <= OwnUpdates.Own ? WeeklyNote.Version.Newest : WeeklyNote.Version.Unknown;
        Func<string, Task>? send = note => EngineTools.SendNote(server, note);
#if DEMO || DEBUG
        send = null;
#endif
        // Nobody released it.
        if (OwnUpdates.Own == 0) send = null;
        return Make(window, Path.Combine(folder, "report.json"), Path.Combine(folder, "Report"), Version, send);
    }

    public static WeeklyReport Make(MainWindow window, string memory, string folder, Func<WeeklyNote.Version> version, Func<string, Task>? send)
    {
        var report = new WeeklyReport(memory, folder, version, send, Native.Replace, EveryMinute, () => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), Native.Awake);
        void Follow() { if (window.Front.IsOpen) report.Resume(); else report.Pause(); }
        window.Front.Opened += Follow;
        Follow();
        return report;

        Action EveryMinute(Action work)
        {
            var timer = window.DispatcherQueue.CreateTimer();
            timer.Interval = TimeSpan.FromMinutes(1);
            timer.Tick += (_, _) => work();
            timer.Start();
            return timer.Stop;
        }
    }
}
