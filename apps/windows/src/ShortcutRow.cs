using Microsoft.UI.Dispatching;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace Tiptop;

/// What the key for shortcuts can do, low over the picture while it is held: the displays as pictures, and a tile for each action. A press beside it only
/// closes it. What is pressed happens at once; that it lights and fades is only a picture.
sealed partial class ShortcutRow : Grid
{
    /// Inside the panel, below it, and what stays free at its other sides.
    const double Around = 16, Below = 28, Free = 12;
    /// The line around a picture is outside of it, and a list that scrolls cuts off what is outside.
    const double Ring = 6;
    readonly RemoteSession session;
    readonly Func<char, bool> can;
    readonly Action<char> pressed;
    readonly Action<int> show;
    readonly Canvas all = new() { Margin = new Thickness(Ring) };
    readonly Border card, beside = new() { Background = Theme.Clear };
    readonly Grid place;
    readonly Tile next;
    readonly Tile[] tiles;
    readonly int[] groups;
    readonly List<Picture> pictures = [];
    readonly List<UIElement> lines = [];
    readonly Dictionary<FrameworkElement, Spot> stood = [];
    (double Width, double Height) size;
    readonly DispatcherQueueTimer clock = DispatcherQueue.GetForCurrentThread().CreateTimer();
    Action? then;
    /// A button of the mouse or a finger that came down on it is still down. Until it is up this stays, or the picture would hear of the rest.
    bool isDown, fromBeside, isOver, isFading, isThrough;

    /// Something was chosen, or it was closed. From then on it does nothing more.
    public bool IsGoing { get; private set; }
    /// It can't be seen any more.
    public event Action? Gone;
#if DEMO
    /// For the pictures: what lights stays lit.
    public static bool StaysLit;
#endif

    /// `can`: whether a key has something to do now. `close`: a press beside it.
    public ShortcutRow(RemoteSession session, bool isFull, Func<char, bool> can, Action close, Action<char> pressed, Action<int> show)
    {
        (this.session, this.can, this.pressed, this.show) = (session, can, pressed, show);
        next = new('D', SmallButton.NextSign, "Switch display", Press);
        // Where it leads.
        Tile[] hands = [session.TouchIsMouse ? new('M', "\uE7C9", "Use touch", Press) : new('M', "\uE962", "Use mouse", Press)];
        Tile[][] rest =
        [
            [new('S', "\uE898", "Send files", Press), new('G', "\uE896", "Get files", Press)],
            [
                new('F', isFull ? "\uE73F" : "\uE740", isFull ? "Exit full screen" : "Full screen", Press),
                .. SessionView.HasTouch ? hands : [],
                new('C', "\uE9E9", "Controls", Press),
            ],
            [new('L', "\uE711", "Leave", Press)],
        ];
        (tiles, groups) = ([next, .. rest.SelectMany(group => group)], [.. rest.Select(group => group.Length)]);
        foreach (var tile in tiles) all.Children.Add(tile.Button);

        var scroll = new ScrollViewer { Content = all, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, IsTabStop = false };
        card = new Border
        {
            Background = Theme.Panel, BorderBrush = Theme.Line, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(Theme.Corner.Card),
            Padding = new Thickness(Around - 1 - Ring), Child = Ui.Fades(scroll),
        };
        place = Ui.Lift(card).With(new Thickness(0, 0, 0, Below), HorizontalAlignment.Center, VerticalAlignment.Bottom);
        Children.Add(beside);
        Children.Add(place);

        // Also what the tiles and the list have taken for themselves.
        AddHandler(PointerPressedEvent, new PointerEventHandler((_, e) =>
        {
            var source = e.OriginalSource as DependencyObject;
            fromBeside = !Ui.IsInside(source, place);
            // A button keeps the left one by itself.
            var isKept = e.GetCurrentPoint(this).Properties.IsLeftButtonPressed && (tiles.Any(tile => Ui.IsInside(source, tile.Button)) || pictures.Any(picture => Ui.IsInside(source, picture.Button)));
            isDown = isKept || CapturePointer(e.Pointer);
            e.Handled = true;
        }), true);
        AddHandler(PointerReleasedEvent, new PointerEventHandler((_, e) =>
        {
            e.Handled = true;
            if (isDown && fromBeside && !IsGoing) close();
            Up();
        }), true);
        AddHandler(PointerCanceledEvent, new PointerEventHandler((_, _) => Up()), true);
        AddHandler(PointerCaptureLostEvent, new PointerEventHandler((_, _) => Up()), true);
        PointerWheelChanged += (_, e) => e.Handled = true;

        clock.IsRepeating = false;
        clock.Tick += (_, _) => then?.Invoke();
        SizeChanged += (_, _) => Stand(moves: false);
        AutomationProperties.SetName(this, "Shortcuts");
        Loaded += (_, _) =>
        {
            session.Files.Changed += Refresh;
            session.Displays.Changed += Refresh;
            session.Pictures.Changed += Refresh;
            Refresh();
            Motion.To(place, "Opacity", 1, Motion.Quick, start: 0);
            if (!Theme.IsStill) Motion.To(Motion.Transform(place), "TranslateY", 0, Motion.Quick, start: 8);
            var shown = pictures.Select(picture => AutomationProperties.GetName(picture.Button) + ".").Concat(tiles.Where(tile => tile != next || pictures.Count > 0).Select(tile => $"{tile.Key}, {tile.Name}."));
            Ui.Say(card, $"Shortcuts. {string.Join(" ", shown)}");
        };
        Unloaded += (_, _) =>
        {
            session.Files.Changed -= Refresh;
            session.Displays.Changed -= Refresh;
            session.Pictures.Changed -= Refresh;
            clock.Stop();
        };
    }

    void Press(char key) { if (!IsGoing) pressed(key); }
    void Press(int display) { if (!IsGoing) show(display); }

    /// This was chosen: it lights, and all of it goes. What opens something in front doesn't wait for the light.
    public void Choose(char key) => Light(tiles.First(tile => tile.Key == key).Light, waits: key is not ('S' or 'C' or 'L'));
    /// The same for a display, 1 is the first. There may be more than there are digits.
    public void ChooseDisplay(int number) => Light(() => pictures.ElementAtOrDefault(number - 1)?.Light(), waits: true);

    void Light(Action light, bool waits)
    {
        if (IsGoing) return;
        IsGoing = true;
        light();
        Refresh();
#if DEMO
        if (StaysLit) return;
#endif
        if (waits) After(0.15, Fade); else Fade();
    }

    /// Only in its place, and never any longer because of something that happens meanwhile.
    public void Fade()
    {
        IsGoing = true;
        if (isFading) return;
        isFading = true;
        Motion.To(place, "Opacity", 0, Motion.Quick);
        After(Theme.IsStill ? 0 : Motion.Quick.Ms / 1000.0, () => { isOver = true; if (!isDown) Gone?.Invoke(); });
    }

    /// The key is up: what is beside the panel is the other computer's again.
    public void LetThrough() { isThrough = true; if (!isDown) beside.IsHitTestVisible = false; }

    void Up()
    {
        if (!isDown) return;
        isDown = false;
        if (isThrough) beside.IsHitTestVisible = false;
        // The button itself may hear of it only after this.
        if (isOver) DispatcherQueue.TryEnqueue(() => Gone?.Invoke());
    }

    void After(double seconds, Action what)
    {
        clock.Stop();
        (then, clock.Interval) = (what, TimeSpan.FromSeconds(seconds));
        clock.Start();
    }

    void Refresh()
    {
        var displays = session.Displays.List;
        while (pictures.Count > displays.Count)
        {
            all.Children.Remove(pictures[^1].Button);
            stood.Remove(pictures[^1].Button);
            pictures.RemoveAt(pictures.Count - 1);
        }
        while (pictures.Count < displays.Count)
        {
            var picture = new Picture(pictures.Count + 1, Press);
            // Read in the order they are seen.
            all.Children.Insert(pictures.Count, picture.Button);
            pictures.Add(picture);
        }
        // Once one was chosen, the line is there at once, before its picture is.
        var seen = IsGoing ? session.Displays.Aim : session.Displays.Shown;
        for (var i = 0; i < pictures.Count; i++) pictures[i].Show(displays[i].Id == seen, session.Pictures.Of(displays[i].Id));
        // Nothing else about it changes while it goes.
        if (!IsGoing) foreach (var tile in tiles) tile.Button.IsEnabled = tile == next || can(tile.Key);
        Stand(moves: true);
    }

    /// Everything to its place. `moves`: softly, from where it was, with the panel's lower edge and its middle where they are.
    void Stand(bool moves)
    {
        if (ActualWidth < 1) return;
        var displays = session.Displays.List;
        var shown = displays.Count > 0 ? tiles : tiles[1..];
        next.Button.Visibility = displays.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (displays.Count == 0) stood.Remove(next.Button);
        var plan = ShortcutPlan.Of(displays, [.. shown.Select(tile => tile.Wide)], groups, tiles.Max(tile => tile.High), ActualWidth - 2 * (Free + Around));
        var before = size;
        moves &= before.Width > 0;
        foreach (var (part, spot) in pictures.Select(picture => (FrameworkElement)picture.Button).Zip(plan.Pictures).Concat(shown.Select(tile => (FrameworkElement)tile.Button).Zip(plan.Tiles)))
        {
            Put(part, spot);
            if (moves && !stood.ContainsKey(part)) Motion.To(part, "Opacity", 1, Motion.Quick, start: 0);
            if (moves && stood.TryGetValue(part, out var old))
            {
                var (x, y) = (old.Left - before.Width / 2 - spot.Left + plan.Width / 2, old.Top - before.Height - spot.Top + plan.Height);
                if (Math.Abs(x) > 0.5) Motion.To(Motion.Transform(part), "TranslateX", 0, Motion.Quick, start: x);
                if (Math.Abs(y) > 0.5) Motion.To(Motion.Transform(part), "TranslateY", 0, Motion.Quick, start: y);
            }
            stood[part] = spot;
        }
        foreach (var line in lines) all.Children.Remove(line);
        lines.Clear();
        foreach (var spot in plan.Lines)
        {
            var line = new Border { Background = Theme.Line };
            Put(line, spot);
            lines.Add(line);
            all.Children.Add(line);
        }
        size = (all.Width, all.Height) = (plan.Width, plan.Height);
        card.MaxHeight = Math.Max(ActualHeight - Below - Free, 160);

        static void Put(FrameworkElement part, Spot spot)
        {
            Canvas.SetLeft(part, spot.Left);
            Canvas.SetTop(part, spot.Top);
            (part.Width, part.Height) = (spot.Width, spot.Height);
        }
    }

    /// A key as it is printed.
    static (Border Cap, TextBlock Words) Cap(string key, double scale)
    {
        var words = Ui.Text(key, Theme.Small * scale, null, FontWeights.SemiBold).With(down: VerticalAlignment.Center);
        // It grows with its cap.
        words.IsTextScaleFactorEnabled = false;
        return (new Border { Width = 24 * scale, Height = 24 * scale, CornerRadius = new CornerRadius(8), HorizontalAlignment = HorizontalAlignment.Center, Child = words }, words);
    }

    /// The mouse rests on it. A finger doesn't.
    static void Hovers(Button button, Action<bool> show)
    {
        button.PointerEntered += (_, e) => { if (e.Pointer.PointerDeviceType != Microsoft.UI.Input.PointerDeviceType.Touch) show(true); };
        button.PointerExited += (_, _) => show(false);
    }

    /// An action: its sign, its name and its key.
    sealed class Tile
    {
        public readonly char Key;
        public readonly string Name;
        public readonly Button Button;
        /// What it needs.
        public readonly double Wide, High;
        readonly FontIcon sign;
        readonly TextBlock name, letter;
        readonly Border cap;
        bool isLit;

        public Tile(char key, string glyph, string words, Action<char> pressed)
        {
            (Key, Name) = (key, words);
            sign = Ui.Glyph(glyph, 24, Theme.Text);
            name = Ui.Line(words, Theme.Small, null, FontWeights.Medium).With(across: HorizontalAlignment.Center);
            (cap, letter) = Cap($"{key}", Math.Max(Theme.TextScale, 1));
            cap.Background = Theme.Fill;
            name.Measure(new(double.PositiveInfinity, double.PositiveInfinity));
            var field = 26 * Math.Max(Theme.TextScale, 1);
            // 14 above, 10 below, and at least 5 between the three.
            (Wide, High) = (Math.Max(Math.Ceiling(name.DesiredSize.Width) + 16, 88), Math.Max(Math.Ceiling(field + name.DesiredSize.Height + cap.Height) + 34, 104));
            var parts = new Grid { Margin = new Thickness(0, 14, 0, 10), Children = { new Grid { Height = field, VerticalAlignment = VerticalAlignment.Top, Children = { sign } }, cap } };
            // In the middle of what the other two leave.
            parts.Children.Add(name.With(new Thickness(0, field, 0, cap.Height)));
            cap.VerticalAlignment = VerticalAlignment.Bottom;
            Button = Ui.Bare(parts, () => pressed(key), Theme.Corner.Field).Named($"{key}, {words}");
            (Button.HorizontalContentAlignment, Button.VerticalContentAlignment, Button.IsTabStop) = (HorizontalAlignment.Stretch, VerticalAlignment.Stretch, false);
            Ui.Sinks(Button);
            Hovers(Button, on => { if (!isLit) Button.Background = on ? Theme.Fill : Theme.Clear; });
            void Dim() { Button.Opacity = Button.IsEnabled ? 1 : 0.35; if (!Button.IsEnabled) Button.Background = Theme.Clear; }
            Button.IsEnabledChanged += (_, _) => Dim();
            // It says nothing about a change before it is on the screen.
            Button.Loaded += (_, _) => Dim();
        }

        public void Light()
        {
            isLit = true;
            (Button.Background, sign.Foreground, name.Foreground, cap.Background, letter.Foreground) = (Theme.Accent, Theme.Panel, Theme.Panel, Theme.Panel, Theme.Accent);
        }
    }

    /// A display: its small still picture and its number.
    sealed class Picture
    {
        public readonly Button Button;
        readonly int number;
        readonly StillGround ground = new();
        readonly Border edge = new() { BorderBrush = Theme.Line, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(Theme.Corner.Inner) };
        /// 2 free, and 2 wide.
        readonly Border line = new() { BorderBrush = Theme.Accent, BorderThickness = new Thickness(2), CornerRadius = new CornerRadius(Theme.Corner.Inner + 4), Margin = new Thickness(-4) };
        readonly Border cap;
        readonly TextBlock words;

        public Picture(int number, Action<int> pressed)
        {
            this.number = number;
            (cap, words) = Cap($"{number}", Math.Clamp(Theme.TextScale, 1, 1.4));
            (cap.Background, cap.BorderBrush, cap.BorderThickness, cap.Margin) = (Theme.Panel, Theme.Line, new Thickness(1), new Thickness(8));
            (cap.HorizontalAlignment, cap.VerticalAlignment) = (HorizontalAlignment.Left, VerticalAlignment.Bottom);
            ground.Fit(0);
            // Without round corners of its own: those would cut off the line.
            Button = Ui.Bare(new Grid { Children = { ground, edge, line, cap } }, () => pressed(number));
            (Button.HorizontalContentAlignment, Button.VerticalContentAlignment, Button.IsTabStop) = (HorizontalAlignment.Stretch, VerticalAlignment.Stretch, false);
            Ui.Sinks(Button);
            Hovers(Button, on => edge.BorderBrush = on ? Theme.Soft : Theme.Line);
        }

        public void Show(bool isSeen, ImageSource? still)
        {
            line.Visibility = isSeen ? Visibility.Visible : Visibility.Collapsed;
            ground.Show(still);
            Button.Named(DisplayShapes.Spoken(number) + (isSeen ? ", selected" : ""));
        }

        public void Light() => (cap.Background, words.Foreground) = (Theme.Accent, Theme.Panel);
    }
}
