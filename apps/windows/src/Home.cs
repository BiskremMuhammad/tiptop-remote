using Microsoft.UI.Dispatching;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Tiptop.Engine;
using Windows.Foundation;
using Windows.System;

namespace Tiptop;

/// One thing at a time in one place. Something new comes in softly.
sealed partial class Slot : Grid
{
    object? key;

    /// Makes the content again only when the key differs.
    public void Show(object? now, Func<UIElement?> make, double from = 10, bool isStill = false)
    {
        if (Equals(key, now) && now != null) return;
        if (now == null && key == null) return;
        key = now;
        Children.Clear();
        if (now == null || make() is not { } content) return;
        Children.Add(content);
        if (!isStill) Motion.Arrive(content, from);
    }
}

/// The owner's computers on a stage or in a list, and the way into them.
sealed partial class Home : Grid
{
    readonly AppModel model;
    readonly MainWindow window;
    readonly Canvas stage = new();
    readonly CompositeTransform camera = new();
    readonly Slot info = new() { VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(24, 0, 24, 40) };
    readonly Slot picker = new() { VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(24, 0, 24, 20) };
    readonly Slot live = new();
    readonly HomeListView list;
    readonly Dictionary<string, Prop> props = [];
    /// Where there is no computer to show. On the pages about this PC it is this PC.
    readonly Prop empty;
    readonly DeviceLook own = DeviceLook.Read(DeviceLook.ThisPc) ?? DeviceLook.Fallback;
    bool isOwn;
    /// Over the stage. The list has its own.
    readonly LooseMessage loose;
    string? chosen, opening, named;
    /// The message that a screen reader has heard.
    Trouble? said;
    /// The rows are what one sees, or where the pictures are going. While a computer opens or gets another look, it stands on the stage as always.
    bool rows;
    /// The pictures are in their rows, and the stage is empty.
    bool arrived;
    /// Somebody still clicking in the computer that just closed doesn't mean to open one.
    bool justLeft;
    bool wasList, listShows;
    int glides, listChanges;
    /// Where the pictures of the rows are, for those on the stage.
    Dictionary<string, (Point Middle, double Width)> places = [];
    RemoteSession? session;
    /// The camera has gone into the screen.
    bool inside;
    /// In there, and the picture still isn't.
    bool waits;
    /// How much of the window the words at the bottom need while a computer is being opened.
    double taken;
    Task turn = Task.CompletedTask;

    public Home(AppModel model, MainWindow window)
    {
        (this.model, this.window) = (model, window);
        stage.RenderTransform = camera;
        empty = new(() => { }) { IsTabStop = false, IsHitTestVisible = false };
        AutomationProperties.SetAccessibilityView(empty, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        loose = new LooseMessage(Theme.Small, Viewer.ProblemSeen).With(new Thickness(24, 48, 24, 0), down: VerticalAlignment.Top);
        list = new(Press, Actions, Viewer.ProblemSeen) { Visibility = Visibility.Collapsed, IsHitTestVisible = false, Opacity = 0 };
        foreach (var part in (UIElement[])[stage, list, info, picker, loose, live]) Children.Add(part);
        SizeChanged += (_, _) => { list.Fit(ActualWidth, ActualHeight); Arrange(still: true); };
        // The computer stands in the room above the list of looks.
        picker.SizeChanged += (_, _) => Arrange(still: false);
        // And above the question, however long its name is.
        info.SizeChanged += (_, _) => MakeRoom();
        // The arrow keys move along the row.
        KeyDown += (_, e) => { if (!NameField.IsOpen && Ui.InFront == null && e.Key is VirtualKey.Left or VirtualKey.Right) e.Handled = Step(e.Key == VirtualKey.Left ? -1 : 1); };
        // In the list they go up and down, wherever the keyboard is in the window.
        window.Content.PreviewKeyDown += (_, e) =>
        {
            if (!IsLoaded || e.Key is not (VirtualKey.Up or VirtualKey.Down) || !CanPress || Ui.InFront != null) return;
            e.Handled = true;
            list.Step(e.Key == VirtualKey.Up ? -1 : 1);
        };
        model.Viewer.Changed += Update;
        model.Wallpapers.Changed += Update;
        model.Host.Changed += Update;
        if (model.Account != null) model.Account.Changed += Update;
        Update();
    }

    Viewer Viewer => model.Viewer;
    /// A page of the first start, instead of the computers. What is open stays there, whatever else there is to ask.
    FirstPage? First => Viewer.Pressed == null ? model.First : null;
    Device[] Shown => First == null ? Viewer.Devices : [];
    /// Signed in, can be opened, and nothing else to open yet.
    bool IsReady => model.Account?.IsActive == true && model.Host.IsOn;
    /// Windows Hello asks for this PC's key, for the sign-in that was started before.
    bool IsHelloBusy => model.Account?.IsPreparing == true;
    int Index => Row.InFront(Shown, Viewer.Pressed?.Id, chosen, device => device.Id, device => device is { IsPaired: true, IsReachable: true });
    public Device? Device => Shown.Length == 0 ? null : Shown[Index];
    public bool IsBusy => Viewer.Opening != null || Viewer.Session != null || inside;
    public bool IsInside => session != null;

    /// With fewer than two computers there is nothing to list.
    public bool HasChoice => Shown.Length > 1;
    public bool IsList => model.Settings.HomeIsList && HasChoice;
    bool CanPress => rows && list.IsHitTestVisible && window.Page == Page.Home && !NameField.IsOpen;

    public void SwitchStyle()
    {
        model.Settings.HomeIsList = !model.Settings.HomeIsList;
        model.Settings.Save();
        Update();
    }

    /// Closes the open computer, or gives up on opening one.
    public void CloseControls() => (live.Children.FirstOrDefault() as SessionView)?.Uncover();
    public void OfferTips() => (live.Children.FirstOrDefault() as SessionView)?.OfferTips();
    public void Leave() { Viewer.Session?.Leave(); if (Viewer.Opening != null) Viewer.Cancel(); }

    /// Nothing else comes to the front while one is being opened or is open.
    void Choose(string id) { if (!IsBusy) chosen = id; }
    void Open(Device device)
    {
        if (IsHelloBusy) return;
        Choose(device.Id);
        Viewer.Open(device);
    }
    void Rename(Device device, string typed)
    {
        Choose(device.Id);
        Viewer.Rename(device, typed);
    }
    void Remove(Device device) => window.Confirm($"Remove {device.Name}?", "To open it again, pair with it again.", "Remove", () => Viewer.Remove(device));

    /// Signing in on both is the easy way. Pairing stays for whoever wants no account.
    bool WantsSignIn(Device device) => !device.IsPaired && model.Account is { IsActive: false };
    static bool CanRemove(Device device) => device is { IsPaired: true, IsOwnPair: true, IsReachable: false };
    string State(Device device) => !device.IsReachable ? model.Account?.IsActive == true ? "Offline" : "Not on this network" : !device.IsPaired ? "New" : device.Address == null ? "Ready, over the internet" : "Ready";

    // MARK: The list

    /// A row does what the button on the stage does.
    void Press(Device device)
    {
        if (!CanPress || !device.IsReachable) return;
        if (WantsSignIn(device)) window.SignIn(); else Open(device);
    }

    (string, Action, bool)[] Actions(Device device)
    {
        var all = new List<(string, Action, bool)>();
        if (device.IsPaired) all.Add(("Rename", () => { if (CanPress) list.Rename(device.Id, typed => Rename(device, typed), Update); }, false));
        if (WantsSignIn(device)) all.Add(("Pair without an account", () => { if (CanPress) Open(device); }, false));
        all.Add(("Change look", () => { if (CanPress) { Choose(device.Id); window.Go(Page.Look); } }, false));
        if (CanRemove(device)) all.Add(("Remove", () => Remove(device), true));
        return [.. all];
    }

    /// Says where the pictures begin to move, when they leave their rows.
    Dictionary<string, (Point Middle, double Width)>? ShowRows()
    {
        var now = IsList && !IsBusy && window.Page != Page.Look;
        var isHome = !IsBusy && window.Page == Page.Home;
        // Also while it doesn't show, so that its pictures are there when it does.
        if (HasChoice) list.Show(Shown, device => new(State(device), Viewer.ProblemOf(device)?.Words, !device.IsReachable ? null : WantsSignIn(device) ? "Sign in" : device.IsPaired ? "Open" : "Pair"),
            device => model.Wallpapers.On(device.Id, device.Runs), isHome && IsList ? Viewer.LooseProblem : null);
        loose.Show(isHome && !IsList ? Viewer.LooseProblem : null);
        var changes = now != rows;
        rows = now;
        Dictionary<string, (Point, double)>? from = null;
        if (changes && !now)
        {
            glides++;
            if (arrived)
            {
                // They may have been scrolled since they arrived.
                if (list.Visibility == Visibility.Visible) places = list.Places(this);
                from = places;
                arrived = list.HasPictures = false;
                stage.Opacity = 1;
            }
        }
        ShowList(now && window.Page == Page.Home, fades: changes);
        if (now && !arrived && list.Visibility == Visibility.Visible && ActualWidth > 0)
        {
            UpdateLayout();
            places = list.Places(this);
        }
        if (changes && now) Arrive();
        if (rows && Viewer.Problem is { } problem && !ReferenceEquals(said, problem)) Ui.Say(list.Voice, (said = problem).Spoken);
        return from;
    }

    /// The words of the list come when the pictures have almost arrived. While it doesn't show, nothing in it can have the keyboard.
    async void ShowList(bool show, bool fades)
    {
        if (show == listShows) return;
        listShows = show;
        var own = ++listChanges;
        list.IsHitTestVisible = false;
        if (show)
        {
            var wait = justLeft ? 500 : 200;
            list.Visibility = Visibility.Visible;
            Motion.To(list, "Opacity", 1, (0, 0, 0.58, 1, 250), !fades, start: 0, wait);
            if (fades) await Task.Delay(Theme.IsStill && !justLeft ? 0 : wait);
            if (own == listChanges) list.IsHitTestVisible = true;
            return;
        }
        if (fades) Motion.To(list, "Opacity", 0, (0, 0, 0.58, 1, 150));
        await Task.Delay(Theme.IsStill ? 0 : 300);
        if (own != listChanges) return;
        list.Visibility = Visibility.Collapsed;
        list.Leave();
    }

    /// The stage brings the pictures to their rows. A moment after they stopped, the rows have their own.
    async void Arrive()
    {
        var own = ++glides;
        // When the app starts there is no way to go.
        if (ActualWidth > 0) await Task.WhenAll(Task.Delay(Theme.IsStill ? 0 : justLeft ? 950 : 650), turn);
        await list.Ready;
        if (own != glides) return;
        arrived = list.HasPictures = true;
        stage.Opacity = 0;
    }

    bool Step(int by)
    {
        var next = Index + by;
        if (IsBusy || IsList || window.Page != Page.Home || next < 0 || next >= Shown.Length) return false;
        chosen = Shown[next].Id;
        Update();
        return true;
    }

    public void Update()
    {
        var device = Device;
        isOwn = First != null || IsReady;
        empty.Show(isOwn ? own : DeviceLook.Fallback with { Finish = "ceramic" }, null);
        // There is nothing left to give a look to.
        if (window.Page == Page.Look && device == null) window.Page = Page.Home;
        foreach (var gone in props.Keys.Except(Shown.Select(one => one.Id)).ToArray())
        {
            stage.Children.Remove(props[gone]);
            props.Remove(gone);
        }
        foreach (var one in Shown)
        {
            if (!props.TryGetValue(one.Id, out var prop))
            {
                var id = one.Id;
                prop = props[id] = new Prop(() => { Choose(id); Update(); });
                stage.Children.Add(prop);
            }
            prop.Show(one.Look, model.Wallpapers.On(one.Id, one.Runs));
            AutomationProperties.SetName(prop, one.Name);
        }
        if (device == null && !stage.Children.Contains(empty)) stage.Children.Add(empty);
        else if (device != null) stage.Children.Remove(empty);

        Follow(device);
        if (Viewer.Problem == null) said = null;
        var from = ShowRows();
        Arrange(still: false, from, wasList != IsList ? Motion.Glide : null);
        wasList = IsList;
        Words(device);
        window.Layout();
    }

    /// Turns the computer to face you while it is being opened, goes in when it is open, and comes back out.
    void Follow(Device? device)
    {
        if (opening != Viewer.Opening)
        {
            opening = Viewer.Opening;
            if (opening != null && device != null)
            {
                chosen = device.Id;
                window.Page = Page.Home;
                turn = props[device.Id].Face(device.Look);
            }
            else if (Viewer.Session == null && device != null) turn = props[device.Id].TurnBack();
        }
        if (session == Viewer.Session) return;
        session = Viewer.Session;
        waits = false;
        if (session != null) GoIn(session);
        else
        {
            inside = false;
            Rest();
            window.LeaveFullScreen();
            live.Show(null, () => null);
            if (device != null) turn = props[device.Id].TurnBack();
        }
    }

    async void Rest()
    {
        justLeft = true;
        await Task.Delay(500);
        justLeft = false;
    }

    async void GoIn(RemoteSession own)
    {
        var view = new SessionView(own, window, model.Window) { Opacity = 0, IsHitTestVisible = false };
        live.Show(own, () => view, isStill: true);
        await turn;
        if (session != own) return;
        inside = true;
        Update();
        var arrived = Task.Delay(Theme.IsStill ? 0 : 520);
        for (var i = 0; session == own && !own.HasPicture; i++)
        {
            // Usually it comes before anyone could read this.
            if (i == 30) { waits = true; Update(); }
            await Task.Delay(30);
        }
        if (session == own && waits) { waits = false; Update(); }
        await arrived;
        if (session != own) return;
        Motion.Fade(view, true, (0, 0, 0.58, 1, 350));
        view.OfferTips();
    }

    // MARK: The stage

    /// Room for the line about a wrong PIN is there from the start, so the computer doesn't move when it comes.
    void MakeRoom()
    {
        if (Viewer.Opening == null) return;
        var line = Viewer.Stage == OpeningStep.Pin && Viewer.Question is not PinQuestion.Wrong ? 6 + 18 * Theme.TextScale : 0;
        var now = info.ActualHeight + info.Margin.Bottom + line;
        if (now <= taken) return;
        taken = now;
        Arrange(still: false);
    }

    /// `from`: where pictures begin that were in their rows.
    void Arrange(bool still, Dictionary<string, (Point Middle, double Width)>? from = null, (double, double, double, double, int)? curve = null)
    {
        var (width, height) = (ActualWidth, ActualHeight);
        if (width == 0) return;
        if (Viewer.Pressed == null) taken = 0;
        // Its foot is at about 0.95 of the room.
        var room = Math.Min(height - 176, (height - taken - 8) / 0.95);
        var wide = Math.Max(Math.Min(width * 0.62, room * 1.28), 1);
        var box = new Size(wide, wide * 0.8);
        var center = new Point(width / 2, room / 2 + box.Height * 0.04);
        var picking = window.Page == Page.Look;
        // Between the bar of the window and the list. In a small window that is little.
        const double top = 48;
        var above = Math.Max(height - picker.Margin.Bottom - picker.ActualHeight - top, 1);
        var small = Math.Clamp(above / (box.Height * 0.9), 0.3, 0.72);
        var up = picking ? top + above / 2 - center.Y : 0;

        foreach (var prop in props.Values.Append(empty)) prop.Fit(box, center);
        empty.Move((0, 0, 1, isOwn ? 1 : 0.45), true);
        for (var i = 0; i < Shown.Length; i++)
        {
            var device = Shown[i];
            var (prop, place) = (props[device.Id], i - Index);
            var (front, next) = (place == 0, Math.Abs(place) == 1 && !IsBusy && !IsList && window.Page == Page.Home);
            var faint = device.IsReachable ? 1 : 0.45;
            (double, double, double, double)? start = from != null && from.TryGetValue(device.Id, out var row) ? InRow(row, faint) : null;
            // In a list everybody has a row, and only the one in front leaves it.
            if (IsList && (rows || !front))
            {
                // Nobody sees them there now. When they leave, they begin where the row is then.
                if (!arrived) prop.Move(places.TryGetValue(device.Id, out var to) ? InRow(to, rows ? faint : 0) : (0, 0, 0.36, 0), still, start, curve);
            }
            else if (front) prop.Move((0, up, picking ? small : 1, 1), still, start, curve);
            else prop.Move((place * box.Width * 0.6, box.Height * 0.1, 0.36, next ? 0.62 : 0), still, start, curve);
            Canvas.SetZIndex(prop, front ? 1 : 0);
            (prop.IsHitTestVisible, prop.IsTabStop) = (next, next);
        }
        (double, double, double, double) InRow((Point Middle, double Width) row, double opacity) => (row.Middle.X - center.X, row.Middle.Y - center.Y, row.Width / box.Width, opacity);

        // Where it is once the computer faces you.
        var look = Device?.Look ?? DeviceLook.Fallback;
        var screen = DeviceArt.Screen(look);
        screen.Y += DeviceArt.Shift(look, DeviceArt.Frames - 1);
        var target = new Point(center.X + (screen.X + screen.Width / 2 - 0.5) * box.Width, center.Y + (screen.Y + screen.Height / 2 - 0.5) * box.Height);
        var zoom = inside ? Math.Max(width / (screen.Width * box.Width), height / (screen.Height * box.Height)) : 1;
        (camera.CenterX, camera.CenterY) = (target.X, target.Y);
        foreach (var (path, value) in ((string, double)[])[("ScaleX", zoom), ("ScaleY", zoom), ("TranslateX", inside ? width / 2 - target.X : 0), ("TranslateY", inside ? height / 2 - target.Y : 0)])
            Motion.To(camera, path, value, Motion.Dive, still);
    }

    // MARK: Name and button

    void Words(Device? device)
    {
        var page = window.Page;
        // Leave the name alone while they type it.
        if (NameField.IsOpen && page == Page.Home && !IsBusy && device != null && device.Id == named) return;
        if (waits && session is { } own) info.Show((own, waits), () => Waiting(own), from: 0);
        else if (inside || page is Page.Settings or Page.Help or Page.Licences || rows) info.Show(null, () => null);
        else if (IsBusy) info.Show((device?.Name, Viewer.Stage, Viewer.Question, Viewer.CodeCheck, Viewer.Session == null), () => Panel(device?.Name ?? ""));
        else if (page != Page.Home) info.Show(null, () => null);
        else if (device != null)
        {
            // The button that was pressed there goes away, and Windows would give the keyboard to a computer at the side.
            var isAnswered = info.Children.FirstOrDefault() is OpenThisPcWords;
            info.Show((device, Viewer.ProblemOf(device), model.Account?.IsActive, IsHelloBusy), () => Label(device, isAnswered), from: -8);
        }
        else if (First is { } first)
        {
            info.Show(first, () => first == FirstPage.Welcome ? new WelcomeWords(model.Account!, window.ComeForward) : new OpenThisPcWords(model.Host, () => { model.SkipQuestion(); Update(); }), from: -8);
            (info.Children.FirstOrDefault() as WelcomeWords)?.Refresh();
            (info.Children.FirstOrDefault() as OpenThisPcWords)?.Refresh();
        }
        else if (IsReady) info.Show("ready", Ready, from: -8);
        else info.Show((model.Host.IsChosen, model.Host.IsOn, model.Account?.IsActive), Nothing, from: -8);

        if (page == Page.Look && device != null && !IsBusy)
        {
            picker.Show((device, model.Wallpapers.IsOn, model.Wallpapers.HasSwitches), () => new LookPicker(device, model.Wallpapers, look => Viewer.SetLook(device, look), () => window.Go(Page.Home)), from: 40, isStill: picker.Children.Count > 0);
            // Not made again for this, or the switch would lose the keyboard while it moves.
            (picker.Children.FirstOrDefault() as LookPicker)?.Light(model.Wallpapers.On(device.Id, device.Runs));
        }
        else picker.Show(null, () => null);
    }

    /// `takesKeyboard`: its main button has the keyboard from the start.
    UIElement Label(Device device, bool takesKeyboard)
    {
        var problem = Viewer.ProblemOf(device);
        // "Ready", or in its place what went wrong.
        var state = Ui.Text(problem?.Words ?? State(device), Theme.Body, problem == null ? Theme.Soft : Theme.Accent, maxWidth: 420).With(new Thickness(0, 3, 0, 18));
        // Once, however often the page is made again.
        if (problem != null) state.Loaded += (_, _) => { if (!ReferenceEquals(said, problem)) Ui.Say(state, (said = problem).Spoken); };
        var open = Ui.Primary(problem?.CanTryAgain == true ? "Try again" : device.IsPaired ? "Open" : "Pair", () => Open(device)).On(VirtualKey.Enter);
        open.IsEnabled = device.IsReachable && !IsHelloBusy;
        if (takesKeyboard) open.Loaded += (_, _) => open.Focus(FocusState.Programmatic);
        named = device.Id;
        FrameworkElement name = device.IsPaired ? new NameField(device.Name, $"Rename {device.Name}", 28, typed => Rename(device, typed), Update)
            : Ui.Line(device.Name, 28, null, FontWeights.SemiBold).With(across: HorizontalAlignment.Center);
        AutomationProperties.SetHeadingLevel(name, Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level1);
        if (WantsSignIn(device))
        {
            var pair = Ui.Link("Pair without an account", () => Open(device));
            pair.IsEnabled = !IsHelloBusy;
            return Ui.Column(0, name, state, Ui.Primary("Sign in", window.SignIn).On(VirtualKey.Enter), pair);
        }
        var remove = CanRemove(device) ? Ui.Link("Remove", () => Remove(device)) : null;
        return Ui.Column(0, name, state, open, remove);
    }

    static UIElement Ready()
    {
        const string title = "This PC is ready", next = "Now sign in on your phone or another computer.";
        var (page, note) = (Ui.Column(0, Ui.Title(title)), Ui.Note(next));
        page.Children.Add(note);
        page.MinHeight = Ui.PageHeight;
        note.Loaded += (_, _) => Ui.Say(note, $"{title}. {next}");
        return page;
    }

    UIElement Nothing()
    {
        var (isOn, account) = (model.Host.IsOn, model.Account);
        var help = account is null or { IsActive: true } && model.Host.IsChosen && !isOn ? "Your devices may not reach this PC right now. Settings says why."
            : account == null
            ? isOn ? "This PC is ready to be opened. Go to your other computer and click Pair there."
                : "Want to open this PC from another computer? Turn it on in Settings.\nWant to open another computer? Do the same on that one."
            : !account.IsActive ? "Sign in on each of your devices. They find each other by themselves."
            : "On the computer you want to open, sign in and turn on\n“Let my devices open this computer” in Settings.";
        var button = account is { IsActive: false } ? Ui.Primary("Sign in", window.SignIn) : !isOn ? Ui.Primary("Settings", () => window.Go(Page.Settings)) : null;
        return Ui.Column(0, Ui.Text("No computers yet", 28, null, FontWeights.SemiBold), Ui.Text(help, 15, Theme.Soft, maxWidth: 460).With(new Thickness(0, 3, 0, 18)), button);
    }

    /// The way out until there is a picture, which has one of its own.
    static Border Waiting(RemoteSession own) => new()
    {
        Background = Theme.Panel, CornerRadius = new CornerRadius(18), Padding = new Thickness(24, 16, 24, 8), HorizontalAlignment = HorizontalAlignment.Center,
        Child = Ui.Column(6, Ui.Busy(), Ui.Text($"Waiting for {own.Name}'s screen", 15), Ui.Link("Leave", own.Leave)),
    };

    // MARK: Windows Hello and PIN

    /// Which computer the question is about. The name is never cut: two lines are enough for the longest, and text that Windows makes
    /// bigger gets smaller again until it fits on two, but not smaller than normal.
    static TextBlock Title(string words)
    {
        const double normal = 15, wide = 420;
        var title = Ui.Text(words, normal, null, FontWeights.SemiBold, wide);
        title.TextWrapping = TextWrapping.Wrap;
        AutomationProperties.SetHeadingLevel(title, Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level1);
        if (Theme.TextScale <= 1) return title;
        title.IsTextScaleFactorEnabled = false;
        for (var size = normal * Theme.TextScale; ; size--)
        {
            title.FontSize = Math.Max(size, normal);
            title.Measure(new Size(wide, double.PositiveInfinity));
            // A line is about 1.35 of the size.
            if (size <= normal || title.DesiredSize.Height < title.FontSize * 3.2) return title;
        }
    }

    UIElement Panel(string name)
    {
        var cancel = Ui.Link("Cancel", Viewer.Cancel).On(VirtualKey.Escape);
        if (Viewer.Session != null) return new Grid();
        if (Viewer.Stage == OpeningStep.Pin)
        {
            var wrong = Viewer.Question is PinQuestion.Wrong { Left: var left } ? NameWords.Wrong(left) : null;
            return Ui.Column(6, Title(NameWords.Pin(name)), Ui.Problem(wrong), new PinField(NameWords.Pin(name), pin => Viewer.AnswerPin(new PinAnswer.Pin(pin)), wrong).With(new Thickness(0, 6, 0, 6)),
                Ui.Across(0, Ui.Link("Use Windows Hello", () => Viewer.AnswerPin(new PinAnswer.Biometric())), cancel).With(across: HorizontalAlignment.Center));
        }
        // The card with the code has its own way out.
        if (Viewer.CodeCheck != null) return new Grid();
        if (Viewer.Stage == OpeningStep.Hello)
        {
            var icon = new FontIcon { Glyph = "\uE928", FontSize = 42, Foreground = Theme.Soft, IsTextScaleFactorEnabled = false };
            AutomationProperties.SetAccessibilityView(icon, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
            // Windows doesn't let an app take its question away. A new computer has no PIN yet.
            var note = Viewer.HasPin && Viewer.Pressed?.IsPaired == true ? Ui.Text("To use your Tiptop PIN instead, close the Windows Hello window.", Theme.Small, Theme.Soft, maxWidth: 420).With(new Thickness(0, 4, 0, 0)) : null;
            return Step(icon, Title(NameWords.Hello(name)), note, cancel);
        }
        return Wait(OpeningSteps.Waiting(Viewer.Stage), cancel);
    }

    /// Below the computer that opens: what happens right now, and the way out. The words are at the same place in every step.
    static StackPanel Step(FrameworkElement sign, TextBlock words, TextBlock? note, Button cancel) => Ui.Column(0,
        new Grid { Height = 52, Children = { sign.With(across: HorizontalAlignment.Center, down: VerticalAlignment.Center) } }, words, note, cancel.With(new Thickness(0, 8, 0, 0)));

    /// Most computers answer before anybody has to read anything, so for a second it shows nothing. Esc works at once.
    static Grid Wait(string words, Button cancel)
    {
        var title = Title(words);
        return Ui.Later(Step(Ui.Busy(), title, null, cancel), title, words, cancel);
    }
}

/// A computer standing there: its picture with a soft shadow. Turns to face you.
sealed partial class Prop : Button
{
    readonly Image image = new() { Stretch = Stretch.Uniform };
    /// When something else is on its screen, the picture with that comes in on top.
    readonly Image next = new() { Stretch = Stretch.Uniform, Opacity = 0 };
    readonly Ellipse shadow = new() { Fill = Theme.Shadow };
    /// All of the above. It gets paler at the side, and the ring doesn't.
    readonly Canvas computer;
    readonly Border ring = new() { BorderBrush = Theme.Accent, Visibility = Visibility.Collapsed, IsHitTestVisible = false };
    readonly CompositeTransform place;
    WriteableBitmap[] frames = [];
    DeviceLook? look;
    Lit? lit;
    WriteableBitmap? resting;
    /// Whose pictures `frames` are.
    DeviceLook? turning;
    int frame, play;
    /// The middle of the shadow, as a fraction of the picture's height.
    double floor = Floor.Shadow(null);
    /// How much lower everything is drawn, in the same measure.
    double shift;
    (double X, double Y, double Scale, double Opacity)? moved;
    Bounds outline = Bounds.Usual;

    public Prop(Action pressed)
    {
        // No press effect: the picture itself moves.
        Style = null;
        Template = Ui.PlainTemplate;
        // Windows' own ring has square corners when it is further in than the button's edge.
        (Background, Padding, UseSystemFocusVisuals) = (Theme.Clear, new Thickness(0), false);
        RegisterPropertyChangedCallback(FocusStateProperty, (_, _) => ring.Visibility = FocusState == FocusState.Keyboard ? Visibility.Visible : Visibility.Collapsed);
        (HorizontalContentAlignment, VerticalContentAlignment) = (HorizontalAlignment.Stretch, VerticalAlignment.Stretch);
        computer = new Canvas { Children = { shadow, image, next } };
        Content = new Canvas { Children = { computer, ring } };
        place = Motion.Transform(this);
        Click += (_, _) => pressed();
    }

    public void Fit(Size box, Point center)
    {
        (Width, Height, image.Width, image.Height, next.Width, next.Height) = (box.Width, box.Height, box.Width, box.Height, box.Width, box.Height);
        // Wider than on the Mac, because this one is a gradient and not a blurred shape.
        (shadow.Width, shadow.Height) = (box.Width * 1.05, box.Height * 0.36);
        Canvas.SetLeft(shadow, (box.Width - shadow.Width) / 2);
        Ground();
        Canvas.SetLeft(this, center.X - box.Width / 2);
        Canvas.SetTop(this, center.Y - box.Height / 2);
        Ring();
    }

    /// The keyboard's ring goes around the computer, not around its whole picture. It gets smaller together with the picture, so here it is larger.
    void Ring()
    {
        if (double.IsNaN(Height) || moved is not { } at) return;
        var space = 3 / at.Scale;
        (ring.Width, ring.Height) = (Width * outline.Width + 2 * space, Height * outline.Height + 2 * space);
        (ring.BorderThickness, ring.CornerRadius) = (new Thickness(2 / at.Scale), new CornerRadius(Theme.Corner.Inner / at.Scale));
        Canvas.SetLeft(ring, Width * outline.X - space);
        Canvas.SetTop(ring, Height * (outline.Y + shift) - space);
    }

    /// Both belong to the picture that shows, so they move along with the turn.
    void Stand(DeviceLook on, int step)
    {
        (floor, shift) = (DeviceArt.Shadow(on, step), DeviceArt.Shift(on, step));
        // Before it has a place on the stage there is no height yet.
        if (!double.IsNaN(Height)) Ground();
    }

    void Ground()
    {
        Canvas.SetTop(image, Height * shift);
        Canvas.SetTop(next, Height * shift);
        Canvas.SetTop(shadow, Height * (floor + shift) - shadow.Height / 2);
    }

    void Turn(int step)
    {
        image.Source = frames[frame = step];
        if (turning != null) Stand(turning, step);
    }

    /// From where it is, or from `start`.
    public void Move((double X, double Y, double Scale, double Opacity) to, bool still, (double X, double Y, double Scale, double Opacity)? start = null, (double, double, double, double, int)? curve = null)
    {
        if (moved == to && start == null) return;
        still |= moved == null && start == null;
        moved = to;
        Ring();
        var way = curve ?? Motion.Settle;
        Motion.To(place, "TranslateX", to.X, way, still, start?.X);
        Motion.To(place, "TranslateY", to.Y, way, still, start?.Y);
        Motion.To(place, "ScaleX", to.Scale, way, still, start?.Scale);
        Motion.To(place, "ScaleY", to.Scale, way, still, start?.Scale);
        Motion.To(computer, "Opacity", to.Opacity, way, still, start?.Opacity);
    }

    /// With nothing on it the screen is dark. A wallpaper that comes later fades in together with its bar.
    public async void Show(DeviceLook now, Lit? shows)
    {
        if (now == look && shows == lit) return;
        var isSame = now == look;
        (look, lit) = (now, shows);
        await Rest(fades: isSame);
    }

    async Task Rest(bool fades)
    {
        if (look is not { } now) return;
        var shows = lit;
        var picture = await DeviceArt.Still(now, shows);
        // It turns, or something newer is on its way.
        if (frames.Length > 0 || now != look || shows != lit) return;
        fades &= resting != null;
        // The old one stays underneath until the new one covers it.
        image.Source = fades ? resting : picture;
        Stand(now, 0);
        if (fades) next.Source = picture;
        Motion.To(next, "Opacity", fades ? 1 : 0, Motion.Light, !fades, start: 0);
        resting = picture;
        if (await DeviceArt.Thumbnail(now, shows) is not { } small || now != look) return;
        outline = DeviceArt.Outline(now, small);
        Ring();
    }

    public async Task Face(DeviceLook now)
    {
        var own = ++play;
        var loaded = await DeviceArt.Turn(now, lit);
        if (own != play || loaded.Length != DeviceArt.Frames) return;
        (frames, turning) = (loaded, now);
        Turn(0);
        Motion.To(next, "Opacity", 0, Motion.Light, still: true);
        await Play(own, Theme.IsStill ? null : 1);
    }

    public async Task TurnBack()
    {
        var own = ++play;
        await Play(own, Theme.IsStill ? null : -1);
        if (own != play) return;
        // Tens of megabytes; not needed while idle.
        frames = [];
        await Rest(fades: false);
    }

    /// `by`: null jumps to the front.
    async Task Play(int own, int? by)
    {
        if (frames.Length == 0) return;
        if (by == null) { Turn(frames.Length - 1); return; }
        while (own == play && frame + by >= 0 && frame + by < frames.Length)
        {
            await Task.Delay(34);
            if (own == play) Turn(frame + by.Value);
        }
    }
}

/// Pick a shape, then a finish.
sealed partial class LookPicker : UserControl
{
    readonly List<(Image, DeviceLook)> thumbnails = [];
    Lit? lit;

    public LookPicker(Device device, WallpaperModel wallpapers, Action<DeviceLook> pick, Action done)
    {
        lit = wallpapers.On(device.Id, device.Runs);
        var look = device.Look;
        var kinds = Ui.Across(2);
        foreach (var (kind, name, glyph) in ((string, string, string)[])[("desktop", "Screen", "\uE7F4"), ("laptop", "Laptop", "\uE7F8"), ("tower", "Tower", "\uE977")])
        {
            var isOn = kind == look.Kind;
            // The app guesses the kind; this is for when it guessed wrong.
            var button = Ui.Bare(new FontIcon { Glyph = glyph, FontSize = 14, Foreground = isOn ? Theme.Text : Theme.Soft }, () => { if (!isOn && DeviceLook.Shapes(kind) is [var first, ..]) pick(new(kind, first.Id, look.Finish)); }, 9).Named(name);
            (button.Width, button.Height, button.Background) = (36, 26, isOn ? Theme.Fill : Theme.Clear);
            kinds.Children.Add(button);
        }
        // "Done" has room around it for the mouse. Its text ends where the line and the switch below do.
        var top = new Grid { Children = { kinds.With(across: HorizontalAlignment.Left), Ui.Link("Done", done).On(VirtualKey.Enter).On(VirtualKey.Escape).With(new Thickness(0, 0, -11, 0), HorizontalAlignment.Right) } };

        // Six in a row with their names, as on the Mac.
        const int across = 6;
        var all = DeviceLook.Shapes(look.Kind);
        var shapes = new Grid { ColumnSpacing = 4, RowSpacing = 4 };
        for (var i = 0; i < Math.Min(all.Length, across); i++) shapes.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        for (var i = 0; i < all.Length; i += across) shapes.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        foreach (var (id, name) in all)
        {
            var one = look with { Shape = id };
            var isOn = one == look;
            var image = new Image { Stretch = Stretch.Uniform, Height = 46.5 };
            thumbnails.Add((image, one));
            Fill(image, one);
            var button = Ui.Bare(Ui.Column(4, image, Ui.Line(name, 13, isOn ? null : Theme.Soft).With(across: HorizontalAlignment.Center)), () => pick(one), 16).Named(name);
            (button.Padding, button.MinHeight, button.HorizontalAlignment, button.Background) = (new Thickness(4, 0, 4, 0), 85.5, HorizontalAlignment.Stretch, isOn ? Theme.Fill : Theme.Clear);
            var (row, column) = Math.DivRem(shapes.Children.Count, across);
            SetPlace(button, row, column);
            shapes.Children.Add(button);
        }

        var finishes = Ui.Across(14).With(across: HorizontalAlignment.Center);
        foreach (var (id, name, swatch) in DeviceLook.Finishes)
        {
            var dot = new Ellipse { Width = 28, Height = 28, Fill = new SolidColorBrush(swatch), Stroke = Theme.Line, StrokeThickness = 1 };
            var ring = new Border { CornerRadius = new CornerRadius(18), BorderBrush = id == look.Finish ? Theme.Accent : Theme.Clear, BorderThickness = new Thickness(1.5), Padding = new Thickness(2.5), Child = dot };
            var button = Ui.Bare(ring, () => pick(look with { Finish = id }), 18).Named(name);
            ToolTipService.SetToolTip(button, name);
            finishes.Children.Add(button);
        }

        // Which computer it is, one sees above. A screen reader says it.
        this.Named($"Change look, {device.Name}");
        MaxWidth = 720;
        Content = Ui.Lift(new Border
        {
            Background = Theme.Panel, CornerRadius = new CornerRadius(22), Padding = new Thickness(22, 18, 22, 18), Child = Ui.Column(14, top, shapes, finishes, wallpapers.HasSwitches && device.IsPaired ? WallpaperRow(device.Id, wallpapers) : null),
        });
        // A UserControl has no such methods of its own.
        static void SetPlace(FrameworkElement element, int row, int column) { Grid.SetRow(element, row); Grid.SetColumn(element, column); }
    }

    /// For this computer. The one for all is in Settings, and when that is off, this one has nothing to say.
    static UIElement WallpaperRow(string id, WallpaperModel wallpapers)
    {
        const string title = "Real wallpaper";
        var isOn = wallpapers.IsOn;
        FrameworkElement state = isOn ? Ui.Switch(title, wallpapers.IsOnFor(id), on => wallpapers.Set(id, on)) : Ui.Line("Off in Settings", 13, Theme.Soft);
        return Ui.Column(12, Ui.Rule(), new Grid { MinHeight = 26, Children = { Ui.Line(title, 15, isOn ? null : Theme.Soft), state.With(across: HorizontalAlignment.Right) } });
    }

    /// The wallpaper came or went.
    public void Light(Lit? now)
    {
        if (now == lit) return;
        lit = now;
        foreach (var (image, look) in thumbnails) Fill(image, look);
    }

    async void Fill(Image image, DeviceLook look)
    {
        var shows = lit;
        var picture = await DeviceArt.Thumbnail(look, shows);
        if (shows == lit) image.Source = picture;
    }
}
