using Microsoft.UI.Dispatching;
using Tiptop.Engine;

namespace Tiptop;

/// One open computer. Leaving ends it; opening again asks again.
sealed class RemoteSession : Observable, ScreenEvents
{
    public readonly string Name;
    public bool HasPicture { get; private set; }
    public (double Width, double Height) Size { get; private set; } = (16, 10);
    public string Status { get; private set; } = "";
    /// With the reason, if there is something to explain.
    public event Action<string?>? Ended;

    readonly Session session;
    readonly Settings settings;
    readonly ClipboardSync clipboard;
    readonly DispatcherQueueTimer ticker;
    RemoteScreen? screen;
    double? roundTrip;
    bool isOver;

    public RemoteSession(DispatcherQueue queue, Session session, string name, Settings settings, Viewer.Listener events) : base(queue)
    {
        (this.session, this.settings, Name) = (session, settings, name);
        clipboard = new(queue, sendsCurrent: true, () => settings.ShareClipboard, text => session.SendClipboard(text));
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
    void ScreenEvents.Failed(string why) => Queue.TryEnqueue(() => End(EngineTools.CanShowHevc()
        ? $"This PC can't show that computer's screen. {why}"
        : "This PC can't show that computer's kind of video. Update Tiptop there, or install Microsoft's HEVC extension here."));

    void Tick()
    {
        // Nobody is using it: any key, click or movement on this PC counts.
        if (settings.IdleMinutes > 0 && Native.Idle().TotalMinutes > settings.IdleMinutes) { End("Closed, because nobody was using it."); return; }
        var shown = screen?.Count() ?? 0;
        Status = roundTrip is { } time ? $"{shown} fps · {time:0} ms" : "";
        Notify();
    }

    public void Measured(double milliseconds) => roundTrip = milliseconds;
    public void Received(string text) => clipboard.Receive(text);
    public void Lost() => End("The connection to that computer ended.");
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

    /// Keys held on this PC, as the other computer calls them.
    byte Modifiers
    {
        get
        {
            static bool Held(int key) => Native.GetKeyState(key) < 0;
            var (alt, windows) = (Held(0x12), Held(0x5B) || Held(0x5C));
            if (settings.AltIsCommand) (alt, windows) = (windows, alt);
            return (byte)((Held(0x10) ? 1 : 0) | (Held(0x11) ? 2 : 0) | (alt ? 4 : 0) | (windows ? 8 : 0) | ((Native.GetKeyState(0x14) & 1) == 1 ? 16 : 0));
        }
    }
}
