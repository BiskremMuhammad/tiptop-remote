using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Windows.System;

namespace Tiptop;

/// Between the carousel and the list. It shows what one will get, not what there is.
sealed class HomeStyleButton
{
    public readonly Button Button;
    readonly FrameworkElement list, carousel;
    bool? isList;

    public HomeStyleButton(Action pressed)
    {
        Button = Ui.Quiet("", pressed);
        List<Rectangle> parts = [];
        // From the designer's 3-pile-list.svg and show-carousel.svg; the rows are 55, 80 and 100 % strong.
        list = Icon(20, (((double, double)[])[(1.9, 0.55), (8, 0.8), (14.1, 1)]).SelectMany(row => new[] { Part(1.6, row.Item1, 4.6, 4, 1.3, row.Item2), Part(7.7, row.Item1, 10.7, 4, 1.3, row.Item2) }));
        carousel = Icon(18, [Part(4.2, 3, 9.6, 12, 2.2), Part(0.45, 4.95, 1.7, 8.1, 0.85), Part(15.85, 4.95, 1.7, 8.1, 0.85)]);
        (Button.Content, Button.Width, Button.Padding) = (new Grid { Children = { list, carousel } }, 38, new Thickness(0));
        // A shape doesn't follow the colour of its button by itself.
        void Colour() { foreach (var part in parts) part.Fill = Button.Foreground; }
        Button.RegisterPropertyChangedCallback(Control.ForegroundProperty, (_, _) => Colour());
        Colour();

        Rectangle Part(double x, double y, double width, double height, double corner, double strength = 1)
        {
            var part = new Rectangle { Width = width, Height = height, RadiusX = corner, RadiusY = corner, Opacity = strength };
            Canvas.SetLeft(part, x);
            Canvas.SetTop(part, y);
            parts.Add(part);
            return part;
        }
        static Viewbox Icon(double drawn, IEnumerable<Rectangle> parts)
        {
            var sheet = new Canvas { Width = drawn, Height = drawn };
            foreach (var part in parts) sheet.Children.Add(part);
            return new Viewbox { Width = 18, Height = 18, Child = sheet };
        }
    }

    public void Show(bool now)
    {
        if (isList == now) return;
        var isFirst = isList == null;
        isList = now;
        foreach (var (icon, shows) in ((FrameworkElement, bool)[])[(list, !now), (carousel, now)]) Motion.To(icon, "Opacity", shows ? 1 : 0, (0.42, 0, 0.58, 1, 200), isFirst);
        var name = now ? "Show as carousel" : "Show as list";
        Button.Named(name);
        ToolTipService.SetToolTip(Button, name);
    }
}

/// What a row says about its computer. `Main`: what a press does, if it does anything.
sealed record RowWords(string State, string? Problem, string? Main);

/// The computers as a list. The large picture that glides to the middle belongs to the stage; at rest, each row has its own small one.
sealed partial class HomeListView : Grid
{
    /// The list begins a little above its first row, and what scrolls up there fades away over this height.
    const double Above = 10, TopFade = 20;

    readonly Action<Device> press;
    readonly Func<Device, (string, Action, bool)[]> actions;
    readonly StackPanel column = new() { HorizontalAlignment = HorizontalAlignment.Center };
    readonly ScrollViewer scroll;
    readonly Rectangle top = new() { Height = TopFade, VerticalAlignment = VerticalAlignment.Top, Fill = Theme.FadeAbove, IsHitTestVisible = false, Opacity = 0 };
    readonly Rectangle bottom = new() { Height = HomeList.Fade, VerticalAlignment = VerticalAlignment.Bottom, Fill = Theme.FadeBelow, IsHitTestVisible = false };
    readonly TextBlock lostWords = Ui.Text("", HomeList.StateSize, Theme.Accent);
    readonly Grid lost;
    readonly Dictionary<string, ListRow> rows = [];
    HomeList plan = new(0, 0, 0);

    public HomeListView(Action<Device> press, Func<Device, (string, Action, bool)[]> actions)
    {
        (this.press, this.actions) = (press, actions);
        Margin = new Thickness(0, HomeList.Top - Above, 0, 0);
        scroll = new()
        {
            Content = column, Background = Theme.Clear, IsTabStop = false, VerticalScrollMode = ScrollMode.Auto, HorizontalScrollMode = ScrollMode.Disabled,
            // The fades say that there is more. A row that has the keyboard is brought clear of them, which Windows by itself wouldn't do.
            VerticalScrollBarVisibility = ScrollBarVisibility.Hidden, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, BringIntoViewOnFocusChange = false,
        };
        lost = Ui.Lift(new Border { Background = Theme.Panel, CornerRadius = new CornerRadius(20), Padding = new Thickness(20, 12, 20, 12), Child = lostWords }, down: 8, blur: 36);
        (lost.MaxWidth, lost.Margin, lost.HorizontalAlignment, lost.VerticalAlignment, lost.Visibility) =
            (420, new Thickness(16, 0, 16, HomeList.Least), HorizontalAlignment.Center, VerticalAlignment.Bottom, Visibility.Collapsed);
        foreach (var part in (UIElement[])[scroll, top, bottom, lost]) Children.Add(part);
        // There is no fade at rest. It comes with the first 24 pixels of scrolling.
        scroll.ViewChanged += (_, _) => top.Opacity = Math.Min(1, scroll.VerticalOffset / 24);
        // A long message makes its row higher, and the others make room.
        column.SizeChanged += (_, _) => Fit(plan.Width, plan.Height);
        lost.SizeChanged += (_, _) => Room();
    }

    /// Has a voice for screen readers, which the list itself hasn't.
    public UIElement Voice => scroll;
    /// Whether every small picture is there.
    public Task Ready => Task.WhenAll(rows.Values.Select(row => row.Filled));
    /// Until the large pictures have arrived, the rows leave theirs out.
    public bool HasPictures { set { foreach (var row in rows.Values) row.HasPicture = value; hasPictures = value; } }
    bool hasPictures;

    /// `asked`: the computer that a message belongs to. When that one is gone from the list, the message stands at the bottom, and every row can still be scrolled clear of it.
    public void Show(Device[] devices, Func<Device, RowWords> words, Func<Device, Lit?> lit, string? problem, string? asked)
    {
        foreach (var gone in rows.Keys.Except(devices.Select(one => one.Id)).ToArray())
        {
            column.Children.Remove(rows[gone]);
            rows.Remove(gone);
        }
        for (var i = 0; i < devices.Length; i++)
        {
            var device = devices[i];
            if (!rows.TryGetValue(device.Id, out var row))
            {
                row = rows[device.Id] = new ListRow(press, actions) { HasPicture = hasPictures };
                row.GotFocus += (_, _) => { if (row.IsMarked || row.IsRenaming) Bring(row); };
                column.Children.Insert(i, row);
            }
            // Moved and not made again, so it keeps the keyboard.
            else if (column.Children.IndexOf(row) is var now && now != i) column.Children.Move((uint)now, (uint)i);
            AutomationProperties.SetPositionInSet(row.Main, i + 1);
            AutomationProperties.SetSizeOfSet(row.Main, devices.Length);
            row.Show(device, words(device), lit(device));
        }
        var isLost = problem != null && !rows.ContainsKey(asked ?? "");
        lostWords.Text = isLost ? problem ?? "" : "";
        lost.Visibility = isLost ? Visibility.Visible : Visibility.Collapsed;
        Fit(plan.Width, plan.Height);
    }

    public void Fit(double width, double height)
    {
        var rough = new HomeList(width, height, rows.Count);
        var extra = column.ActualHeight - rows.Count * plan.Row;
        // Measured with other rows, it says nothing yet. The column tells when it has its new height.
        var now = rough with { Extra = rough.Row == plan.Row && rough.Count == plan.Count && extra > 0.5 ? extra : 0 };
        if (now != plan)
        {
            plan = now;
            column.Width = plan.Wide;
        }
        foreach (var row in rows.Values) row.Fit(plan);
        bottom.Visibility = plan.Scrolls ? Visibility.Visible : Visibility.Collapsed;
        Room();
    }

    double Under => plan.Below + (lost.Visibility == Visibility.Visible ? lost.ActualHeight : 0);
    void Room()
    {
        var room = new Thickness(0, plan.First - HomeList.Top + Above, 0, Under);
        if (column.Margin != room) column.Margin = room;
    }

    /// Where the whole picture of each computer is now: its middle in `over`, and its width.
    public Dictionary<string, (Point Middle, double Width)> Places(UIElement over) => rows.ToDictionary(row => row.Key, row => row.Value.Place(over));

    public void Rename(string id, Action<string> save, Action closed) { if (rows.TryGetValue(id, out var row)) row.Rename(save, closed); }

    /// The mouse isn't over any of them when the list comes back.
    public void Leave() { foreach (var row in rows.Values) row.Leave(); }

    /// The arrow keys go from row to row. Before that, no row has the keyboard, so Enter opens none.
    public void Step(int by)
    {
        ListRow[] all = [.. column.Children.OfType<ListRow>()];
        if (all.Length == 0) return;
        var now = Array.FindIndex(all, row => row.IsMarked);
        all[now < 0 ? by > 0 ? 0 : all.Length - 1 : Math.Clamp(now + by, 0, all.Length - 1)].Main.Focus(FocusState.Keyboard);
    }

    void Bring(ListRow row)
    {
        var from = column.Margin.Top + row.ActualOffset.Y;
        var (highest, lowest) = (from - Above, from + row.ActualHeight + Under - scroll.ViewportHeight);
        if (scroll.VerticalOffset > highest) scroll.ChangeView(null, highest, null, true);
        else if (scroll.VerticalOffset < lowest) scroll.ChangeView(null, lowest, null, true);
    }
}

/// One computer in the list. A press anywhere on it opens the computer, and "…" has everything else.
sealed partial class ListRow : Grid
{
    /// The whole row.
    public readonly Button Main;
    readonly Button more;
    readonly Image image = new() { Stretch = Stretch.Uniform };
    readonly Ellipse shadow = new() { Fill = Theme.Shadow };
    readonly Canvas picture;
    readonly ColumnDefinition slot = new();
    readonly TextBlock name = Ui.Line("", HomeList.NameSize, null, FontWeights.SemiBold), state = Ui.Text("", HomeList.StateSize), main = Ui.Line("", HomeList.StateSize, Theme.Accent, FontWeights.SemiBold);
    readonly StackPanel words;
    readonly Func<Device, (string, Action, bool)[]> actions;
    Device? device;
    Lit? lit;
    DeviceLook? look;
    Bounds bounds = Bounds.Usual;
    HomeList plan = new(0, 0, 0);
    NameField? typing;
    bool isOver, canPress, hasPicture;

    public ListRow(Action<Device> press, Func<Device, (string, Action, bool)[]> actions)
    {
        this.actions = actions;
        picture = new() { VerticalAlignment = VerticalAlignment.Center, Children = { shadow, image } };
        (state.TextAlignment, state.HorizontalAlignment) = (TextAlignment.Left, HorizontalAlignment.Left);
        words = Ui.Column(3, name, state).With(new Thickness(0, 8, 0, 8), down: VerticalAlignment.Center);
        main.Margin = new Thickness(8, 0, 0, 0);
        // The button says all of it.
        foreach (var part in (UIElement[])[image, name, state, main]) AutomationProperties.SetAccessibilityView(part, AccessibilityView.Raw);

        var inside = new Grid();
        foreach (var width in (ColumnDefinition[])[Wide(HomeList.Inset), slot, Wide(HomeList.Gap), new() { Width = new GridLength(1, GridUnitType.Star) }, new() { Width = GridLength.Auto }, Wide(52)]) inside.ColumnDefinitions.Add(width);
        foreach (var (part, place) in ((FrameworkElement, int)[])[(picture, 1), (words, 3), (main, 4)])
        {
            SetColumn(part, place);
            inside.Children.Add(part);
        }
        Main = Ui.Bare(inside, () => { if (device is { } now) press(now); }, 20);
        (Main.HorizontalAlignment, Main.VerticalAlignment, Main.HorizontalContentAlignment, Main.VerticalContentAlignment) =
            (HorizontalAlignment.Stretch, VerticalAlignment.Stretch, HorizontalAlignment.Stretch, VerticalAlignment.Stretch);
        // Windows gives something the keyboard by itself. Only a row that somebody went to with the keys is opened with them.
        Main.PreviewKeyDown += (_, e) => { if (e.Key is VirtualKey.Enter or VirtualKey.Space && Main.FocusState != FocusState.Keyboard) e.Handled = true; };
        more = Ui.Bare(Ui.Glyph("\uE712", 16), Menu, 10).With(new Thickness(0, 0, 6, 0), HorizontalAlignment.Right, VerticalAlignment.Center);
        (more.Width, more.Height) = (44, 44);
        Children.Add(Main);
        Children.Add(more);
        PointerEntered += (_, _) => { isOver = true; Ground(); };
        PointerExited += (_, _) => Leave();
        ContextRequested += (_, e) => { if (!IsRenaming) { e.Handled = true; Menu(); } };

        static ColumnDefinition Wide(double width) => new() { Width = new GridLength(width) };
    }

    public bool IsMarked => Main.FocusState == FocusState.Keyboard || more.FocusState == FocusState.Keyboard;
    /// The mouse is over it, and one sees that.
    public bool HasGround => ReferenceEquals(Main.Background, Theme.Fill);
    public bool IsRenaming => typing != null;
    public Task Filled { get; private set; } = Task.CompletedTask;
    public bool HasPicture { set { hasPicture = value; Clear(); } }

    /// One that is away is only faint.
    void Clear() => picture.Opacity = !hasPicture ? 0 : device?.IsReachable == false ? 0.45 : 1;
    void Ground() => Main.Background = isOver && canPress ? Theme.Fill : Theme.Clear;
    public void Leave() { isOver = false; Ground(); }
    void Menu() { if (device is { } now) Ui.Menu(more, actions(now), atEnd: true); }

    public void Show(Device now, RowWords says, Lit? shows)
    {
        device = now;
        canPress = says.Main != null;
        (name.Text, name.Foreground) = (now.Name, now.IsReachable ? Theme.Text : Theme.Soft);
        (state.Text, state.Foreground, state.MaxLines) = (says.Problem ?? says.State, says.Problem == null ? Theme.Soft : Theme.Accent, says.Problem == null ? 2 : 0);
        main.Text = now is { IsReachable: true, IsPaired: false } && says.Problem == null ? says.Main ?? "" : "";
        AutomationProperties.SetHelpText(Main.Named(now.Name), says.Main == null || now.IsPaired ? state.Text : $"{state.Text}. {says.Main}");
        more.Named($"More for {now.Name}");
        Ground();
        Clear();
        if (look == now.Look && lit == shows) return;
        (look, lit) = (now.Look, shows);
        Filled = Fill(now.Look, shows);
    }

    async Task Fill(DeviceLook on, Lit? shows)
    {
        var made = await DeviceArt.Thumbnail(on, shows);
        if (look != on || lit != shows || made == null) return;
        image.Source = made;
        bounds = DeviceArt.Outline(on, made);
        Place();
    }

    public void Fit(HomeList now)
    {
        if (plan == now) return;
        plan = now;
        (MinHeight, slot.Width, picture.Width, picture.Height) = (plan.Row, new GridLength(plan.Slot), plan.Slot, plan.Row);
        Place();
        if (typing != null) typing.Margin = FieldRoom;
    }

    /// The shadow has the same shape as on the stage, so nothing changes when one picture takes the other's place.
    void Place()
    {
        var (x, y, width) = plan.Picture(bounds);
        var height = width * 0.8;
        (image.Width, image.Height, shadow.Width, shadow.Height) = (width, height, width * 1.05, height * 0.36);
        Canvas.SetLeft(image, x - width / 2);
        Canvas.SetTop(image, y - height / 2);
        Canvas.SetLeft(shadow, x - shadow.Width / 2);
        if (look != null) Canvas.SetTop(shadow, y + (DeviceArt.Shadow(look, 0) - 0.5) * height - shadow.Height / 2);
    }

    public (Point, double) Place(UIElement over)
    {
        var (x, y, width) = plan.Picture(bounds);
        return (picture.TransformToVisual(over).TransformPoint(new(x, y)), width);
    }

    /// The letters stay where they are, 12 inside the field.
    Thickness FieldRoom => new(HomeList.Inset + plan.Slot + HomeList.Gap - 12, 0, 6, 0);

    public void Rename(Action<string> save, Action closed)
    {
        if (typing != null || device is not { } now) return;
        typing = new NameField(now.Name, $"Rename {now.Name}", HomeList.NameSize, save, () => { Close(); closed(); }, isInRow: true) { Margin = FieldRoom };
        (words.Opacity, main.Opacity, Main.IsHitTestVisible, Main.IsTabStop, more.Visibility) = (0, 0, false, false, Visibility.Collapsed);
        Children.Add(typing);
        typing.Edit();
    }

    void Close()
    {
        if (typing is not { } own) return;
        typing = null;
        Children.Remove(own);
        (words.Opacity, main.Opacity, Main.IsHitTestVisible, Main.IsTabStop, more.Visibility) = (1, 1, true, true, Visibility.Visible);
    }
}
