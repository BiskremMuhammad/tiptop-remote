using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Shapes;

namespace Tiptop;

/// The one round button instead of the bar. It opens Controls, and can be dragged along the top edge. Nothing shows through it, and it never fades.
sealed partial class SmallButton : Button
{
    public const double Top = 8;
    /// A finger needs more room than one sees.
    const double ForFinger = 44;
    readonly Action<double> keep;
    readonly Border circle = new() { BorderThickness = new Thickness(1), Margin = new Thickness(-1) };
    readonly Grid under;
    readonly FontIcon sign = Ui.Glyph("\uE9E9", 14, Theme.Text);
    /// Files wait in Controls.
    readonly Ellipse dot = new() { Width = 14, Height = 14, Fill = Theme.Accent, Stroke = Theme.Raised, StrokeThickness = 2, Margin = new Thickness(0, -3, -3, 0), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Opacity = 0, IsHitTestVisible = false };
    double place, width, dragged;
    PressOrDrag? press;
    /// A finger that came down beside it. The button itself hears of no click then.
    bool isBeside;
    Windows.Foundation.Point start;

    /// `place`: where it was last. `keep`: it was let go somewhere else. `menu`: its menu opens or closes.
    public SmallButton(double place, Action pressed, Action<double> keep, Action<bool> menu)
    {
        (this.place, this.keep) = (place, keep);
        under = Ui.Lift(new Border(), down: 8, blur: 36);
        // Without round corners of its own: those would cut off the dot and the shadow.
        Ui.Bare(this, new Grid { Children = { under, circle, sign, dot } }, () => { if (press is not { IsDrag: true }) pressed(); }, 0);
        (HorizontalContentAlignment, VerticalContentAlignment, HorizontalAlignment, VerticalAlignment) = (HorizontalAlignment.Stretch, VerticalAlignment.Stretch, HorizontalAlignment.Left, VerticalAlignment.Top);
        // Its tooltip. Above it there is only the edge of the window.
        ToolTipService.SetPlacement(this, PlacementMode.Bottom);
        // For a screen reader and the keyboard. The mouse and a finger drag it.
        ContextRequested += (_, e) =>
        {
            e.Handled = true;
            if (e.TryGetPosition(this, out var _)) return;
            menu(true);
            (string, Action, bool)[] ways = [.. from way in new (string Name, int By)[] { ("Move left", -1), ("Move right", 1) }
                let to = TopEdge.Next(this.place, way.By)
                where to != null
                select (way.Name, (Action)(() => Go(to.Value)), false)];
            Ui.Menu(this, ways, closed: () => menu(false));
        };
        // The button keeps these for itself.
        AddHandler(PointerPressedEvent, new PointerEventHandler((_, e) =>
        {
            isBeside = false;
            press = new(e.Pointer.PointerDeviceType == Microsoft.UI.Input.PointerDeviceType.Touch ? TopEdge.StillToTouch : TopEdge.StillWithMouse);
            start = e.GetCurrentPoint(null).Position;
        }), true);
        AddHandler(PointerMovedEvent, new PointerEventHandler((_, e) =>
        {
            if (press is not { } now) return;
            var at = e.GetCurrentPoint(null).Position;
            var far = now.Moved(at.X - start.X, at.Y - start.Y);
            press = now;
            if (far is not { } x) return;
            dragged = x;
            Stand();
        }), true);
        // After the button itself has decided whether this was a click.
        AddHandler(PointerReleasedEvent, new PointerEventHandler((_, _) =>
        {
            var isPress = isBeside && press is { IsDrag: false };
            LetGo();
            if (isPress) pressed();
        }), true);
        PointerCaptureLost += (_, _) => LetGo();
        // Taken away by Windows: back to where it was.
        PointerCanceled += (_, _) => { (press, dragged) = (null, 0); Stand(); };
        Look(byFinger: false, onTips: false, hasFiles: false);
    }

    /// What one sees of it, and what one presses.
    public double Size { get; private set; } = 32;
    /// From the left.
    public double Middle { get; private set; }
    /// It went somewhere else, and what hangs below it goes along.
    public event Action? Stands;

    public void Fit(double width) { this.width = width; Stand(); }

    /// A finger came down on the picture. If it meant the button, that has it from here on, and the picture never hears of it.
    public bool Takes(PointerRoutedEventArgs e)
    {
        var at = e.GetCurrentPoint(this).Position;
        if (Visibility != Visibility.Visible || press != null || Math.Abs(at.X - Size / 2) > ForFinger / 2 || Math.Abs(at.Y - Size / 2) > ForFinger / 2 || !CapturePointer(e.Pointer)) return false;
        (isBeside, press, start) = (true, new(TopEdge.StillToTouch), e.GetCurrentPoint(null).Position);
        return true;
    }

    void Go(double to) { place = to; keep(to); Stand(); }

    /// Let go, and it stays there.
    void LetGo()
    {
        var isDrag = press is { IsDrag: true };
        (press, dragged) = (null, 0);
        if (!isDrag) return;
        place = TopEdge.Place(Middle, Size, width);
        keep(place);
    }

    void Stand()
    {
        if (width <= 0) return;
        Middle = TopEdge.Middle(TopEdge.Place(TopEdge.Middle(place, Size, width) + dragged, Size, width), Size, width);
        Margin = new Thickness(Middle - Size / 2, Top, 0, 0);
        Stands?.Invoke();
    }

    /// `onTips`: they show it as the place to press.
    public void Look(bool byFinger, bool onTips, bool hasFiles)
    {
        Size = byFinger ? 36 : 32;
        (Width, Height, sign.FontSize) = (Size, Size, byFinger ? 16 : 14);
        circle.CornerRadius = new CornerRadius(Size / 2 + 1);
        under.Opacity = onTips ? 0 : 1;
        (circle.Background, circle.BorderBrush, sign.Foreground) = onTips ? (Theme.Button, Theme.Button, Theme.ButtonText) : (Theme.Raised, Theme.Line, Theme.Text);
        dot.Opacity = hasFiles ? 1 : 0;
        this.Named(hasFiles ? "Controls, files to save" : "Controls");
        Stand();
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    /// For those who can't drag, it is something that can be moved: to the start, the middle or the end of the top edge.
    sealed partial class Peer(SmallButton owner) : ButtonAutomationPeer(owner), ITransformProvider
    {
        readonly SmallButton button = owner;
        protected override object GetPatternCore(PatternInterface pattern) => pattern == PatternInterface.Transform ? this : base.GetPatternCore(pattern);
        public bool CanMove => true;
        public bool CanResize => false;
        public bool CanRotate => false;
        /// On the whole screen, in pixels.
        public void Move(double x, double y)
        {
            var now = GetBoundingRectangle();
            var scale = button.XamlRoot?.RasterizationScale ?? 1;
            button.Go(TopEdge.Step(TopEdge.Place(button.Middle + (x - now.X) / scale, button.Size, button.width)));
        }
        public void Resize(double width, double height) { }
        public void Rotate(double degrees) { }
    }
}
