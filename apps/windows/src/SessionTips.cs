using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace Tiptop;

enum TipsKind { Zoom, Touch, Mouse }

/// What the mouse and the touchpad do with the picture, or what fingers do, on a card over it. Around the card one still recognises what is behind. Any press closes it and says
/// nothing to the other computer. The keys that do the same are `SessionView`'s.
sealed partial class SessionTips : Grid
{
    /// Around the card.
    const double Around = 32;

    public TipsKind Kind { get; }
    readonly Border card;
    readonly Grid lifted;
    double top;

    /// The card stays below this, where the one round button stands. In the middle as long as there is room.
    public void Below(double top) { if (this.top == top) return; this.top = top; Fit(); }

    void Fit()
    {
        card.MaxHeight = Math.Max(ActualHeight - Math.Max(top, Around) - Around, 160);
        if (top == 0) return;
        lifted.VerticalAlignment = VerticalAlignment.Top;
        lifted.Margin = new Thickness(Around, Math.Max(top, (ActualHeight - card.ActualHeight) / 2), Around, 0);
    }

    /// `isWide`: there is room for two beside each other.
    /// `own`: the key for shortcuts, if there is one.
    public SessionTips(TipsKind kind, bool isWide, string? own, Action close)
    {
        Kind = kind;
        var isZoom = kind == TipsKind.Zoom;
        // All five about zoom are below each other, and fit into the smallest window.
        var (columns, gap) = (isWide && !isZoom ? 2 : 1, isZoom ? 20 : 28);
        Theme.SeeThrough();
        Background = Theme.Cover;
        var name = isZoom && own != null ? "Tips" : kind.ToString();
        var title = Ui.Text(name, Theme.Title, null, FontWeights.SemiBold);
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
        List<(FrameworkElement Sign, string Does, string What)> tips = kind switch
        {
            TipsKind.Touch =>
            [
                (TipSigns.Tap(), "Tap", "Click"), (TipSigns.Hold(), "Hold", "Right click"), (TipSigns.Slide(), "Slide", "Drag"),
                (TipSigns.SlideTwo(), "Slide two fingers", "Scroll"), (TipSigns.Pinch(), "Pinch", "Zoom"),
            ],
            TipsKind.Mouse =>
            [
                (TipSigns.Move(), "Slide", "Move the pointer"), (TipSigns.Tap(), "Tap", "Click"), (TipSigns.TapTwo(), "Tap with two", "Right click"),
                (TipSigns.HoldSlide(), "Hold, then slide", "Drag"), (TipSigns.SlideTwo(), "Slide two fingers", "Scroll"), (TipSigns.Pinch(), "Pinch", "Zoom"),
            ],
            _ =>
            [
                (TipSigns.Pinch(), "Pinch on the touchpad", "Zoom"),
                (TipSigns.WindowsKey(), "Hold and scroll", "Zoom"),
                (TipSigns.WheelDrag(), "Hold the wheel and drag", "Move the picture"),
            ],
        };
        // Unless Windows is sure, it stays.
        if (isZoom && HasTouchpad == false) tips.RemoveAt(0);
        if (isZoom && own != null) tips.AddRange([(TipSigns.Key(own), "Hold", "Shortcuts"), (TipSigns.Key(own), "Hold and press L", "Leave")]);

        var rows = new Grid { RowSpacing = isZoom ? 8 : 14, ColumnSpacing = 16, HorizontalAlignment = HorizontalAlignment.Center };
        for (var i = 0; i < columns; i++)
        {
            rows.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto, MinWidth = 72 });
            rows.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        }
        for (var i = 0; i < tips.Count; i++)
        {
            var (sign, does, what) = tips[i];
            var column = i % columns * 2;
            if (column == 0) rows.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto, MinHeight = 52 });
            var words = Ui.Column(0, Left(does, FontWeights.SemiBold), Left(what, FontWeights.Normal)).With(down: VerticalAlignment.Center);
            sign.With(across: HorizontalAlignment.Center, down: VerticalAlignment.Center);
            foreach (var part in (FrameworkElement[])[sign, words]) { SetRow(part, rows.RowDefinitions.Count - 1); rows.Children.Add(part); }
            sign.Margin = new Thickness(column > 0 ? 16 : 0, 0, 0, 0);
            SetColumn(sign, column);
            SetColumn(words, column + 1);
        }

        var all = Ui.Column(gap, title, rows);
        var above = new ScrollViewer { Content = all, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, IsTabStop = false };
        var start = Ui.Primary(isZoom ? "Click anywhere to start" : "Tap anywhere to start", close);
        (start.Padding, start.Margin) = (new Thickness(32, 0, 32, 2), new Thickness(0, gap, 0, 0));
        SetRow(start, 1);
        var fades = Ui.Fades(above);
        // Cut off between two lines, nothing would show that there is more. Then the list ends a little higher, where a line does, and that line fades.
        void Cut()
        {
            var room = fades.ActualHeight + fades.Margin.Bottom;
            var left = 0.0;
            if (all.ActualHeight > room + 1)
            {
                var ends = rows.Children.OfType<StackPanel>().SelectMany(words => words.Children.OfType<TextBlock>())
                    .Select(line => (At: line.TransformToVisual(all).TransformPoint(new(0, line.ActualHeight)).Y, Near: line.ActualHeight / 4)).ToArray();
                if (!ends.Any(line => Math.Abs(line.At - room) <= line.Near)) left = room - ends.Select(line => line.At).Where(at => at < room).DefaultIfEmpty(room).Max();
            }
            if (Math.Abs(fades.Margin.Bottom - left) > 1) fades.Margin = new Thickness(0, 0, 0, left);
        }
        fades.SizeChanged += (_, _) => Cut();
        all.SizeChanged += (_, _) => Cut();
        var inside = new Grid { Children = { fades, start } };
        inside.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        inside.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        card = new Border { Background = Theme.Panel, CornerRadius = new CornerRadius(Theme.Corner.Card), Padding = new Thickness(24), Child = inside };
        Children.Add(lifted = Ui.Lift(card, down: 8, blur: 36).With(new Thickness(Around, 0, Around, 0), HorizontalAlignment.Center, VerticalAlignment.Center));
        SizeChanged += (_, _) => Fit();

        card.SizeChanged += (_, _) => Fit();

        // Not before the button is up again, or its release would be the other computer's.
        var isDown = false;
        // The list takes presses for itself, so also those that somebody had already. The button knows by itself.
        AddHandler(PointerPressedEvent, new PointerEventHandler((_, e) => { if (Ui.IsInside(e.OriginalSource as DependencyObject, start)) return; isDown = CapturePointer(e.Pointer); e.Handled = true; }), true);
        AddHandler(PointerReleasedEvent, new PointerEventHandler((_, e) => { if (!isDown) return; e.Handled = true; close(); }), true);
        PointerWheelChanged += (_, e) => e.Handled = true;

        (IsTabStop, UseSystemFocusVisuals) = (true, false);
        AutomationProperties.SetName(this, "Tips");
        Loaded += (_, _) =>
        {
            Focus(FocusState.Programmatic);
            Ui.Say(title, $"{name}. {string.Join(" ", tips.Select(tip => $"{(!isZoom ? tip.Does : tip.Does switch { "Hold and scroll" => "Hold the Windows key and scroll", "Hold" => $"Hold {own}", "Hold and press L" => $"Hold {own} and press L", _ => tip.Does })}: {tip.What}."))} {start.Content}");
        };
    }

#if DEMO
    static bool? HasTouchpad => Demo.IsOn ? Demo.Has("--touchpad") : Native.HasTouchpad();
#else
    static bool? HasTouchpad => Native.HasTouchpad();
#endif

    static TextBlock Left(string words, Windows.UI.Text.FontWeight weight)
    {
        var line = Ui.Text(words, Theme.Body, null, weight);
        (line.TextAlignment, line.HorizontalAlignment) = (TextAlignment.Left, HorizontalAlignment.Left);
        return line;
    }
}

/// Fingertips, arrows and keys, on a ground of 72 x 52. They don't turn round from right to left, because fingers don't.
static class TipSigns
{
    public static Border Key(string name) => new()
    {
        MinWidth = 34, MinHeight = 28, Padding = new Thickness(8, 0, 8, 0), CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1.5), BorderBrush = Theme.Text,
        Child = Ui.Text(name, Theme.Small, null, FontWeights.SemiBold).With(down: VerticalAlignment.Center),
    };

    /// The usual arrow, 20 high, in both themes. Half of `edge` is seen, white around it.
    public static Canvas Arrow(double edge)
    {
        const string shape = "M0,0 L0,15.5 L3.7,12.2 L6.2,17.9 L8.9,16.7 L6.4,11.2 L11.4,10.9 Z";
        var (around, inside) = (Line(shape), Line(shape));
        (around.Fill, around.Stroke, around.StrokeThickness) = (Theme.White, Theme.White, edge);
        (inside.Fill, inside.StrokeThickness) = (new SolidColorBrush(Theme.Hex(0x241D19)), 0);
        return new Canvas { Children = { around, inside } };
    }

    public static Canvas Tap() => Sign(Ring(36, 26, 14), Finger(36, 26));
    public static Canvas Hold() => Sign(Ring(36, 26, 20), Ring(36, 26, 14), Finger(36, 26));
    public static Canvas Slide() => Sign(Finger(20, 26), Line("M33,26 L53,26 M47,20 L53,26 L47,32"));
    public static Canvas SlideTwo() => Sign(Finger(27, 26), Finger(45, 26), Line("M36,15 L36,5 M32.5,8.5 L36,5 L39.5,8.5 M36,37 L36,47 M32.5,43.5 L36,47 L39.5,43.5"));
    public static Canvas TapTwo() => Sign(Finger(27, 26), Finger(45, 26), Ring(27, 26, 12.5), Ring(45, 26, 12.5));
    public static Canvas HoldSlide() => Sign(Finger(20, 26), Ring(20, 26, 14), Line("M40,26 L56,26 M50,20 L56,26 L50,32"));
    public static Canvas Move()
    {
        var arrow = Arrow(3);
        arrow.RenderTransform = new ScaleTransform { ScaleX = 1.25, ScaleY = 1.25 };
        Canvas.SetLeft(arrow, 45);
        Canvas.SetTop(arrow, 12);
        // The way of the finger, in dots.
        return Sign(Finger(18, 34), Line("M28,30 L28.9,29.5 M31.4,28 L32.3,27.4 M34.9,25.9 L35.7,25.4"), arrow);
    }

    public static Canvas Pinch() => Sign(Finger(24, 36), Finger(48, 16), Line("M15,43 L9,48 M9,42 L9,48 L15,48 M57,9 L63,4 M57,4 L63,4 L63,10"));

    /// The Windows key, with its sign.
    public static Canvas WindowsKey()
    {
        var parts = new List<UIElement> { Box(19, 12, 34, 28, 8, 1.5) };
        foreach (var x in (double[])[29.75, 36.75]) foreach (var y in (double[])[19.75, 26.75]) parts.Add(Box(x, y, 5.5, 5.5, 0.6, fill: Theme.Text));
        return Sign([.. parts]);
    }

    /// A mouse whose wheel is pressed.
    public static Canvas WheelDrag() => Sign(Box(12, 7, 26, 38, 13, 1.7), Box(22, 13, 6, 12, 3, fill: Theme.Accent), Line("M46,26 L60,26 M54,20 L60,26 L54,32"));

    /// `line`: how thick, on its edge. Windows draws it inside of the shape.
    static Rectangle Box(double x, double y, double width, double height, double corner, double line = 0, Brush? fill = null)
    {
        var box = new Rectangle { Width = width + line, Height = height + line, RadiusX = corner + line / 2, RadiusY = corner + line / 2, Fill = fill, Stroke = line > 0 ? Theme.Text : null, StrokeThickness = line };
        Canvas.SetLeft(box, x - line / 2);
        Canvas.SetTop(box, y - line / 2);
        return box;
    }

    static Canvas Sign(params UIElement[] parts)
    {
        var sign = new Canvas { Width = 72, Height = 52 };
        foreach (var part in parts) sign.Children.Add(part);
        AutomationProperties.SetAccessibilityView(sign, AccessibilityView.Raw);
        return sign;
    }

    static Ellipse Circle(double radius, Brush? fill)
    {
        var circle = new Ellipse { Width = 2 * radius, Height = 2 * radius, Fill = fill };
        Canvas.SetLeft(circle, -radius);
        Canvas.SetTop(circle, -radius);
        return circle;
    }

    static Canvas Ring(double x, double y, double radius)
    {
        // Windows draws a line inside of its shape, not on its edge.
        var circle = Circle(radius + 0.8, null);
        (circle.Stroke, circle.StrokeThickness, circle.Opacity) = (Theme.Accent, 1.6, 0.55);
        var ring = new Canvas { Children = { circle } };
        Canvas.SetLeft(ring, x);
        Canvas.SetTop(ring, y);
        return ring;
    }

    static Canvas Finger(double x, double y)
    {
        var finger = new Canvas { Children = { Circle(8, Theme.Accent), Circle(3.4, Theme.Panel) } };
        Canvas.SetLeft(finger, x);
        Canvas.SetTop(finger, y);
        return finger;
    }

    static Microsoft.UI.Xaml.Shapes.Path Line(string data)
    {
        var line = (Microsoft.UI.Xaml.Shapes.Path)XamlReader.Load($"<Path {Ui.Namespaces} Data=\"{data}\" StrokeThickness=\"1.7\" StrokeStartLineCap=\"Round\" StrokeEndLineCap=\"Round\" StrokeLineJoin=\"Round\" />");
        line.Stroke = Theme.Text;
        return line;
    }
}
