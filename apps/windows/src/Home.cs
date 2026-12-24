using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Input;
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

/// The owner's computers on a stage, and the way into them.
sealed partial class Home : Grid
{
    readonly AppModel model;
    readonly MainWindow window;
    /// Clear, not empty, so that it notices the pointer between the neighbours.
    readonly Canvas stage = new() { Background = Theme.Clear };
    readonly CompositeTransform camera = new();
    readonly Slot info = new() { VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(24, 0, 24, 40) };
    readonly Slot picker = new() { VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(24, 0, 24, 20) };
    readonly Slot live = new();
    readonly Dictionary<string, Prop> props = [];
    readonly Prop empty;
    string? chosen, opening, named;
    RemoteSession? session;
    /// The camera has gone into the screen.
    bool inside;
    Task turn = Task.CompletedTask;
    /// The computer in front while the pointer holds it down, and where.
    (string Id, Point At)? held;

    public Home(AppModel model, MainWindow window)
    {
        (this.model, this.window) = (model, window);
        stage.RenderTransform = camera;
        empty = new(() => { }) { Opacity = 0.45 };
        AutomationProperties.SetAccessibilityView(empty, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        empty.Show(DeviceLook.Read("desktop-studio-ceramic")!);
        foreach (var part in (UIElement[])[stage, info, picker, live]) Children.Add(part);
        SizeChanged += (_, _) => Arrange(still: true);
        // The arrow keys move along the row.
        KeyDown += (_, e) => { if (!NameField.IsOpen && e.Key is VirtualKey.Left or VirtualKey.Right) e.Handled = Step(e.Key == VirtualKey.Left ? -1 : 1); };
        stage.PointerPressed += (_, e) =>
        {
            Release();
            if (!e.GetCurrentPoint(this).Properties.IsLeftButtonPressed || Under(e) is not { } front) return;
            held = (front.Id, e.GetCurrentPoint(this).Position);
            props[front.Id].Give(true);
        };
        stage.PointerMoved += (_, e) =>
        {
            var at = e.GetCurrentPoint(this).Position;
            // Dragging isn't clicking.
            if (held is { } start && Math.Abs(at.X - start.At.X) + Math.Abs(at.Y - start.At.Y) > 10) Release();
            ShowHand(Under(e) != null);
        };
        stage.PointerReleased += (_, e) =>
        {
            var pressed = held?.Id;
            Release();
            if (Under(e) is { } front && front.Id == pressed) MainAction(front)?.Invoke();
            ShowHand(Under(e) != null);
        };
        stage.PointerExited += (_, _) => { Release(); ShowHand(false); };
        stage.PointerCanceled += (_, _) => Release();
        model.Viewer.Changed += Update;
        model.Host.Changed += Update;
        if (model.Account != null) model.Account.Changed += Update;
        Update();
    }

    Viewer Viewer => model.Viewer;
    int Index
    {
        get
        {
            var found = Array.FindIndex(Viewer.Devices, device => device.Id == chosen);
            return Math.Max(found >= 0 ? found : Array.FindIndex(Viewer.Devices, device => device is { IsPaired: true, IsReachable: true }), 0);
        }
    }
    public Device? Device => Viewer.Devices.Length == 0 ? null : Viewer.Devices[Index];
    public bool IsBusy => Viewer.Opening != null || Viewer.Session != null || inside;
    public bool IsInside => session != null;

    /// Closes the open computer, or gives up on opening one.
    public void Leave() { Viewer.Session?.Leave(); if (Viewer.Opening != null) Viewer.Cancel(); }

    bool Step(int by)
    {
        var next = Index + by;
        if (IsBusy || window.Page != Page.Home || next < 0 || next >= Viewer.Devices.Length) return false;
        chosen = Viewer.Devices[next].Id;
        Update();
        return true;
    }

    public void Update()
    {
        var device = Device;
        foreach (var gone in props.Keys.Except(Viewer.Devices.Select(one => one.Id)).ToArray())
        {
            stage.Children.Remove(props[gone]);
            props.Remove(gone);
        }
        foreach (var one in Viewer.Devices)
        {
            if (!props.TryGetValue(one.Id, out var prop))
            {
                var id = one.Id;
                prop = props[id] = new Prop(() => { chosen = id; Update(); });
                stage.Children.Add(prop);
            }
            prop.Show(one.Look);
            AutomationProperties.SetName(prop, one.Name);
        }
        if (device == null && !stage.Children.Contains(empty)) stage.Children.Add(empty);
        else if (device != null) stage.Children.Remove(empty);

        Follow(device);
        Arrange(still: false);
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
        if (session != null) GoIn(session);
        else
        {
            inside = false;
            window.LeaveFullScreen();
            live.Show(null, () => null);
            if (device != null) turn = props[device.Id].TurnBack();
        }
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
        while (session == own && !own.HasPicture) await Task.Delay(30);
        await arrived;
        if (session == own) Motion.Fade(view, true, (0, 0, 0.58, 1, 350));
    }

    // MARK: Clicking the computer itself

    /// What the main button does now. Null when it can't be pressed.
    Action? MainAction(Device device) => !device.IsPaired && model.Account is { IsActive: false } ? window.SignIn : device.IsReachable ? () => Open(device) : null;
    void Open(Device device) { chosen = device.Id; Viewer.Open(device); }

    /// The computer in front, if the pointer is on it and a click would do something.
    Device? Under(PointerRoutedEventArgs e) =>
        !IsBusy && window.Page == Page.Home && !NameField.IsOpen && Device is { } front && MainAction(front) != null && props[front.Id] is var prop && prop.Has(e.GetCurrentPoint(prop).Position) ? front : null;

    void Release()
    {
        if (held is { } old && props.TryGetValue(old.Id, out var prop)) prop.Give(false);
        held = null;
    }

    void ShowHand(bool hand)
    {
        if (hand != (ProtectedCursor != null)) ProtectedCursor = hand ? InputSystemCursor.Create(InputSystemCursorShape.Hand) : null;
    }

    // MARK: The stage

    void Arrange(bool still)
    {
        var (width, height) = (ActualWidth, ActualHeight);
        if (width == 0) return;
        var room = height - 176;
        var wide = Math.Max(Math.Min(width * 0.62, room * 1.28), 1);
        var box = new Size(wide, wide * 0.8);
        var center = new Point(width / 2, room / 2 + box.Height * 0.04);
        var picking = window.Page == Page.Look;

        foreach (var prop in props.Values.Append(empty)) prop.Fit(box, center);
        empty.Move(0, 0, 1, 0.45, true);
        for (var i = 0; i < Viewer.Devices.Length; i++)
        {
            var (prop, place) = (props[Viewer.Devices[i].Id], i - Index);
            var (front, next) = (place == 0, Math.Abs(place) == 1 && !IsBusy && window.Page == Page.Home);
            if (front) prop.Move(0, picking ? -box.Height * 0.12 : 0, picking ? 0.72 : 1, 1, still);
            else prop.Move(place * box.Width * 0.6, box.Height * 0.1, 0.36, next ? 0.62 : 0, still);
            Canvas.SetZIndex(prop, front ? 1 : 0);
            (prop.IsHitTestVisible, prop.IsTabStop) = (next, next);
            // The button below says and does the same as the one in front.
            AutomationProperties.SetAccessibilityView(prop, next ? Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Content : Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        }

        var screen = DeviceArt.Screen(Device?.Look ?? DeviceLook.Fallback);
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
        if (inside || page == Page.Settings) info.Show(null, () => null);
        else if (IsBusy) info.Show((device?.Name, Viewer.Stage, Viewer.Question, Viewer.CodeCheck, Viewer.Session == null), () => Panel(device?.Name ?? ""));
        else if (page != Page.Home) info.Show(null, () => null);
        else if (device != null) info.Show((device, Viewer.Problem, model.Account?.IsActive), () => Label(device), from: -8);
        else info.Show((Viewer.Problem, model.Host.IsOn, model.Account?.IsActive), Nothing, from: -8);

        if (page == Page.Look && device != null && !IsBusy) picker.Show(device, () => new LookPicker(device, look => Viewer.SetLook(device, look), () => window.Go(Page.Home)), from: 40, isStill: picker.Children.Count > 0);
        else picker.Show(null, () => null);
    }

    UIElement Label(Device device)
    {
        var state = !device.IsReachable ? model.Account?.IsActive == true ? "Offline" : "Not on this network" : !device.IsPaired ? "New" : device.Address == null ? "Ready, over the internet" : "Ready";
        var open = Ui.Primary(device.IsPaired ? "Open" : "Pair", () => MainAction(device)?.Invoke()).On(VirtualKey.Enter);
        open.IsEnabled = MainAction(device) != null;
        named = device.Id;
        FrameworkElement name = device.IsPaired ? new NameField(device.Name, $"Rename {device.Name}", 28, typed => { chosen = device.Id; Viewer.Rename(device, typed); }, Update)
            : Ui.Line(device.Name, 28, null, FontWeights.SemiBold).With(across: HorizontalAlignment.Center);
        AutomationProperties.SetHeadingLevel(name, Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level1);
        // Signing in on both is the easy way. Pairing stays for whoever wants no account.
        if (!device.IsPaired && model.Account is { IsActive: false })
            return Ui.Column(0, Explain(), name, Ui.Text(state, 15, Theme.Soft).With(new Thickness(0, 3, 0, 18)),
                Ui.Primary("Sign in", () => MainAction(device)?.Invoke()).On(VirtualKey.Enter), Ui.Link("Pair without an account", () => Open(device)));
        var remove = device is { IsPaired: true, IsOwnPair: true, IsReachable: false }
            ? Ui.Link("Remove", () => window.Confirm($"Remove {device.Name}?", "To open it again, pair with it again.", "Remove", () => Viewer.Remove(device))) : null;
        return Ui.Column(0, Explain(), name, Ui.Text(state, 15, Theme.Soft).With(new Thickness(0, 3, 0, 18)), open, remove);
    }

    UIElement Nothing()
    {
        var (isOn, account) = (model.Host.IsOn, model.Account);
        var help = account == null
            ? isOn ? "This PC is ready to be opened. Go to your other computer and click Pair there."
                : "Want to open this PC from another computer? Turn it on in Settings.\nWant to open another computer? Do the same on that one."
            : !account.IsActive ? "Sign in on each of your devices. They find each other by themselves."
            : isOn ? "This PC is ready. Sign in on your other devices to open it from there."
                : "On the computer you want to open, sign in and turn on\n“Let my devices open this computer” in Settings.";
        var button = account is { IsActive: false } ? Ui.Primary("Sign in", window.SignIn) : !isOn ? Ui.Primary("Settings", () => window.Go(Page.Settings)) : null;
        return Ui.Column(0, Explain(), Ui.Text("No computers yet", 28, null, FontWeights.SemiBold), Ui.Text(help, 15, Theme.Soft, maxWidth: 460).With(new Thickness(0, 3, 0, 18)), button);
    }

    TextBlock? Explain() => Ui.Problem(Viewer.Problem)?.With(new Thickness(0, 0, 0, 10)) is { } text ? Limit(text) : null;
    static TextBlock Limit(TextBlock text) { text.MaxWidth = 420; return text; }

    // MARK: Windows Hello and PIN

    UIElement Panel(string name)
    {
        var cancel = Ui.Link("Cancel", Viewer.Cancel).On(VirtualKey.Escape);
        if (Viewer.Session != null) return new Grid();
        if (Viewer.Stage == Viewer.Step.Pin)
        {
            var title = Viewer.Question is PinQuestion.Wrong wrong ? wrong.Left == 1 ? "Wrong PIN. 1 try left." : $"Wrong PIN. {wrong.Left} tries left." : "Enter your PIN";
            return Ui.Column(6, Ui.Text(title, 15, null, FontWeights.SemiBold), new PinField("Your PIN", pin => Viewer.AnswerPin(new PinAnswer.Pin(pin))).With(new Thickness(0, 6, 0, 6)),
                Ui.Across(0, Ui.Link("Use Windows Hello", () => Viewer.AnswerPin(new PinAnswer.Biometric())), cancel).With(across: HorizontalAlignment.Center));
        }
        if (Viewer.Stage == Viewer.Step.Hello && Viewer.CodeCheck == null)
        {
            var icon = new FontIcon { Glyph = "\uE928", FontSize = 42, Foreground = Theme.Soft };
            AutomationProperties.SetAccessibilityView(icon, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
            return Ui.Column(6, icon, Ui.Text($"Windows Hello to open {name}", 15, null, FontWeights.SemiBold).With(new Thickness(0, 4, 0, 0)),
                // Windows doesn't let an app take its question away.
                Viewer.HasPin ? Ui.Text("To use your Tiptop PIN instead, close the Windows Hello window.", 13, Theme.Soft) : null, cancel);
        }
        return Ui.Column(6, Ui.Busy(), cancel.With(new Thickness(0, 4, 0, 0)));
    }
}

/// A computer standing there: its picture with a soft shadow. Turns to face you.
sealed partial class Prop : Button
{
    readonly Image image = new() { Stretch = Stretch.Uniform };
    readonly Ellipse shadow = new() { Fill = Theme.Shadow };
    readonly CompositeTransform place;
    WriteableBitmap[] frames = [];
    DeviceLook? look;
    int frame, play;
    (double, double, double, double)? moved;

    public Prop(Action pressed)
    {
        // No press effect: the picture itself moves.
        Style = null;
        Template = Ui.PlainTemplate;
        (Background, Padding, FocusVisualPrimaryBrush, FocusVisualSecondaryBrush) = (Theme.Clear, new Thickness(0), Theme.Accent, Theme.Clear);
        (HorizontalContentAlignment, VerticalContentAlignment) = (HorizontalAlignment.Stretch, VerticalAlignment.Stretch);
        Content = new Canvas { Children = { shadow, image } };
        place = Motion.Transform(this);
        Click += (_, _) => pressed();
    }

    public void Fit(Size box, Point center)
    {
        (Width, Height, image.Width, image.Height) = (box.Width, box.Height, box.Width, box.Height);
        // Wider than on the Mac, because this one is a gradient and not a blurred shape.
        (shadow.Width, shadow.Height) = (box.Width * 1.05, box.Height * 0.36);
        Canvas.SetLeft(shadow, (box.Width - shadow.Width) / 2);
        Canvas.SetTop(shadow, box.Height * 0.895 - shadow.Height / 2);
        Canvas.SetLeft(this, center.X - box.Width / 2);
        Canvas.SetTop(this, center.Y - box.Height / 2);
    }

    public void Move(double x, double y, double scale, double opacity, bool still)
    {
        if (moved == (x, y, scale, opacity)) return;
        still |= moved == null;
        moved = (x, y, scale, opacity);
        Motion.To(place, "TranslateX", x, Motion.Settle, still);
        Motion.To(place, "TranslateY", y, Motion.Settle, still);
        Motion.To(place, "ScaleX", scale, Motion.Settle, still);
        Motion.To(place, "ScaleY", scale, Motion.Settle, still);
        Motion.To(this, "Opacity", opacity, Motion.Settle, still);
    }

    /// It gives a little under the press.
    public void Give(bool down)
    {
        if (moved is not { } now || down && Theme.IsStill) return;
        foreach (var path in (string[])["ScaleX", "ScaleY"]) Motion.To(place, path, now.Item3 * (down ? 0.99 : 1), (0, 0, 0.58, 1, 150));
    }

    /// Whether the computer itself is there, and not the air around it.
    public bool Has(Point at)
    {
        if (image.Source is not WriteableBitmap picture || at.X < 0 || at.Y < 0 || at.X >= Width || at.Y >= Height) return false;
        var (x, y) = ((int)(at.X / Width * picture.PixelWidth), (int)(at.Y / Height * picture.PixelHeight));
        return picture.PixelBuffer.GetByte((uint)((y * picture.PixelWidth + x) * 4 + 3)) > 127;
    }

    public async void Show(DeviceLook now)
    {
        if (now == look) return;
        look = now;
        var picture = await DeviceArt.Still(now);
        if (now == look && frames.Length == 0) image.Source = picture;
    }

    public async Task Face(DeviceLook now)
    {
        var own = ++play;
        var loaded = await DeviceArt.Turn(now);
        if (own != play || loaded.Length != DeviceArt.Frames) return;
        (frames, frame) = (loaded, 0);
        await Play(own, Theme.IsStill ? null : 1);
    }

    public async Task TurnBack()
    {
        var own = ++play;
        await Play(own, Theme.IsStill ? null : -1);
        if (own != play) return;
        // Tens of megabytes; not needed while idle.
        frames = [];
        if (look != null) image.Source = await DeviceArt.Still(look);
    }

    /// `by`: null jumps to the front.
    async Task Play(int own, int? by)
    {
        if (frames.Length == 0) return;
        if (by == null) { image.Source = frames[frame = frames.Length - 1]; return; }
        while (own == play && frame + by >= 0 && frame + by < frames.Length)
        {
            await Task.Delay(34);
            if (own == play) image.Source = frames[frame += by.Value];
        }
    }
}

/// Pick a shape, then a finish.
sealed partial class LookPicker : UserControl
{
    public LookPicker(Device device, Action<DeviceLook> pick, Action done)
    {
        var look = device.Look;
        var kinds = Ui.Across(2);
        foreach (var (kind, name, glyph) in ((string, string, string)[])[("desktop", "Screen", "\uE7F4"), ("laptop", "Laptop", "\uE7F8"), ("tower", "Tower", "\uE977")])
        {
            var isOn = kind == look.Kind;
            // The app guesses the kind; this is for when it guessed wrong.
            var button = Ui.Bare(new FontIcon { Glyph = glyph, FontSize = 14, Foreground = isOn ? Theme.Text : Theme.Soft }, () => { if (!isOn) pick(new(kind, DeviceLook.Shapes(kind)[0].Id, look.Finish)); }, 9).Named(name);
            (button.Width, button.Height, button.Background) = (36, 26, isOn ? Theme.Fill : Theme.Clear);
            kinds.Children.Add(button);
        }
        var top = new Grid { Children = { Ui.Line($"Look for {device.Name}", 15, null, FontWeights.SemiBold), kinds.With(across: HorizontalAlignment.Center), Ui.Link("Done", done).On(VirtualKey.Enter).With(across: HorizontalAlignment.Right) } };

        var shapes = new Grid { ColumnSpacing = 8 };
        foreach (var (id, name) in DeviceLook.Shapes(look.Kind))
        {
            var one = look with { Shape = id };
            var isOn = one == look;
            var image = new Image { Stretch = Stretch.Uniform, Height = 84 };
            Fill(image, one);
            var button = Ui.Bare(Ui.Column(4, image, Ui.Text(name, 13, isOn ? Theme.Text : Theme.Soft)), () => pick(one), 16).Named(name);
            (button.Padding, button.HorizontalAlignment, button.Background) = (new Thickness(8), HorizontalAlignment.Stretch, isOn ? Theme.Fill : Theme.Clear);
            shapes.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            SetColumn(button, shapes.Children.Count);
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

        MaxWidth = 720;
        Content = new Border
        {
            Background = Theme.Panel, CornerRadius = new CornerRadius(22), Padding = new Thickness(22, 18, 22, 18), Child = Ui.Column(14, top, shapes, finishes),
            Shadow = new ThemeShadow(), Translation = new System.Numerics.Vector3(0, 0, 48),
        };
        static void SetColumn(FrameworkElement element, int column) => Grid.SetColumn(element, column);
    }

    static async void Fill(Image image, DeviceLook look) => image.Source = await DeviceArt.Thumbnail(look);
}
