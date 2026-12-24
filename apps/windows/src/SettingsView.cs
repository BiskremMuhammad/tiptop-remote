using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Tiptop.Engine;
using Windows.System;

namespace Tiptop;

sealed partial class SettingsView : UserControl
{
    enum PinStep { Idle, New, Again }
    readonly AppModel model;
    readonly MainWindow window;
    readonly Slot account = new(), pin = new(), thisPc = new();
    PinStep step;
    string first = "", note = "";

    public SettingsView(AppModel model, MainWindow window)
    {
        (this.model, this.window) = (model, window);
        var settings = model.Settings;
        void Save(Action change) { change(); settings.Save(); }
        var rows = Ui.Column(0, Ui.Text("Settings", 28, null, FontWeights.SemiBold).With(new Thickness(0, 0, 0, 22)));
        if (model.Account != null) { rows.Children.Add(account); rows.Children.Add(Ui.Rule()); }
        foreach (var row in (UIElement[])
        [
            pin, Ui.Rule(), thisPc, Ui.Rule(),
            Ui.Row("Share the clipboard", "Copy on one, paste on the other", Ui.Switch("Share the clipboard", settings.ShareClipboard, on => Save(() => settings.ShareClipboard = on))), Ui.Rule(),
            Ui.Row("Alt works as Command", "For opening a Mac from this keyboard", Ui.Switch("Alt works as Command", settings.AltIsCommand, on => Save(() => settings.AltIsCommand = on))), Ui.Rule(),
            Ui.Row("Close when I stop using it", "And when this PC locks", Ui.Choice("Close when I stop using it", [(5, "5 min"), (15, "15 min"), (60, "1 hour"), (0, "Never")], settings.IdleMinutes, minutes => Save(() => settings.IdleMinutes = minutes))), Ui.Rule(),
            Ui.Row("Appearance", "", Ui.Choice("Appearance", [("auto", "Auto"), ("light", "Light"), ("dark", "Dark")], settings.Appearance, look => { Save(() => settings.Appearance = look); Theme.Apply(look); })),
            Ui.Text($"Tiptop Remote {Version}", 12, Theme.Soft).With(new Thickness(0, 26, 0, 0)),
        ]) rows.Children.Add(row);
        (rows.Width, rows.HorizontalAlignment, rows.VerticalAlignment, rows.Margin) = (520, HorizontalAlignment.Center, VerticalAlignment.Center, new Thickness(24, 8, 24, 48));
        // Below the bar with Done.
        Content = new ScrollViewer { Content = rows, Margin = new Thickness(0, 48, 0, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto };

        void Update() { if (IsLoaded) Fill(); }
        Loaded += (_, _) => { model.Host.Changed += Update; if (model.Account != null) model.Account.Changed += Update; };
        Unloaded += (_, _) => { model.Host.Changed -= Update; if (model.Account != null) model.Account.Changed -= Update; };
        Fill();
    }

    static string Version => typeof(SettingsView).Assembly.GetName().Version is { } own ? $"{own.Major}.{own.Minor}.{own.Build}" : "";

    void Fill()
    {
        if (model.Account is { } mine) account.Show((mine.State, mine.IsActive), () => AccountRows(mine), isStill: true);
        var hasPin = model.Core.HasPin();
        pin.Show((step, first, note, hasPin), () => PinRows(hasPin), isStill: true);
        var host = model.Host;
        var devices = host.State.Devices.Where(device => !device.FromAccount).ToArray();
        thisPc.Show((host.IsOn, host.State.Problem, host.Note, host.State.IsPairing, string.Join('\n', devices.Select(device => device.Id())), LoginItem.IsOn, model.Account?.IsActive), () => ThisPcRows(host, devices), isStill: true);
    }

    // MARK: PIN

    UIElement PinRows(bool hasPin)
    {
        var text = note != "" ? note : hasPin ? "One PIN for all your devices, if Windows Hello can’t be used" : "Not set. Use it when Windows Hello can’t be used";
        var row = Ui.Row("Your PIN", text, step == PinStep.Idle ? Ui.Link(hasPin ? "Change" : "Set", () => StartPin(hasPin)) : Ui.Link("Cancel", () => Go(PinStep.Idle, "")));
        if (step == PinStep.Idle) return row;
        var title = step == PinStep.New ? "New PIN, 6 numbers" : "Type it again";
        return Ui.Column(0, row, Ui.Column(8, Ui.Text(title, 13, Theme.Soft), new PinField(title, typed => TypedPin(typed))).With(new Thickness(0, 0, 0, 18)));
    }

    void Go(PinStep next, string words)
    {
        if (next != PinStep.Again) first = "";
        (step, note) = (next, words);
        Fill();
    }

    /// Someone at an unlocked PC must not be able to give themselves a PIN.
    async void StartPin(bool hasPin)
    {
        var refused = await model.OwnerIsHere(hasPin ? "Change your PIN" : "Set your PIN");
        Go(refused == null ? PinStep.New : PinStep.Idle, refused ?? "");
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
        Go(PinStep.Idle, "Saving…");
        try
        {
            await model.Core.SetPin(typed);
            Go(PinStep.Idle, "Saved. Each computer gets it the next time you open it with Windows Hello.");
        }
        catch (EngineException error) { Go(PinStep.Idle, Words.For(error)); }
    }

    // MARK: This PC

    /// With an account, its devices are listed there and nobody needs a pairing code.
    UIElement ThisPcRows(HostModel host, Peer[] devices)
    {
        const string title = "Let my devices open this PC";
        Microsoft.UI.Xaml.Controls.Primitives.ToggleButton? toggle = null;
        toggle = Ui.Switch(title, host.IsOn, async on =>
        {
            await host.SetOn(on);
            // Windows Hello may have said no.
            toggle!.IsChecked = host.IsOn;
            Fill();
        });
        var rows = Ui.Column(0, Ui.Row(title, host.State.Problem ?? host.Note ?? "Windows Hello or your PIN, every time", toggle));
        if (!host.IsOn) return rows;
        rows.Children.Add(Ui.SmallSwitch("Open Tiptop when I sign in to this PC", LoginItem.IsOn, LoginItem.Set));
        rows.Children.Add(Ui.SmallSwitch("Keep this PC awake while plugged in", model.Settings.StaysAwake, on => { model.Settings.StaysAwake = on; model.Settings.Save(); host.StayAwake(); }));
        foreach (var device in devices)
            rows.Children.Add(Ui.SmallRow(device.Name, "", "Remove", () => window.Confirm($"Remove {device.Name}?", "It can’t open this PC any more.", "Remove", () => host.Remove(device))));
        if (model.Account?.IsActive != true)
        {
            if (host.State.IsPairing) rows.Children.Add(Ui.SmallRow("Now click Pair on your other device", "", "Cancel", host.ClosePairing));
            else rows.Children.Add(Ui.SmallRow(devices.Length == 0 ? "No devices added yet" : "", "", "Add a device", host.OpenPairing));
        }
        rows.Padding = new Thickness(0, 0, 0, 10);
        return rows;
    }

    // MARK: Account

    /// A server that goes quiet could be hiding that a device was removed, so this says since when.
    static string Offline(long? lastChecked) => lastChecked is { } time ? $"Offline. Your devices were last checked {Words.Ago(time)}" : "Offline. Your devices still work on this network";

    UIElement AccountRows(AccountModel account)
    {
        var (state, problem) = (account.State, Words.For(account.State.Problem));
        if (!account.IsActive) return Ui.Row("Account", problem ?? "Sign in and your devices find each other", Ui.Link("Sign in", window.SignIn));
        void AskDelete() => window.Confirm("Delete your Tiptop account?", account.IsOnlyDevice ? "This is your only device, so signing out deletes your account." : "Your devices will no longer find each other. This can’t be undone.",
            "Delete account", async () => await account.Delete());
        void AskSignOut() => window.Confirm("Sign out of Tiptop on this PC?", "This PC and your other devices stop finding each other.", "Sign out", async () => await account.SignOut());
        var rows = Ui.Column(0, Ui.Row(state.Person ?? "Your account", problem ?? (state.IsConnected ? "Signed in" : Offline(state.LastChecked)),
            Ui.Link("Sign out", account.IsOnlyDevice ? AskDelete : AskSignOut)));
        foreach (var device in state.Devices)
        {
            var seen = device.IsThis ? "This PC" : device.IsOnline ? "Online" : device.LastSeen is { } time ? Words.Seen(time) : "";
            rows.Children.Add(Ui.SmallRow(device.Name, seen, device.IsThis ? null : "Remove",
                () => window.Confirm($"Remove {device.Name}?", "It stops working with your other devices right away.", "Remove", async () => await account.Remove(device.Id))));
        }
        rows.Children.Add(Ui.SmallRow("Recovery code", state.IsRecoveryCodeUnsaved ? "Not saved yet" : "", "Make a new one", async () => await account.NewRecoveryCode()));
        if (!account.IsOnlyDevice) rows.Children.Add(Ui.SmallRow("", "", "Delete account…", AskDelete));
        rows.Padding = new Thickness(0, 0, 0, 10);
        return rows;
    }
}
