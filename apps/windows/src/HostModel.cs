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
    public bool IsOn => State.IsOn;
    /// Somebody has to answer, so the window should come up.
    public event Action? Asked;

    readonly AppModel app;
    readonly Host? host;
    readonly DispatcherQueueTimer power, saving;
    ClipboardSync? clipboard;
    KeepAwake? awake;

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
        if (Demo.IsOn) return;
#endif
        host = new(app.Core, DeviceLook.ThisPc, this);
    }

    void HostEvents.Changed() => Queue.TryEnqueue(Refresh);
    void HostEvents.Clipboard(string text) => Queue.TryEnqueue(() => clipboard?.Receive(text));

    public void Refresh()
    {
        if (host != null) Show(host.State());
    }

    void Show(HostState now)
    {
        var isNew = now.Request != null && State.Request == null;
        State = now;
        // Only what is copied from now on goes to whoever is viewing.
        if (now.Viewer != null) clipboard ??= new(Queue, sendsCurrent: false, () => app.Settings.ShareClipboard, text => host?.SendClipboard(text), paths => host?.FilesCopied(paths));
        else { clipboard?.Stop(); clipboard = null; }
        if (now.IsOn) power.Start(); else power.Stop();
        StayAwake();
        Notify();
        if (isNew) Asked?.Invoke();
    }

    /// A sleeping PC can't be opened. While it can be opened and has mains power it stays awake; its screen still turns off.
    public void StayAwake()
    {
        var wanted = host != null && IsOn && app.Settings.StaysAwake && EngineTools.IsPluggedIn();
        if (wanted) awake ??= new();
        else { awake?.Dispose(); awake = null; }
    }

    public void StartIfEnabled() { if (app.Settings.HostEnabled) TurnOn(); }

    void TurnOn()
    {
        if (host != null) { host.ShareWallpaper(app.Settings.ShareWallpaper); host.Start(Port); Refresh(); }
        else Show(State with { IsOn = true });
    }

    public async Task SetOn(bool on)
    {
        (Note, SharingNote) = (null, null);
        if (on)
        {
            if (!await Owner("Let your devices open this PC")) return;
            // First of all, so that nothing is open that would be closed after a restart.
            if (!app.Settings.TryTurnHostingOn()) { Note = Settings.NotSaved; Notify(); return; }
            // Being reachable after a restart is the point. It can be turned off right below.
            if (host != null) LoginItem.Set(true);
            TurnOn();
        }
        else
        {
            if (host != null) { host.Stop(); Refresh(); } else Show(State with { IsOn = false, IsPairing = false });
            if (!app.Settings.TurnHostingOff()) { Note = Settings.NotSaved; Notify(); }
            if (!app.Settings.IsSaved) saving.Start();
        }
    }

    /// Until the file says that this PC can't be opened, a restart could open it again.
    void SaveAgain()
    {
        if (!app.Settings.IsSaved && !app.Settings.Save()) return;
        saving.Stop();
        if (Note == Settings.NotSaved) { Note = null; Notify(); }
    }

    public void ShareWallpaper(bool on)
    {
        SharingNote = app.Settings.TryShareWallpaper(on) ? null : Settings.NotSaved;
        // While this PC can't be opened, nobody could get it. `TurnOn` says it then.
        if (app.Settings.HostEnabled) host?.ShareWallpaper(app.Settings.ShareWallpaper);
        Notify();
    }

    async Task<bool> Owner(string reason)
    {
        Note = await app.OwnerIsHere(reason);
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
        catch (EngineException error) { Note = Words.For(error); Notify(); }
    }

    public void Disconnect() => host?.Disconnect();
    /// The app ends.
    public void Stop()
    {
        host?.Stop();
        if (!app.Settings.IsSaved) app.Settings.Save();
    }
}
