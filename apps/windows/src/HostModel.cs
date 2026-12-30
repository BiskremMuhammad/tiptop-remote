using Microsoft.UI.Dispatching;
using Tiptop.Engine;

namespace Tiptop;

/// Lets the owner's devices open this PC. Off until the owner turns it on. The engine does the work; this asks for the owner.
sealed class HostModel : Observable, HostEvents
{
    const ushort Port = 47110;
    public HostState State { get; private set; } = new(false, null, null, [], false, null);
    /// Why the last thing the person asked for didn't happen.
    public string? Note { get; private set; }
    /// Why the switch for the wallpaper went back.
    public string? SharingNote { get; private set; }
    /// While the owner turned the clipboard off, but that isn't saved.
    public string? ClipboardNote { get; private set; }
    /// Why devices may not reach this PC, although its owner wants that.
    public string? Trouble => isHeld || IsChosen && app.Account is { IsLeftOut: true } ? HostWords.SignIn : HostWords.Short(State.Problem);
    /// Windows Hello asks whether the owner is here, before this PC can be opened.
    public bool IsAsking { get; private set; }
    /// Whether devices can really open this PC now.
    public bool IsOn => State.IsOn;
    /// What the owner chose, for the switch. It can be on while this PC can't be opened, and then `Trouble` says why.
    public bool IsChosen => app.Settings.HostEnabled;
    /// Somebody has to answer, so the window should come up.
    public event Action? Asked;

    readonly AppModel app;
    readonly Host? host;
    readonly DispatcherQueueTimer power, saving;
    ClipboardSync? clipboard;
    KeepAwake? awake;
    /// The owner wants it on, and it waits for the account.
    bool isHeld;
    /// The keys are being deleted. What the owner chose stays, and another `HostModel` goes on with it.
    bool rests;
    /// Without the account, nobody would hear that one of its devices was removed. And when this PC has to be added again, only those that were
    /// paired without an account can still open it.
    bool NeedsAccount
    {
        get
        {
            var devices = (host?.State() ?? State).Devices;
            return app.Account is null or { IsMissing: true } && devices.Any(device => device.FromAccount) || app.Account is { IsLeftOut: true } && devices.Length == 0;
        }
    }
    /// How often the owner used the switch. Only the last time counts.
    int clicks;

    public HostModel(DispatcherQueue queue, AppModel app) : base(queue)
    {
        this.app = app;
        // The power cable may come and go.
        power = queue.CreateTimer();
        power.Interval = TimeSpan.FromSeconds(30);
        power.Tick += (_, _) => StayAwake();
        saving = queue.CreateTimer();
        saving.Interval = TimeSpan.FromSeconds(10);
        saving.Tick += (_, _) => SaveAgain();
#if DEMO
        // Its keys are pretend, so nothing may ever open this PC with them.
        if (Demo.IsOn)
        {
            if (Demo.IsHeld) State = State with { Devices = [new([1, 2, 3], "iPhone", 0, null, null, null, true)] };
            if (Demo.HasPaired) State = State with { Devices = [new([1], "iPhone", 0, null, null, null, false), new([2], "The quiet tablet on the shelf beside the window in the big hall", 0, null, null, null, false)] };
            return;
        }
#endif
        host = new(app.Core, DeviceLook.ThisPc, this);
        if (!app.Settings.IsSaved) saving.Start();
    }

    void HostEvents.Changed() => Queue.TryEnqueue(Refresh);
    void HostEvents.Clipboard(string text) => Queue.TryEnqueue(() => clipboard?.Receive(text));

    public void Refresh()
    {
        if ((isHeld || Note == HostWords.SignIn) && !NeedsAccount)
        {
            var wasHeld = isHeld;
            (isHeld, Note) = (false, null);
            if (wasHeld && IsChosen) { TurnOn(); return; }
        }
        if (host != null) Show(host.State());
        else Notify();
    }

    void Show(HostState now)
    {
        var isNew = now.Request != null && State.Request == null;
        State = now;
        // Only what is copied from now on goes to whoever is viewing.
        if (now.Viewer != null) clipboard ??= new(Queue, sendsCurrent: false, () => app.Settings.ShareClipboard, text => host?.SendClipboard(text), paths => host?.FilesCopied(paths), () => Native.IsLocked() == true);
        else { clipboard?.Stop(); clipboard = null; }
        StayAwake();
        Notify();
        if (isNew) Asked?.Invoke();
    }

    /// A sleeping PC can't be opened. While the owner wants it open and it has mains power it stays awake; its screen still turns off.
    /// Also while nothing reaches it, because it keeps trying.
    public void StayAwake()
    {
        var isChosen = IsChosen && !rests;
        if (power.IsRunning != isChosen) { if (isChosen) power.Start(); else power.Stop(); }
        var wanted = host != null && isChosen && app.Settings.StaysAwake && EngineTools.IsPluggedIn();
        if (wanted) awake ??= new();
        else { awake?.Dispose(); awake = null; }
    }

    public void StartIfEnabled() { if (app.Settings.HostEnabled) TurnOn(); }

    void TurnOn()
    {
        if (rests) return;
        if (NeedsAccount)
        {
            isHeld = true;
            Refresh();
            return;
        }
#if DEMO
        if (Demo.HostProblem is { } why) { Show(State with { Problem = why }); return; }
#endif
        if (host != null) { host.ShareWallpaper(app.Settings.ShareWallpaper); host.Start(Port); Refresh(); }
        else Show(State with { IsOn = true });
    }

    public async Task SetOn(bool on)
    {
        var click = ++clicks;
        (Note, SharingNote) = (null, null);
        if (on)
        {
            if (NeedsAccount) { Note = HostWords.SignIn; Notify(); return; }
            IsAsking = true;
            Notify();
            // Windows Hello takes a while, and the owner may have turned it off meanwhile.
            var isOwner = await Owner("Let your devices open this PC", () => click == clicks);
            if (click == clicks) IsAsking = false;
            Notify();
            if (!isOwner) return;
            // First of all, so that nothing is open that would be closed after a restart.
            if (!app.Settings.TryTurnHostingOn()) { Note = Settings.NotSaved; Notify(); return; }
            // Being reachable after a restart is the point. It can be turned off right below.
            if (host != null) LoginItem.Set(true);
            TurnOn();
        }
        else
        {
            (IsAsking, isHeld) = (false, false);
            if (host != null) { host.Stop(); Refresh(); } else Show(State with { IsOn = false, IsPairing = false, Problem = null });
            if (!app.Settings.TurnHostingOff()) Note = Settings.CouldOpen;
            StayAwake();
            if (!app.Settings.IsSaved) saving.Start();
            Notify();
        }
    }

    /// What was turned off is off, but until the file says so, a restart could turn it on again.
    void SaveAgain()
    {
        var staysOff = app.Settings.IsSaved || app.Settings.SaveAgain();
        if (staysOff && Note == Settings.CouldOpen) Note = null;
        if (app.Settings.IsSaved) { saving.Stop(); ClipboardNote = null; }
        Notify();
    }

    /// Off counts at once. Returns false if it couldn't be turned on.
    public bool ShareClipboard(bool on)
    {
        if (on && !app.Settings.TryShareClipboard(true)) return false;
        if (!on) app.Settings.TurnClipboardOff();
        ClipboardNote = app.Settings.IsSaved ? null : Settings.CouldShare;
        if (!app.Settings.IsSaved) saving.Start();
        return true;
    }

    public void ShareWallpaper(bool on)
    {
        SharingNote = app.Settings.TryShareWallpaper(on) ? null : Settings.NotSaved;
        // While this PC can't be opened, nobody could get it. `TurnOn` says it then.
        if (app.Settings.HostEnabled) host?.ShareWallpaper(app.Settings.ShareWallpaper);
        Notify();
    }

    /// `counts`: whether the answer still matters.
    async Task<bool> Owner(string reason, Func<bool>? counts = null)
    {
        var note = await app.OwnerIsHere(reason);
        if (counts?.Invoke() == false) return false;
        Note = note;
        Notify();
        var isHere = Note == null;
        if (Note == "") Note = null;
        return isHere;
    }

    public void OpenPairing() { if (host != null) host.OpenPairing(); else Show(State with { IsPairing = true }); }
    public void ClosePairing() { if (host != null) host.ClosePairing(); else Show(State with { IsPairing = false }); }
    public void Decline() { if (State.Request is { } request) host?.AnswerRequest(request.Code, false); }

    /// Adding a device gives it lasting access, so the owner has to be here.
    public async Task Allow()
    {
        if (State.Request is { } request && await Owner($"Add {request.Device}") && State.Request == request) host?.AnswerRequest(request.Code, true);
    }

    public void Remove(Peer device)
    {
        try { host?.Remove(device.Key); }
        catch (EngineException) { Note = OpeningProblem.NotSaved.Words(); Notify(); }
    }

    /// Only one that was paired by hand, and only here: the device doesn't hear of it.
    public void Rename(Peer device, string name)
    {
        var unsaved = OpeningProblem.NotSaved.Words();
        if (Note == unsaved) Note = null;
        try { host?.Rename(device.Key, name); }
        catch (EngineException) { Note = unsaved; }
#if DEMO
        if (Demo.IsOn && name != "") State = State with { Devices = [.. State.Devices.Select(one => one == device ? one with { Name = name } : one)] };
#endif
        Refresh();
    }

    public bool HasPairs => (host?.State() ?? State).Devices.Any(device => !device.FromAccount);

    /// For good. Nobody can open this PC until another `HostModel` goes on.
    public void Rest()
    {
        rests = true;
        saving.Stop();
        host?.Stop();
        StayAwake();
    }

    public void Disconnect() => host?.Disconnect();
    /// The app ends.
    public void Stop()
    {
        host?.Stop();
        if (!app.Settings.IsSaved) app.Settings.SaveAgain();
    }
}
