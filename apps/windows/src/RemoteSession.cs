using System.Diagnostics;
using Microsoft.UI.Dispatching;
using Tiptop.Engine;

namespace Tiptop;

/// One open computer. Leaving ends it; opening again asks again.
sealed class RemoteSession : Observable, ScreenEvents
{
    public readonly string Name;
    public bool HasPicture { get; private set; }
    public (double Width, double Height) Size { get; private set; } = (16, 10);
    public bool IsSlow { get; private set; }
    /// With the reason, if there is something to explain.
    public event Action<string?>? Ended;

    public readonly SharedFiles Files;
    readonly Session session;
    readonly Settings settings;
    readonly ClipboardSync clipboard;
    readonly DispatcherQueueTimer ticker;
    RemoteScreen? screen;
    readonly Slowness slowness = new();
    /// Of the newest answer, and when that came.
    TimeSpan? roundTrip;
    long answered = Stopwatch.GetTimestamp();
#if DEMO
    /// For the picture of a slow connection: every answer took this many milliseconds longer.
    public double Late;
#endif
    bool isOver;

    public RemoteSession(DispatcherQueue queue, Session session, string name, Settings settings, Viewer.Listener events) : base(queue)
    {
        (this.session, this.settings, Name) = (session, settings, name);
        clipboard = new(queue, sendsCurrent: true, () => settings.ShareClipboard, text => session.SendClipboard(text));
        Files = new(queue, session, name);
        ticker = queue.CreateTimer();
        ticker.Interval = TimeSpan.FromSeconds(1);
        ticker.Tick += (_, _) => Tick();
        ticker.Start();
        // What came before now, and maybe the end, once whoever made this listens to it.
        queue.TryEnqueue(() => events.Attach(this));
    }

    /// Pictures go to `panel`, and this PC's keys to the other computer while `window` is in front.
    public void Show(long panel, nint window, uint width, uint height, float scale)
    {
        if (isOver) return;
        if (screen != null) { screen.Resize(width, height, scale); return; }
        try { screen = new(session, panel, window, width, height, scale, settings.AltIsCommand, this); }
        catch (EngineException error) { End(Words.For(error)); }
    }

    void ScreenEvents.Sized(uint width, uint height) => Queue.TryEnqueue(() => { Size = (width, height); HasPicture = true; Notify(); });
    void ScreenEvents.Failed(string why) => Queue.TryEnqueue(() => End($"This PC can't show that computer's screen. {why}"));

    void Tick()
    {
        // A big file may take longer than the person stays. Nobody is using it: any key, click or movement on this PC counts.
        var quiet = Math.Min(Native.Idle().TotalSeconds, screen?.QuietSeconds() ?? double.MaxValue);
        if (settings.IdleMinutes > 0 && quiet > settings.IdleMinutes * 60 && !Files.IsBusy) { End("Closed, because nobody was using it."); return; }
        var isSlow = slowness.Look(roundTrip, Stopwatch.GetElapsedTime(answered));
        if (isSlow == IsSlow) return;
        IsSlow = isSlow;
        Notify();
    }

    public void Measured(double milliseconds)
    {
#if DEMO
        milliseconds += Late;
#endif
        (roundTrip, answered) = (TimeSpan.FromMilliseconds(milliseconds), Stopwatch.GetTimestamp());
    }
    public void Received(string text) => clipboard.Receive(text);
    /// They can open it again from where they read this.
    public void Lost() => End(session.Problem() switch
    {
        EngineException.TimedOut => "That computer stopped answering. Try again.",
        (EngineException.NeedsUpdate or EngineException.NoPicture) and var problem => Words.For(problem),
        _ => "The connection to that computer ended.",
    });
    public void Leave() => End(null);

    void End(string? reason)
    {
        if (isOver) return;
        isOver = true;
        ticker.Stop();
        clipboard.Stop();
        // Gives this PC its keyboard back at once.
        screen?.Close();
        session.Leave();
        Ended?.Invoke(reason);
    }

    public void Pointer(double x, double y) => session.Pointer(x, y);
    public void Button(double x, double y, byte button, bool down, uint clicks) => session.Button(x, y, button, down, clicks, Modifiers);
    public void Scroll(double dx, double dy, bool precise) => session.Scroll(dx, dy, precise, Modifiers);
    public void ReleaseAll() => screen?.ReleaseAll();

    byte Modifiers => screen?.Modifiers() ?? 0;
}
