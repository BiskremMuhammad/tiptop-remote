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

/// The small still picture of a display. It lies over a plain ground, once there is one.
sealed partial class StillGround : Grid
{
    readonly Border ground = new() { Background = Theme.Fill }, picture = new() { Opacity = 0 };
    ImageSource? shown;

    public StillGround() { Children.Add(ground); Children.Add(picture); }

    /// `inside`: so far from the edge, with corners that fit.
    public void Fit(double inside)
    {
        foreach (var part in (Border[])[ground, picture]) (part.Margin, part.CornerRadius) = (new Thickness(inside), new CornerRadius(Theme.Corner.Inner - inside));
    }

    public void Show(ImageSource? still)
    {
        if (still == shown) return;
        picture.Background = still == null ? null : new ImageBrush { ImageSource = still, Stretch = Stretch.UniformToFill };
        if (shown == null) Motion.To(picture, "Opacity", 1, Motion.Quick, start: 0);
        shown = still;
    }
}

/// Which display one sees: the label, and one shape for each as they stand on the desk. Collapsed as long as there is only one. It changes in place,
/// so the keyboard stays where it is.
sealed partial class DisplayPicker : StackPanel
{
    readonly SeenDisplays seen;
    readonly SmallPictures pictures;
    readonly double wide, least;
    readonly Action<int> choose;
    /// From left to right in every language, because this is the real desk.
    readonly Canvas desk = new() { FlowDirection = FlowDirection.LeftToRight, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 8, 0, 0) };
    readonly List<Shape> shapes = [];
    Spot[] spots = [];

    /// `wide`: the most all shapes together take. `choose` gets the number, from 1.
    public DisplayPicker(SeenDisplays seen, SmallPictures pictures, double wide, bool byFinger, Action<int> choose)
    {
        (this.seen, this.pictures, this.wide, this.choose) = (seen, pictures, wide, choose);
        least = byFinger ? DisplayShapes.LeastToTouch : DisplayShapes.LeastWithMouse;
        var label = Ui.Line("Displays", Theme.Small, Theme.Soft, FontWeights.Medium);
        // The group has that name already.
        AutomationProperties.SetAccessibilityView(label, AccessibilityView.Raw);
        Children.Add(new Grid { MinHeight = 20, Children = { label } });
        Children.Add(desk);
        this.Named("Displays");
        Loaded += (_, _) => { seen.Changed += Show; pictures.Changed += Show; Show(); };
        Unloaded += (_, _) => { seen.Changed -= Show; pictures.Changed -= Show; };
        KeyDown += (_, e) =>
        {
            var (x, y) = e.Key switch { VirtualKey.Left => (-1, 0), VirtualKey.Right => (1, 0), VirtualKey.Up => (0, -1), VirtualKey.Down => (0, 1), _ => (0, 0) };
            var from = shapes.FindIndex(shape => shape.FocusState != FocusState.Unfocused);
            if ((x, y) == (0, 0) || from < 0) return;
            e.Handled = true;
            if (DisplayShapes.Neighbour(spots, from, x, y) is not { } to) return;
            shapes[to].IsTabStop = true;
            shapes[to].Focus(FocusState.Keyboard);
            shapes[from].IsTabStop = false;
        };
        LostFocus += (_, _) => { if (shapes.All(shape => shape.FocusState == FocusState.Unfocused)) Stops(); };
        Show();
    }

    void Show()
    {
        var all = seen.List;
        Visibility = all.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        while (shapes.Count > all.Count) { desk.Children.RemoveAt(shapes.Count - 1); shapes.RemoveAt(shapes.Count - 1); }
        while (shapes.Count < all.Count)
        {
            var shape = new Shape(shapes.Count + 1, this, choose);
            shapes.Add(shape);
            desk.Children.Add(shape);
        }
        if (all.Count == 0) return;
        spots = DisplayShapes.Spots(all, wide, DisplayShapes.Highest, least);
        (desk.Width, desk.Height) = (spots.Max(spot => spot.Right), spots.Max(spot => spot.Bottom));
        for (var i = 0; i < all.Count; i++)
        {
            Canvas.SetLeft(shapes[i], spots[i].Left);
            Canvas.SetTop(shapes[i], spots[i].Top);
            (shapes[i].Width, shapes[i].Height) = (spots[i].Width, spots[i].Height);
            shapes[i].Show(isChosen: all[i].Id == seen.Shown, all.Count, pictures.Of(all[i].Id));
        }
        if (shapes.All(shape => shape.FocusState == FocusState.Unfocused)) Stops();
    }

    /// Tab goes to the chosen one, and arrow keys from there to the others.
    void Stops()
    {
        var chosen = Math.Max(shapes.FindIndex(shape => shape.IsChosen), 0);
        for (var i = 0; i < shapes.Count; i++) shapes[i].IsTabStop = i == chosen;
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Group(this);

    sealed partial class Group(DisplayPicker owner) : FrameworkElementAutomationPeer(owner), ISelectionProvider
    {
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Group;
        protected override object GetPatternCore(PatternInterface pattern) => pattern == PatternInterface.Selection ? this : base.GetPatternCore(pattern);
        public bool CanSelectMultiple => false;
        public bool IsSelectionRequired => true;
        public IRawElementProviderSimple[] GetSelection() => [.. owner.shapes.Where(shape => shape.IsChosen).Select(shape => ProviderFromPeer(CreatePeerForElement(shape)))];
        public IRawElementProviderSimple Own => ProviderFromPeer(this);
    }

    /// One display.
    sealed partial class Shape : Button
    {
        readonly DisplayPicker group;
        readonly StillGround ground = new();
        readonly Border line = new() { BorderBrush = Theme.Accent, BorderThickness = new Thickness(2), CornerRadius = new CornerRadius(Theme.Corner.Inner) };
        public bool IsChosen { get; private set; }

        public Shape(int number, DisplayPicker group, Action<int> choose)
        {
            this.group = group;
            var scale = Math.Clamp(Theme.TextScale, 1, 1.4);
            var words = Ui.Text($"{number}", Theme.Small * scale, null, FontWeights.SemiBold).With(down: VerticalAlignment.Center);
            // It grows with its spot, and no further.
            words.IsTextScaleFactorEnabled = false;
            var spot = new Border
            {
                Width = 20 * scale, Height = 20 * scale, CornerRadius = new CornerRadius(10 * scale), Background = Theme.Panel, BorderBrush = Theme.Line, BorderThickness = new Thickness(1),
                Margin = new Thickness(5), HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Bottom, Child = words,
            };
            Ui.Bare(this, new Grid { Children = { ground, line, spot } }, () => choose(number), Theme.Corner.Inner);
            (HorizontalContentAlignment, VerticalContentAlignment) = (HorizontalAlignment.Stretch, VerticalAlignment.Stretch);
            this.Named(DisplayShapes.Spoken(number));
            AutomationProperties.SetPositionInSet(this, number);
            Ui.Sinks(this);
            // The ring of the keyboard is 3 outside, and the next one only 4 away.
            GotFocus += (_, _) => Canvas.SetZIndex(this, 1);
            LostFocus += (_, _) => Canvas.SetZIndex(this, 0);
        }

        public void Show(bool isChosen, int count, ImageSource? still)
        {
            IsChosen = isChosen;
            line.Visibility = isChosen ? Visibility.Visible : Visibility.Collapsed;
            // 2 for the line and 1 of the panel in between.
            ground.Fit(isChosen ? 3 : 0);
            ground.Show(still);
            AutomationProperties.SetSizeOfSet(this, count);
        }

        protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

        sealed partial class Peer(Shape owner) : ButtonAutomationPeer(owner), ISelectionItemProvider
        {
            protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.RadioButton;
            protected override object GetPatternCore(PatternInterface pattern) => pattern == PatternInterface.SelectionItem ? this : base.GetPatternCore(pattern);
            public bool IsSelected => owner.IsChosen;
            public IRawElementProviderSimple SelectionContainer => (CreatePeerForElement(owner.group) as Group)!.Own;
            public void Select() => Invoke();
            public void AddToSelection() => Invoke();
            public void RemoveFromSelection() { }
        }
    }
}
