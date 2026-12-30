using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Shapes;

namespace Tiptop;

/// The one round button instead of the bar. It opens Controls, and can be dragged along the top edge. Nothing shows through it, and it never fades. With
/// two or more displays it is a short pill with two signs, still one thing to drag: the next display, and Controls.
sealed partial class SmallButton : Grid
{
    public const double Top = 8;
    /// Two screens, one in front of the other.
    public const string NextSign = "\uE7C4";
    /// A finger needs more room than one sees.
    const double ForFinger = 44;
    readonly Action<double> keep;
    readonly Border circle = new() { BorderThickness = new Thickness(1), Margin = new Thickness(-1), IsHitTestVisible = false };
    readonly Grid under;
    readonly FontIcon sign = Ui.Glyph("\uE9E9", 14, Theme.Text), nextSign = Ui.Glyph(NextSign, 14, Theme.Text);
    readonly Button controls, next;
    bool hasNext, byFinger;
    /// It was dragged, and what comes of letting go is no press.
    bool wasDrag;
    /// Files wait in Controls.
    readonly Ellipse dot = new() { Width = 14, Height = 14, Fill = Theme.Accent, Stroke = Theme.Raised, StrokeThickness = 2, Margin = new Thickness(0, -3, -3, 0), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Opacity = 0, IsHitTestVisible = false };
    double place, width, dragged;
    PressOrDrag? press;
    /// A finger that came down beside it, and whether that was beside the left sign. The buttons themselves hear of no click then.
    bool isBeside, startsLeft;
    Windows.Foundation.Point start;

    /// `place`: where it was last. `further`: to the next display. `keep`: it was let go somewhere else. `menu`: its menu opens or closes.
    public SmallButton(double place, Action pressed, Action further, Action<double> keep, Action<bool> menu)
    {
        (this.place, this.keep) = (place, keep);
        under = Ui.Lift(new Border(), down: 8, blur: 36);
        // Without round corners of its own: those would cut off the dot and the shadow.
        controls = Ui.Bare(new Handle(this), new Grid { Children = { sign, dot } }, () => { if (!wasDrag && !isBeside) pressed(); }, 0);
        next = Ui.Bare(nextSign, () => { if (!wasDrag && !isBeside) further(); }, 0).Named("Next display");
        (controls.HorizontalContentAlignment, controls.VerticalContentAlignment, controls.HorizontalAlignment) = (HorizontalAlignment.Stretch, VerticalAlignment.Stretch, HorizontalAlignment.Right);
        (next.HorizontalAlignment, next.Visibility) = (HorizontalAlignment.Left, Visibility.Collapsed);
        foreach (var part in (UIElement[])[under, circle, next, controls]) Children.Add(part);
        (HorizontalAlignment, VerticalAlignment) = (HorizontalAlignment.Left, VerticalAlignment.Top);
        // Their tooltips. Above them there is only the edge of the window.
        foreach (var part in (Button[])[controls, next]) ToolTipService.SetPlacement(part, PlacementMode.Bottom);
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
        // The buttons keep these for themselves.
        AddHandler(PointerPressedEvent, new PointerEventHandler((_, e) =>
        {
            var isFinger = e.Pointer.PointerDeviceType == Microsoft.UI.Input.PointerDeviceType.Touch;
            var at = e.GetCurrentPoint(this).Position;
            // Windows gives a finger a little below it to the button too, and that calls it no click when it lifts out there.
            (isBeside, startsLeft) = (isFinger && (at.X < 0 || at.X > Wide || at.Y < 0 || at.Y > Size), at.X < Wide / 2);
            press = new(isFinger ? TopEdge.StillToTouch : TopEdge.StillWithMouse);
            start = e.GetCurrentPoint(null).Position;
        }), true);
        AddHandler(PointerMovedEvent, new PointerEventHandler((_, e) =>
        {
            if (press is not { } now) return;
            var at = e.GetCurrentPoint(null).Position;
            var far = now.Moved(at.X - start.X, at.Y - start.Y);
            (press, wasDrag) = (now, wasDrag || now.IsDrag);
            if (far is not { } x) return;
            dragged = x;
            Stand();
        }), true);
        // After the button itself has decided whether this was a click.
        AddHandler(PointerReleasedEvent, new PointerEventHandler((_, _) =>
        {
            var act = isBeside && press is { IsDrag: false } ? hasNext && startsLeft ? further : pressed : null;
            LetGo();
            act?.Invoke();
        }), true);
        AddHandler(PointerCaptureLostEvent, new PointerEventHandler((_, _) => LetGo()), true);
        // Taken away by Windows: back to where it was.
        AddHandler(PointerCanceledEvent, new PointerEventHandler((_, _) => { (press, dragged, wasDrag, isBeside) = (null, 0, false, false); Stand(); }), true);
        Look(byFinger: false, onTips: false, hasFiles: false);
    }

    /// How high it is, and how wide.
    public double Size { get; private set; } = 32;
    double Wide => !hasNext ? Size : byFinger ? 88 : 72;
    /// From the left.
    public double Middle { get; private set; }
    /// It went somewhere else, and what hangs below it goes along.
    public event Action? Stands;

    public void Fit(double width) { this.width = width; Stand(); }
    /// What the mouse reads when it rests on one of them.
    public void Hint(string? controls, string? next) { ToolTipService.SetToolTip(this.controls, controls); ToolTipService.SetToolTip(this.next, next); }
    public void TakeFocus() => controls.Focus(FocusState.Pointer);

    /// Whether there is a next display. `stays`: its middle stays where it is.
    public void Offer(bool next, bool stays)
    {
        if (hasNext == next) return;
        hasNext = next;
        if (stays && width > 0) place = TopEdge.Place(Middle, Wide, width);
        Shape();
    }

    void Shape()
    {
        (Width, Height) = (Wide, Size);
        next.Visibility = hasNext ? Visibility.Visible : Visibility.Collapsed;
        (controls.Width, controls.Height, next.Width, next.Height) = (hasNext ? Wide / 2 : Size, Size, Wide / 2, Size);
        sign.FontSize = nextSign.FontSize = byFinger ? 16 : 14;
        circle.CornerRadius = new CornerRadius(Size / 2 + 1);
        Stand();
    }

    /// A finger came down on the picture. If it meant the button, that has it from here on, and the picture never hears of it.
    public bool Takes(PointerRoutedEventArgs e)
    {
        var at = e.GetCurrentPoint(this).Position;
        var more = (ForFinger - Size) / 2;
        if (Visibility != Visibility.Visible || press != null || at.X < -more || at.X > Wide + more || at.Y < -more || at.Y > Size + more || !CapturePointer(e.Pointer)) return false;
        (isBeside, startsLeft, press, start) = (true, at.X < Wide / 2, new(TopEdge.StillToTouch), e.GetCurrentPoint(null).Position);
        return true;
    }

    void Go(double to) { place = to; keep(to); Stand(); }

    /// Let go, and it stays there.
    void LetGo()
    {
        var isDrag = press is { IsDrag: true };
        (press, dragged) = (null, 0);
        // The button may hear of it only after this.
        if (wasDrag || isBeside) DispatcherQueue.TryEnqueue(() => (wasDrag, isBeside) = (false, false));
        if (!isDrag) return;
        place = TopEdge.Place(Middle, Wide, width);
        keep(place);
    }

    void Stand()
    {
        if (width <= 0) return;
        Middle = TopEdge.Middle(TopEdge.Place(TopEdge.Middle(place, Wide, width) + dragged, Wide, width), Wide, width);
        Margin = new Thickness(Middle - Wide / 2, Top, 0, 0);
        Stands?.Invoke();
    }

    /// `onTips`: they show it as the place to press.
    public void Look(bool byFinger, bool onTips, bool hasFiles)
    {
        (this.byFinger, Size) = (byFinger, byFinger ? 36 : 32);
        under.Opacity = onTips ? 0 : 1;
        (circle.Background, circle.BorderBrush, sign.Foreground) = onTips ? (Theme.Button, Theme.Button, Theme.ButtonText) : (Theme.Raised, Theme.Line, Theme.Text);
        nextSign.Foreground = sign.Foreground;
        dot.Opacity = hasFiles ? 1 : 0;
        controls.Named(hasFiles ? "Controls, files to save" : "Controls");
        Shape();
    }

    /// The one that opens Controls. A screen reader also moves all of it with this.
    sealed partial class Handle(SmallButton all) : Button
    {
        protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this, all);
    }

    /// For those who can't drag, it is something that can be moved: to the start, the middle or the end of the top edge.
    sealed partial class Peer(Handle owner, SmallButton button) : ButtonAutomationPeer(owner), ITransformProvider
    {
        protected override object GetPatternCore(PatternInterface pattern) => pattern == PatternInterface.Transform ? this : base.GetPatternCore(pattern);
        public bool CanMove => true;
        public bool CanResize => false;
        public bool CanRotate => false;
        /// On the whole screen, in pixels.
        public void Move(double x, double y)
        {
            var now = GetBoundingRectangle();
            var scale = button.XamlRoot?.RasterizationScale ?? 1;
            button.Go(TopEdge.Step(TopEdge.Place(button.Middle + (x - now.X) / scale, button.Wide, button.width)));
        }
        public void Resize(double width, double height) { }
        public void Rotate(double degrees) { }
    }
}
