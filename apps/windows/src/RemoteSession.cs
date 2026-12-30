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
    public event Action<OpeningProblem?>? Ended;

    public readonly SharedFiles Files;
    readonly Session session;
    readonly Settings settings;
    readonly ClipboardSync clipboard;
    readonly DispatcherQueueTimer ticker;
    RemoteScreen? screen;
    bool takesKeys = true, isAsked, hasControls;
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
        try { screen = new(session, panel, window, width, height, scale, settings.AltIsCommand, this); screen.TakeKeys(takesKeys); }
        catch (EngineException) { End(OpeningProblem.Failed); }
    }

    void ScreenEvents.Sized(uint width, uint height) => Queue.TryEnqueue(() => { Size = (width, height); HasPicture = true; Notify(); });
    /// Somebody pressed the shortcut for Controls.
    public event Action? ControlsAsked;
    void ScreenEvents.Controls() => Queue.TryEnqueue(() => { if (!isOver) ControlsAsked?.Invoke(); });
    void ScreenEvents.Failed(string why) => Queue.TryEnqueue(() => End(OpeningProblem.Failed));

    void Tick()
    {
        // A big file may take longer than the person stays. Nobody is using it: any key, click or movement on this PC counts.
        var quiet = Math.Min(Native.Idle().TotalSeconds, screen?.QuietSeconds() ?? double.MaxValue);
        if (settings.IdleMinutes > 0 && quiet > settings.IdleMinutes * 60 && !Files.IsBusy) { End(OpeningProblem.Unused); return; }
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
    public void Lost() => End(Words.WhyEnded(session.Problem()));
    public void Leave() => End(null);

    void End(OpeningProblem? reason)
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

    public void Pointer(double x, double y) { if (takesKeys) session.Pointer(x, y); }
    public void Button(double x, double y, byte button, bool down, uint clicks) { if (takesKeys) session.Button(x, y, button, down, clicks, Modifiers); }
    public void Scroll(double dx, double dy, bool precise) { if (takesKeys) session.Scroll(dx, dy, precise, Modifiers); }
    public void ReleaseAll() => screen?.ReleaseAll();

    /// This PC asks something in front of the picture: its keys stay here, and nothing stays pressed there.
    public bool IsAsked { set { isAsked = value; TakeKeys(); } }
    /// The same while Controls is open. Each of the two may end while the other goes on.
    public bool HasControls { set { hasControls = value; TakeKeys(); } }

    void TakeKeys()
    {
        var on = !isAsked && !hasControls;
        if (takesKeys == on) return;
        takesKeys = on;
        screen?.TakeKeys(on);
    }

    public bool AltIsCommand => settings.AltIsCommand;
    /// The same as in Settings, and at once.
    public void SetAltIsCommand(bool on)
    {
        settings.AltIsCommand = on;
        settings.Save();
        screen?.SetAltIsCommand(on);
    }

    byte Modifiers => screen?.Modifiers() ?? 0;
}
