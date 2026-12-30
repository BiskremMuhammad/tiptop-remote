using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace Tiptop;

/// What one can do while a computer is open, below the icon in its bar. It lies over all of the session: a press beside the panel or Esc
/// only closes it, and neither reaches the other computer.
sealed partial class SessionControls : Grid
{
    /// 8 below the bar, and the width for a mouse.
    const double Top = 56, Around = 16;
    readonly RemoteSession session;
    readonly MainWindow window;
    readonly Grid place;
    readonly Border panel;
    readonly Tile send, get, full, tips;
    readonly Button further, closer;
    readonly ZoomNumber number;
    readonly StackPanel displays;

    /// `chooses`: they want to pick files. Both that and getting files close the panel first. `byKeyboard`: "Leave" has the keyboard and its ring
    /// from the start, so Enter leaves. `zoom` brings the picture that close. `shows`: they want the tips, and those close the panel.
    /// `byFinger`: a finger opened it, and needs more room. `own`: the key for shortcuts, if there is one. `goes`: to the display with this
    /// number, which closes the panel too.
    public SessionControls(RemoteSession session, MainWindow window, bool byKeyboard, bool byFinger, string? own, Action close, Action chooses, Action<double> zoom, Action shows, Action<int> goes)
    {
        (this.session, this.window) = (session, window);
        // Side by side, two long words would be cut in large text.
        var isLarge = Theme.TextScale > 1.3;
        var (wide, line, step) = byFinger ? (320.0, 52.0, 44.0) : (300.0, 44.0, 32.0);
        send = new(isLarge, wide, chooses);
        get = new(isLarge, wide, () => { close(); session.Files.Get(); });
        full = new(isLarge, wide, window.ToggleFullScreen);
        tips = new(isLarge, wide, shows);

        // The mouse resting on a button says its shortcut too.
        if (own != null)
            foreach (var (tile, key) in ((Tile, char)[])[(send, 'S'), (get, 'G'), (full, 'F')])
                tile.Button.PointerEntered += (_, _) => ToolTipService.SetToolTip(tile.Button, $"{tile.Words}, {own} + {key}");

        void To(double? to)
        {
            if (to is not { } value) return;
            zoom(value);
            Refresh();
            Ui.Say(number!, ZoomSteps.Spoken(session.Zoom));
        }
        Button Small(string glyph, string spoken, Func<double, double?> next)
        {
            var button = Ui.Bare(Ui.Glyph(glyph, 12, Theme.Text), () => To(next(session.Zoom)), Theme.Corner.Field).Named(spoken);
            (button.Background, button.Width, button.Height) = (Theme.Fill, step, step);
            Ui.Sinks(button);
            void Dim() => button.Opacity = button.IsEnabled ? 1 : 0.35;
            button.IsEnabledChanged += (_, _) => Dim();
            // It says nothing about a change before it is on the screen.
            button.Loaded += (_, _) => Dim();
            return button;
        }
        (further, closer, number) = (Small("\uE738", "Zoom out", ZoomSteps.Further), Small("\uE710", "Zoom in", ZoomSteps.Closer), new ZoomNumber { Set = value => To(value) });
        Ui.Bare(number, Ui.Line("", Theme.Body, null, FontWeights.Medium), () => To(1), Theme.Corner.Field);
        (number.MinWidth, number.MinHeight) = (66, step);
        var zoomName = Ui.Line("Zoom", Theme.Body, null, FontWeights.Medium);
        var zoomRow = Ui.Sides(zoomName, Ui.Across(0, further, number, closer).With(down: VerticalAlignment.Center), 8, line);

        const string command = "Alt works as Command";
        var name = Ui.Text(command, Theme.Body, null, FontWeights.Medium);
        (name.TextAlignment, name.HorizontalAlignment, name.VerticalAlignment) = (TextAlignment.Left, HorizontalAlignment.Left, VerticalAlignment.Center);
        name.Margin = new Thickness(0, 8, 0, 8);
        var row = Ui.Sides(name, Ui.Switch(command, session.AltIsCommand, session.SetAltIsCommand), 8, line);

        var hands = SessionView.HasTouch ? Hands(line - 14) : null;

        var tiles = new Grid { RowSpacing = 8, ColumnSpacing = 8, Margin = new Thickness(0, 12, 0, 12) };
        for (var i = 0; i < (isLarge ? 1 : 2); i++) tiles.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        for (var i = 0; i < (isLarge ? 4 : 2); i++) tiles.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        foreach (var (tile, down, column) in ((Tile, int, int)[])[(send, 0, 0), (get, isLarge ? 1 : 0, isLarge ? 0 : 1), (full, isLarge ? 2 : 1, 0), (tips, isLarge ? 3 : 1, isLarge ? 0 : 1)])
        {
            SetRow(tile.Button, down);
            SetColumn(tile.Button, column);
            tiles.Children.Add(tile.Button);
        }

        // 16 above the next part, which has some room of its own when it is a choice.
        var picker = new DisplayPicker(session.Displays, session.Pictures, wide - 2 * Around - 2, byFinger, goes).With(new Thickness(0, 8, 0, hands == null ? 16 : 8));
        displays = Ui.Column(0, picker, hands == null ? Ui.Rule() : null);

        // The ring of the keyboard ends 5 outside, and a list that scrolls cuts off what is outside of it.
        const double ring = 6;
        var above = new ScrollViewer
        {
            Content = Ui.Column(0, displays, hands, hands == null ? null : Ui.Rule(), zoomRow, Ui.Rule(), row, Ui.Rule(), tiles).With(new Thickness(ring, 0, ring, 0)), Margin = new Thickness(-ring, -8, -ring, 0),
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto, IsTabStop = false,
        };
        var leave = Ui.Primary("Leave", session.Leave).With(across: HorizontalAlignment.Stretch);
        SetRow(leave, 1);
        var inside = new Grid { Children = { Ui.Fades(above), leave } };
        inside.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        inside.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        panel = new Border
        {
            Background = Theme.Panel, BorderBrush = Theme.Line, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(Theme.Corner.Card),
            Padding = new Thickness(Around), Child = inside,
        };
        place = Ui.Lift(panel).With(across: HorizontalAlignment.Right, down: VerticalAlignment.Top);
        place.Width = wide;

        var beside = new Border { Background = Theme.Clear };
        // Not before the button is up again, or its release would be the other computer's.
        beside.PointerPressed += (_, e) => { beside.CapturePointer(e.Pointer); e.Handled = true; };
        beside.PointerReleased += (_, e) => { e.Handled = true; close(); };
        Children.Add(beside);
        Children.Add(place);

        // The keyboard stays in here. After the mouse it is on no button yet: the next key may have been meant for something else. A key that is
        // still down from before does nothing in here either way, the hook sees to that.
        (TabFocusNavigation, IsTabStop, UseSystemFocusVisuals) = (KeyboardNavigationMode.Cycle, true, false);
        AutomationProperties.SetName(this, "Controls");
        AutomationProperties.SetLiveSetting(this, AutomationLiveSetting.Assertive);
        // Also when a button is turned off that had it.
        LosingFocus += (_, e) => { if (IsOpen && e.NewFocusedElement is { } next && !Ui.IsInside(next, this)) e.TrySetNewFocusedElement(this); };
        PreviewKeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Escape) { e.Handled = true; close(); return; }
            // The top row by its place, because in some languages it writes something else there.
            var digit = e.KeyStatus.ScanCode is >= 2 and <= 10 ? (int)e.KeyStatus.ScanCode - 1 : e.Key is >= VirtualKey.NumberPad1 and <= VirtualKey.NumberPad9 ? e.Key - VirtualKey.NumberPad0 : 0;
            if (digit == 0 || e.KeyStatus.WasKeyDown) return;
            e.Handled = true;
            goes(digit);
        };
        Loaded += (_, _) => { session.Files.Changed += Refresh; session.Displays.Changed += Refresh; Refresh(); if (!byKeyboard || !leave.Focus(FocusState.Keyboard)) Focus(FocusState.Programmatic); };
        Unloaded += (_, _) => { session.Files.Changed -= Refresh; session.Displays.Changed -= Refresh; };
        SizeChanged += (_, _) => Fit();
        Refresh();
    }

    /// What a finger on the picture is.
    StackPanel Hands(double height)
    {
        var note = Ui.Text("", Theme.Small, Theme.Soft);
        void Say() => note.Text = session.TouchIsMouse ? "Your finger moves the pointer" : "Tap where you want to click";
        Say();
        return Ui.Column(8, Ui.Choice("Fingers", [(false, "Touch"), (true, "Mouse")], session.TouchIsMouse, on => { session.TouchIsMouse = on; Say(); }, wide: height), note).With(new Thickness(0, 8, 0, 12));
    }

    /// False once it is on its way out, and the keyboard may leave.
    public bool IsOpen = true;
    double right;
    /// It hangs below the round button, whose middle is here. Nothing: below its icon in the bar.
    public double? Below;

    /// `captions`: how much of the bar is Windows' own.
    public void Place(double captions)
    {
        right = captions + 28;
        Fit();
        Refresh();
    }

    void Fit()
    {
        if (Below is { } middle) (place.HorizontalAlignment, place.Margin) = (HorizontalAlignment.Left, new Thickness(TopEdge.Below(middle, place.Width, ActualWidth), Top, 0, 0));
        else place.Margin = new Thickness(0, Top, right, 0);
        panel.MaxHeight = Math.Max(ActualHeight - Top - Around, 160);
    }

    /// Changed in place: a button that is made again would lose the keyboard.
    void Refresh()
    {
        var files = session.Files;
        send.Show("\uE898", "Send files", $"to {NameWords.Marked(session.Name)}", $"Send files to {session.Name}", isOn: !files.IsSending);
        var (title, note, spoken) = FileWords.Tile(session.Name, files.Offer, get.Fits);
        get.Show("\uE896", title, note, spoken, isOn: !files.IsGetting, isReady: files.Offer != null);
        var words = window.IsFull ? "Exit full screen" : "Full screen";
        full.Show(window.IsFull ? "\uE73F" : "\uE740", words, null, words);
        tips.Show("\uE82F", "Tips", null, "Tips");
        (further.IsEnabled, closer.IsEnabled) = (ZoomSteps.Further(session.Zoom) != null, ZoomSteps.Closer(session.Zoom) != null);
        number.Show(session.Zoom);
        // With its line.
        displays.Visibility = session.Displays.List.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    /// Something to press, with its sign above its words.
    sealed class Tile
    {
        public readonly Button Button;
        readonly FontIcon sign = Ui.Glyph("", 18, Theme.Text);
        readonly TextBlock title = Ui.Text("", Theme.Small, null, FontWeights.Medium), note = Ui.Text("", Theme.Small, Theme.Soft);
        readonly double room;

        public Tile(bool isLarge, double wide, Action pressed)
        {
            const double inside = 8;
            room = (isLarge ? wide - 2 * Around - 2 : (wide - 2 * Around - 2 - 8) / 2) - 2 * inside;
            // Names of computers may take two lines in large text.
            (note.TextWrapping, note.MaxLines, note.TextTrimming) = (isLarge ? TextWrapping.Wrap : TextWrapping.NoWrap, isLarge ? 2 : 1, TextTrimming.CharacterEllipsis);
            Button = Ui.Bare(Ui.Column(4, sign, title, note), pressed, Theme.Corner.Field);
            (Button.Background, Button.Padding, Button.MinHeight) = (Theme.Fill, new Thickness(inside), 52);
            (Button.HorizontalAlignment, Button.VerticalAlignment) = (HorizontalAlignment.Stretch, VerticalAlignment.Stretch);
            Ui.Sinks(Button);
            void Dim() => Button.Opacity = Button.IsEnabled ? 1 : 0.35;
            Button.IsEnabledChanged += (_, _) => Dim();
            // It says nothing about a change before it is on the screen.
            Button.Loaded += (_, _) => Dim();
        }

        public string Words => title.Text;
        public bool Fits(string words) => Ui.Width(words, Theme.Small) <= room;

        public void Show(string glyph, string words, string? more, string spoken, bool isOn = true, bool isReady = false)
        {
            (sign.Glyph, title.Text, note.Text) = (glyph, words, more ?? "");
            note.Visibility = more == null ? Visibility.Collapsed : Visibility.Visible;
            (sign.Foreground, title.Foreground, note.Foreground) = isReady ? (Theme.Accent, Theme.Accent, Theme.Accent) : (Theme.Text, Theme.Text, Theme.Soft);
            title.FontWeight = isReady ? FontWeights.SemiBold : FontWeights.Medium;
            Button.Named(spoken).IsEnabled = isOn;
        }
    }
}

/// How close the picture is. Pressing it shows all of it again. A screen reader can turn it up and down.
sealed partial class ZoomNumber : Button
{
    double zoom = 1;
    public required Action<double> Set { get; init; }

    public void Show(double now)
    {
        zoom = now;
        ((TextBlock)Content).Text = ZoomSteps.Words(now);
        this.Named(ZoomSteps.Spoken(now));
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    sealed partial class Peer(ZoomNumber owner) : ButtonAutomationPeer(owner), IRangeValueProvider
    {
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Spinner;
        protected override object GetPatternCore(PatternInterface pattern) => pattern == PatternInterface.RangeValue ? this : base.GetPatternCore(pattern);
        public bool IsReadOnly => false;
        public double Minimum => 100;
        public double Maximum => 100 * ZoomSteps.Most;
        public double Value => ZoomSteps.Percent(owner.zoom);
        public double SmallChange => 25;
        public double LargeChange => 100;
        public void SetValue(double value) => owner.Set(Math.Clamp(value, Minimum, Maximum) / 100);
    }
}
