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
    /// The first picture is on the screen, and something was used. Only for the weekly report: never what was copied, typed or sent.
    public event Action? Pictured;
    public event Action<WeeklyNote.Use>? Used;

    public readonly SharedFiles Files;
    public readonly SeenDisplays Displays;
    public readonly SmallPictures Pictures;
    readonly Session session;
    readonly Settings settings;
    readonly ClipboardSync clipboard;
    readonly DispatcherQueueTimer ticker;
    RemoteScreen? screen;
    bool takesKeys = true, takesMouse = true, isAsked, hasControls, hasTips, hasMenu, hasList;
    readonly Slowness slowness = new();
    /// Of the newest answer, and when that came.
    TimeSpan? roundTrip;
    long answered = Stopwatch.GetTimestamp();
#if DEMO
    /// For the picture of a slow connection: every answer took this many milliseconds longer.
    public double Late;
#endif
    bool isOver;
    public bool IsOver => isOver;

    public RemoteSession(DispatcherQueue queue, Session session, string name, Settings settings, Viewer.Listener events) : base(queue)
    {
        (this.session, this.settings, Name) = (session, settings, name);
        clipboard = new(queue, sendsCurrent: true, () => settings.ShareClipboard, text => { if (session.SendClipboard(text) && clipboard?.IsFresh == true) Used?.Invoke(WeeklyNote.Use.Clipboard); });
        Files = new(queue, session, name);
        Files.Goes += () => Used?.Invoke(WeeklyNote.Use.Files);
        Displays = new(LetGo, session.ShowDisplay, Later, session.SecondsSincePiece);
        Displays.Chose += () => Used?.Invoke(WeeklyNote.Use.SecondDisplay);
        Pictures = new(Displays, session.ShowPreviews, () => screen is { } now ? Task.Run(() => now.Still()) : Task.FromResult<StillPicture?>(null));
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
        if (screen != null)
        {
            screen.Resize(width, height, scale);
            AskZoom();
            return;
        }
        try { screen = new(session, panel, window, width, height, scale, settings.AltIsCommand, this); screen.TakeKeys(takesKeys); screen.TakeShortcuts(TakesShortcuts); screen.ChooseShortcutKey(settings.ShortcutKey); }
        catch (EngineException) { End(OpeningProblem.Failed); }
    }

    void ScreenEvents.Sized(uint width, uint height) => Queue.TryEnqueue(() =>
    {
        if (isOver) return;
        Size = (width, height);
        var display = session.ShownDisplay();
        // First one wants to see where one is.
        if (Displays.IsOther(display)) ZoomTo(1, 0, 0);
        var isFirst = !HasPicture;
        HasPicture = true;
        if (isFirst) Pictured?.Invoke();
        AskZoom();
        Displays.Sees(display);
        Notify();
    });
    /// Something was typed before the first click on this display, and went nowhere.
    void ScreenEvents.TypedInVain() => Queue.TryEnqueue(() => { if (!isOver) Displays.TypedInVain(); });
    /// Somebody pressed the shortcut for Controls.
    public event Action? ControlsAsked;
    void ScreenEvents.Controls() => Queue.TryEnqueue(() => { if (!isOver) ControlsAsked?.Invoke(); });
    /// The key for shortcuts with one of its letters or digits, and whether the list of them shows.
    public event Action<char>? ShortcutPressed;
    public event Action<bool>? ListAsked;
    void ScreenEvents.Shortcut(byte key) => Queue.TryEnqueue(() => { if (!isOver) ShortcutPressed?.Invoke((char)key); });
    void ScreenEvents.Shortcuts(bool shows) => Queue.TryEnqueue(() => { if (!isOver) ListAsked?.Invoke(shows); });
    void ScreenEvents.Failed(string why) => Queue.TryEnqueue(() => End(OpeningProblem.Failed));

    void Tick()
    {
        LookAtKeys();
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
    public void Listed(Display[] displays) { if (!isOver) Displays.Listed([.. displays.Select(one => new Desk(one.Id, one.X, one.Y, one.Width, one.Height))]); }

    /// Another display is asked for, and nothing may stay held on this one.
    public event Action? LetsGo;
    void LetGo() { LetsGo?.Invoke(); LetGoThere(); }

    /// Gives back how to stop it.
    Action Later(double seconds, Action work)
    {
        var timer = Queue.CreateTimer();
        (timer.Interval, timer.IsRepeating) = (TimeSpan.FromSeconds(seconds), false);
        timer.Tick += (_, _) => { if (!isOver) work(); };
        timer.Start();
        return timer.Stop;
    }
    public void Received(string text) { if (clipboard.Receive(text)) Used?.Invoke(WeeklyNote.Use.Clipboard); }
    /// Whether Alt went over as Command, or the other way round. The engine says no more than that.
    void LookAtKeys() { if (screen?.HasSwappedKeys() == true) Used?.Invoke(WeeklyNote.Use.KeyMapping); }
    /// They can open it again from where they read this.
    public void Lost() => End(Words.WhyEnded(session.Problem()));
    public void Leave() => End(null);

    void End(OpeningProblem? reason)
    {
        if (isOver) return;
        isOver = true;
        LookAtKeys();
        ticker.Stop();
        clipboard.Stop();
        Displays.End();
        Pictures.Show(false);
        // Gives this PC its keyboard back at once.
        screen?.Close();
        session.Leave();
        Ended?.Invoke(reason);
    }

    /// 1 shows all of the picture. What is at `x`, `y` in the panel stays there.
    public double Zoom { get; private set; } = 1;
    public void ZoomTo(double to, double x, double y) { if (screen == null || isOver) return; Zoom = screen.Zoom(to, x, y); if (!ZoomSteps.IsFit(Zoom)) Used?.Invoke(WeeklyNote.Use.Zoom); }
    /// In a very large window the most is a little less, and the engine doesn't tell. Where nothing had to change, this changes nothing.
    void AskZoom() { if (Zoom > 1) ZoomTo(Zoom, 0, 0); }
    /// Moves a zoomed picture right and down. How far it really went: exactly nothing where its edge is there already.
    public (double X, double Y) Move(double dx, double dy) => screen != null && !isOver && screen.MovePicture(dx, dy) is var moved ? (moved.X, moved.Y) : (0, 0);
    /// The place on the other computer's screen that is drawn here.
    public (double X, double Y) Spot(double x, double y) => screen != null && !isOver && screen.Spot(x, y) is var spot ? (spot.X, spot.Y) : (0, 0);

    /// The way back: where such a place is drawn.
    public (double X, double Y) Point(double x, double y) => screen != null && !isOver && screen.Point(x, y) is var point ? (point.X, point.Y) : (0, 0);

    /// Whether the Windows key is held alone, as it is printed, whatever Alt works as. If so, that press of it is ours: letting it go opens no
    /// Start menu there. Windows itself doesn't know, because the keys go to the other computer.
    public bool TakeZoomKey() => screen?.TakeZoomKey() ?? false;
    /// Whether the Windows key is held for the wheel over the tips. If so, letting it go opens no Start menu here.
    public bool TurnedOverTips() => screen?.TurnedOverTips() ?? false;
    /// Still down, and not for the other computer.
    public bool HasIdleWindowsKey => screen?.HasIdleWindowsKey() ?? false;
    public bool HoldsControl => (Modifiers & 2) != 0;

    public void Pointer(double x, double y) { if (takesMouse) session.Pointer(x, y); }
    public void Button(double x, double y, byte button, bool down, uint clicks)
    {
        if (!takesMouse) return;
        if (down) screen?.BeforeClick();
        session.Button(x, y, button, down, clicks, Modifiers);
        if (down && !session.TypingWaits()) Displays.Clicked();
    }
    public void Scroll(double dx, double dy, bool precise) { if (!takesMouse) return; screen?.BeforeClick(); session.Scroll(dx, dy, precise, Modifiers); }
    public void ReleaseAll() => screen?.ReleaseAll();
    /// The same, but the key for shortcuts stays ours while it is held.
    public void LetGoThere() => screen?.LetGo();

    /// This PC asks something in front of the picture: its keys stay here, and nothing stays pressed there.
    public bool IsAsked { set { isAsked = value; TakeKeys(); screen?.TakeShortcuts(TakesShortcuts); } }
    /// The same while Controls or a menu is open, and while the tips show. Each of them may end while another goes on.
    public bool HasControls { set { hasControls = value; TakeKeys(); } }
    public bool HasTips { set { hasTips = value; TakeKeys(); } }
    public bool HasMenu { set { hasMenu = value; TakeKeys(); screen?.TakeShortcuts(TakesShortcuts); } }
    /// Only the mouse: the engine itself keeps all other keys away for as long as the list is open and its key held. So the first key after that goes
    /// there at once, however busy this window is.
    public bool HasList { set { hasList = value; TakeKeys(); } }
    /// Also over Controls and the tips, but not while Tiptop asks something.
    bool TakesShortcuts => !isAsked && !hasMenu;
    public void CloseList() => screen?.CloseList();
    public OwnKey ShortcutKeyNow(nint window) => ShortcutKey.Now(settings, window);

    void TakeKeys()
    {
        var on = !isAsked && !hasControls && !hasTips && !hasMenu;
        takesMouse = on && !hasList;
        if (takesKeys == on) return;
        takesKeys = on;
        screen?.TakeKeys(on);
    }

    public bool SawTips(TipsKind kind) => kind switch { TipsKind.Touch => settings.SawTouchTips, TipsKind.Mouse => settings.SawMouseTips, _ => settings.SawZoomTips };
    public void TipsSeen(TipsKind kind)
    {
        if (SawTips(kind)) return;
        if (kind == TipsKind.Touch) settings.SawTouchTips = true;
        else if (kind == TipsKind.Mouse) settings.SawMouseTips = true;
        else settings.SawZoomTips = true;
        settings.Save();
    }

    public bool TouchIsMouse { get => settings.TouchIsMouse; set { if (settings.TouchIsMouse == value) return; settings.TouchIsMouse = value; settings.Save(); } }

    public bool IsSmall => settings.SmallControls;
    public double SmallPlace { get => settings.SmallControlsPlace; set { settings.SmallControlsPlace = value; settings.Save(); } }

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
