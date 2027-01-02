using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Tiptop.Engine;
using Windows.ApplicationModel;
using Windows.System;

namespace Tiptop;

/// Four short pages, the same as on the Mac.
sealed partial class SettingsView : UserControl
{
    enum PinStep { Idle, New, Again }
    readonly AppModel model;
    readonly MainWindow window;
    readonly Slot content = new();
    readonly AccountPage? account;
    readonly WaysToSignIn? ways;
    Tab tab;
    PinStep step;
    string first = "", note = "";
    /// Windows Hello said yes, and the new PIN is being typed.
    PinChange? change;
    /// Windows Hello asks, or the new PIN is being saved.
    bool isBusy;
    /// The engine takes the PIN no longer than that. Here it only puts the row back.
    readonly DispatcherTimer timeToType = new() { Interval = TimeSpan.FromMinutes(5) };
    /// The row whose last change couldn't be saved, and how often that happened: each time its control has to go back.
    (string Row, int Times) unsaved = ("", 0);
    /// How often a device got another name. What is there now replaces what was typed, also when that couldn't be saved.
    int renames;
    enum Tab { Account, ThisPc, Security, Experience }

    public SettingsView(AppModel model, MainWindow window)
    {
        (this.model, this.window) = (model, window);
        model.IsSettingPin = () => isBusy || step != PinStep.Idle;
        if (model.Account is { } mine)
        {
            ways = new(mine, Fill, words => { if (IsLoaded) Ui.Say(this, words); });
            account = new(mine, model.Viewer, model.Wallpapers, window, ways, Fill);
        }
        tab = account == null ? Tab.ThisPc : Tab.Account;
        (Tab, string)[] all = [(Tab.Account, "Account"), (Tab.ThisPc, "This PC"), (Tab.Security, "Security"), (Tab.Experience, "Experience")];
        var tabs = Ui.Choice("Settings", account == null ? all[1..] : all, tab, now => { tab = now; unsaved.Row = ""; LeavePin(); Fill(); }).With(across: HorizontalAlignment.Center);
        var page = Ui.Column(28, tabs, content);
        (page.Width, page.HorizontalAlignment, page.VerticalAlignment, page.Margin) = (560, HorizontalAlignment.Center, VerticalAlignment.Top, new Thickness(24, 8, 24, 48));
        // Below the bar with Done.
        Content = new ScrollViewer { Content = page, Margin = new Thickness(0, 48, 0, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto };

        void Update() { if (IsLoaded) Fill(); }
        // They may have been in Windows Settings.
        void Seen(object sender, WindowActivatedEventArgs e) { if (e.WindowActivationState != WindowActivationState.Deactivated) Update(); }
        // Closed to the icon near the clock.
        void Hidden(AppWindow sender, AppWindowChangedEventArgs e) { if (e.DidVisibilityChange && !sender.IsVisible) { LeavePin(); Update(); } }
        Loaded += (_, _) => { model.Host.Changed += Update; if (model.Account != null) model.Account.Changed += Update; window.Activated += Seen; window.AppWindow.Changed += Hidden; };
        Unloaded += (_, _) => { model.Host.Changed -= Update; if (model.Account != null) model.Account.Changed -= Update; window.Activated -= Seen; window.AppWindow.Changed -= Hidden; LeavePin(); };
#if DEMO
        if (Demo.Option("--time-to-type") is { } seconds) timeToType.Interval = TimeSpan.FromSeconds(double.Parse(seconds));
#endif
        timeToType.Tick += (_, _) => { timeToType.Stop(); if (step != PinStep.Idle) Go(PinStep.Idle, ""); };
        Fill();
    }

    Tab? shown;

    void Fill()
    {
        // Leave the page alone while they type a name on it.
        if (NameField.IsOpen && shown == tab) return;
        var isStill = shown == tab;
        shown = tab;
        var (host, mine) = (model.Host, model.Account);
        switch (tab)
        {
            case Tab.Account:
                // Each time this page opens.
                if (!isStill) ways!.Open();
                _ = ways!.Look();
                content.Show((tab, mine!.State, mine.Trouble, window.IsSigningIn, ways.Version), account!.Make, isStill: isStill);
                break;
            case Tab.ThisPc:
                var devices = host.State.Devices.Where(device => !device.FromAccount).ToArray();
                content.Show((tab, host.IsChosen, host.IsOn, host.Trouble ?? host.Note, host.SharingNote, host.State.IsPairing, string.Join('\n', devices.Select(device => $"{device.Id()} {device.Name}")), renames, LoginItem.IsOn, LoginItem.Packaged, mine?.IsActive), () => ThisPcPage(host, devices), isStill: isStill);
                break;
            case Tab.Security:
                var hasPin = model.Core.HasPin();
                content.Show((tab, unsaved, step, first, note, hasPin, mine?.IsActive, mine?.State.IsRecoveryCodeUnsaved, model.Notices?.IsAllowed), () => SecurityPage(hasPin), isStill: isStill);
                break;
            default: content.Show((tab, unsaved, model.Host.ClipboardNote), ExperiencePage, isStill: isStill); break;
        }
    }

    void Save(Action change) { change(); model.Settings.Save(); }

    void Keep(string row, bool isSaved)
    {
        unsaved = isSaved ? ("", unsaved.Times) : (row, unsaved.Times + 1);
        // Not right here: it makes the control again that was just pressed.
        DispatcherQueue.TryEnqueue(Fill);
    }
    string Note(string row, string usual) => unsaved.Row == row ? Settings.NotSaved : usual;

    UIElement SecurityPage(bool hasPin)
    {
        const string idle = "Close when I stop using it";
        var settings = model.Settings;
        var mine = Ui.Panel("", PinRows(hasPin), model.Account is { IsActive: true } account ? RecoveryRow(account) : null,
            model.Account?.IsActive == true && model.Notices is { } notices ? NoticesRow(notices) : null,
            Ui.Row(idle, Note(idle, "Also when this PC locks"), Ui.Choice(idle, [(5, "5 min"), (15, "15 min"), (60, "1 hour"), (0, "Never")], settings.IdleMinutes, minutes => Keep(idle, settings.TryIdleMinutes(minutes)))));
        reports = model.Viewer.Report is { } report ? new ReportRows(report, () => { LeavePin(); window.Go(Page.Report); }) : null;
        return Ui.Column(24, mine, reports);
    }

    ReportRows? reports;
    /// Back from the last report the keyboard is where it was.
    public void Return() { Fill(); DispatcherQueue.TryEnqueue(() => reports?.Return()); }

    static FrameworkElement RecoveryRow(AccountModel account)
    {
        var isMissing = account.State.IsRecoveryCodeUnsaved;
        Button? get = null;
        get = Ui.Link(isMissing ? "Get one" : "New code", async () => { get!.IsEnabled = false; await account.NewRecoveryCode(); get.IsEnabled = true; });
        return Ui.Row("Recovery code", isMissing ? "You haven’t saved one yet" : "For when you lose all your devices", get);
    }

    /// The switch is Windows' own, so that there is only one.
    static FrameworkElement NoticesRow(Notices notices)
    {
        var isOn = notices.IsAllowed;
        return Ui.Row("New device requests", isOn ? "Tiptop tells you while it’s running" : "You only see them in Tiptop", Ui.Link(isOn ? "Change…" : "Allow…", notices.OpenSettings));
    }

    UIElement ExperiencePage()
    {
        const string clipboard = "Share the clipboard";
        var (settings, wallpapers) = (model.Settings, model.Wallpapers);
        return Ui.Panel("", Ui.ThemePicker(settings.Appearance, model.SetAppearance),
            wallpapers.HasSwitches ? Ui.Row("Real wallpapers", "Of each computer", Ui.Switch("Real wallpapers", wallpapers.IsOn, wallpapers.Set)) : null,
            Ui.Row(clipboard, model.Host.ClipboardNote ?? Note(clipboard, "Copy on one computer, paste on the other"), Ui.Switch(clipboard, settings.ShareClipboard, on => Keep(clipboard, model.Host.ShareClipboard(on)))),
            Ui.Row("Alt works as Command", "For opening a Mac from this keyboard", Ui.Switch("Alt works as Command", settings.AltIsCommand, on => Save(() => settings.AltIsCommand = on))),
            Ui.Row("Shortcuts", "Hold this key to see them", Ui.Choice("Shortcuts", [(OwnKey.RightAlt, "Right Alt"), (OwnKey.RightControl, "Right Ctrl"), (OwnKey.Off, "Off")], ShortcutKey.Now(settings, window.Handle), key => Save(() => settings.ShortcutKey = key))),
            Ui.Row("Small controls", "One icon instead of the bar", Ui.Switch("Small controls", settings.SmallControls, on => Save(() => settings.SmallControls = on))));
    }

    // MARK: PIN

    UIElement PinRows(bool hasPin)
    {
        var text = note != "" ? note : hasPin ? "One PIN for all your devices, if Windows Hello can’t be used" : "Not set. Use it when Windows Hello can’t be used";
        var row = Ui.Row("Your PIN", text, step == PinStep.Idle ? Ui.Link(hasPin ? "Change" : "Set", StartPin) : Ui.Link("Cancel", () => Go(PinStep.Idle, "")));
        if (step == PinStep.Idle) return row;
        var title = step == PinStep.New ? "New PIN, 6 numbers" : "Type it again";
        return Ui.Column(0, row, Ui.Column(8, Ui.Text(title, 13, Theme.Soft), new PinField(title, typed => TypedPin(typed))).With(new Thickness(0, 0, 0, 18)));
    }

    void Go(PinStep next, string words)
    {
        if (next != PinStep.Again) first = "";
        if (next == PinStep.Idle) DropChange();
        (step, note) = (next, words);
        Fill();
    }

    /// Nothing is saved, and what was typed is gone. One that is being saved already goes on.
    void DropChange()
    {
        timeToType.Stop();
        change?.Cancel();
        change?.Dispose();
        change = null;
    }

    /// They went to another page while they typed.
    void LeavePin()
    {
        if (step == PinStep.Idle) return;
        DropChange();
        (step, first, note) = (PinStep.Idle, "", "");
    }

    /// Someone at an unlocked PC must not be able to give themselves a PIN. The engine asks for Windows Hello, as for opening a computer.
    async void StartPin()
    {
        if (isBusy) return;
        isBusy = true;
        var words = "";
        try
        {
            if (!await AppModel.HasHello()) words = AppModel.SetUpHello;
            else
            {
                // Where no computer was ever opened, this makes the key, and Windows Hello asks for that too.
                await model.Pc.Prepare();
                // The engine's time runs from here as well.
                timeToType.Start();
                change = await model.Core.ChangePin();
            }
        }
        catch (EngineException error) when (error is EngineException.Cancelled or EngineException.TimedOut) { }
        catch (Exception) { words = AppModel.HelloFailed; }
        isBusy = false;
        // They may have left while Windows Hello asked, or the time is over.
        var canType = change != null && timeToType.IsEnabled && IsLoaded && tab == Tab.Security && window.AppWindow.IsVisible;
        Go(canType ? PinStep.New : PinStep.Idle, words);
    }

    async void TypedPin(string typed)
    {
        if (step == PinStep.New)
        {
            if (!EngineTools.PinIsAllowed(typed)) { Go(PinStep.New, "That one is too easy to guess. Choose another."); return; }
            first = typed;
            Go(PinStep.Again, "");
            return;
        }
        if (typed != first) { Go(PinStep.New, "Those didn’t match. Try again."); return; }
        if (change is not { } mine) { Go(PinStep.Idle, ""); return; }
        (change, isBusy) = (null, true);
        Go(PinStep.Idle, "Saving…");
        var words = "Saved. Each computer gets it the next time you open it with Windows Hello.";
        try { await mine.Save(typed); }
        // Too late, so nothing was saved.
        catch (EngineException.TimedOut) { words = ""; }
        catch (EngineException) { words = OpeningProblem.NotSaved.Words(); }
        mine.Dispose();
        isBusy = false;
        Go(PinStep.Idle, words);
    }

    // MARK: This PC

    /// With an account, its devices are listed there and nobody needs a pairing code.
    UIElement ThisPcPage(HostModel host, Peer[] devices)
    {
        const string title = "Let my devices open this PC", login = "Open Tiptop when I sign in to this PC", awake = "Keep this PC awake while plugged in", wallpaper = "Share my wallpaper";
        Microsoft.UI.Xaml.Controls.Primitives.ToggleButton? toggle = null;
        toggle = Ui.Switch(title, host.IsChosen, async on =>
        {
            await host.SetOn(on);
            // Windows Hello may have said no.
            toggle!.IsChecked = host.IsChosen;
            Fill();
        });
        var main = Ui.Row(title, host.Trouble ?? host.Note ?? "Each time, they first ask for your fingerprint, your face or your PIN", toggle);
        if (!host.IsOn) return Ui.Panel("", main);
        Microsoft.UI.Xaml.Controls.Primitives.ToggleButton? share = null;
        share = Ui.Switch(wallpaper, model.Settings.ShareWallpaper, on =>
        {
            host.ShareWallpaper(on);
            // Also when it fails twice in a row, it has to go back.
            share!.IsChecked = model.Settings.ShareWallpaper;
        });
        Microsoft.UI.Xaml.Controls.Primitives.ToggleButton? starts = null;
        // Windows may say no.
        starts = Ui.Switch(login, LoginItem.IsOn, on => { LoginItem.Set(on); starts!.IsChecked = LoginItem.IsOn; });
        var start = LoginItem.Packaged switch
        {
            StartupTaskState.DisabledByUser => Ui.Row(login, "Turned off in Windows Settings", Ui.Link("Turn on…", LoginItem.OpenWindowsSettings)),
            StartupTaskState.DisabledByPolicy => Ui.Row(login, "Turned off by this PC’s administrator", null),
            _ => Ui.Row(login, "", starts),
        };
        var rows = Ui.Panel("", main, start,
            Ui.Row(awake, "", Ui.Switch(awake, model.Settings.StaysAwake, on => { Save(() => model.Settings.StaysAwake = on); host.StayAwake(); })),
            Ui.Row(wallpaper, host.SharingNote ?? "With my own devices", share));
        var hasAccount = model.Account?.IsActive == true;
        if (hasAccount && devices.Length == 0) return rows;
        var paired = devices.Select(device => Ui.Row(new NameField(device.Name, $"Rename {device.Name}", 15, typed => { renames++; host.Rename(device, typed); }, Fill), Ui.Link("Remove", () => window.Confirm($"Remove {device.Name}?", "It can’t open this PC any more.", "Remove", () => host.Remove(device))))).ToList();
        if (!hasAccount) paired.Add(host.State.IsPairing ? Ui.Row("Now click Pair on your other device", "", Ui.Link("Cancel", host.ClosePairing))
            : Ui.Row(devices.Length == 0 ? "No devices added yet" : "Another device", "", Ui.Link("Add a device", host.OpenPairing)));
        return Ui.Column(22, rows, Ui.Panel("Paired without an account", [.. paired]));
    }
}
