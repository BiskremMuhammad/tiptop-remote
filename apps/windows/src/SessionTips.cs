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

/// What the mouse and the touchpad do with the picture, on a card over it. One still recognises what is behind. Any press closes it and says
/// nothing to the other computer. The keys that do the same are `SessionView`'s.
sealed partial class SessionTips : Grid
{
    /// Around the card.
    const double Around = 32;

    public SessionTips(Action close)
    {
        Theme.SeeThrough();
        Background = Theme.Cover;
        var title = Ui.Text("Zoom", Theme.Title, null, FontWeights.SemiBold);
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
        List<(FrameworkElement Sign, string Does, string What)> tips =
        [
            (Pinch(), "Pinch on the touchpad", "Zoom"),
            (Ui.Across(5, Key("Ctrl"), Key("Alt")), "Hold and scroll", "Zoom"),
            (Edge(), "Push against an edge", "Move the picture"),
        ];
        // Unless Windows is sure, it stays.
        if (HasTouchpad == false) tips.RemoveAt(0);

        var rows = new Grid { RowSpacing = 20, ColumnSpacing = 16, HorizontalAlignment = HorizontalAlignment.Center };
        rows.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto, MinWidth = 72 });
        rows.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        foreach (var (sign, does, what) in tips)
        {
            rows.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto, MinHeight = 52 });
            var words = Ui.Column(0, Left(does, FontWeights.SemiBold), Left(what, FontWeights.Normal)).With(down: VerticalAlignment.Center);
            sign.With(across: HorizontalAlignment.Center, down: VerticalAlignment.Center);
            foreach (var part in (FrameworkElement[])[sign, words]) { SetRow(part, rows.RowDefinitions.Count - 1); rows.Children.Add(part); }
            SetColumn(words, 1);
        }

        var above = new ScrollViewer { Content = Ui.Column(Around, title, rows), VerticalScrollBarVisibility = ScrollBarVisibility.Auto, IsTabStop = false };
        var start = Ui.Primary("Click anywhere to start", close);
        (start.Padding, start.Margin) = (new Thickness(32, 0, 32, 2), new Thickness(0, Around, 0, 0));
        SetRow(start, 1);
        var inside = new Grid { Children = { above, start } };
        inside.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        inside.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var card = new Border { Background = Theme.Quiet, CornerRadius = new CornerRadius(Theme.Corner.Card), Padding = new Thickness(24), Child = inside };
        Children.Add(Ui.Lift(card, down: 8, blur: 36).With(new Thickness(Around, 0, Around, 0), HorizontalAlignment.Center, VerticalAlignment.Center));
        SizeChanged += (_, _) => card.MaxHeight = Math.Max(ActualHeight - 2 * Around, 160);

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
            Ui.Say(title, $"Zoom. {string.Join(" ", tips.Select(tip => $"{(tip.Does.StartsWith("Hold") ? "Hold Ctrl and Alt and scroll" : tip.Does)}: {tip.What}."))} {start.Content}");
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

    // MARK: Signs

    static Border Key(string name) => new()
    {
        MinWidth = 34, MinHeight = 28, Padding = new Thickness(8, 0, 8, 0), CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1.5), BorderBrush = Theme.Text,
        Child = Ui.Text(name, Theme.Small, null, FontWeights.SemiBold).With(down: VerticalAlignment.Center),
    };

    static Canvas Pinch() => Sign(Finger(24, 36), Finger(48, 16), Line("M15,43 L9,48 M9,42 L9,48 L15,48 M57,9 L63,4 M57,4 L63,4 L63,10"));

    static Canvas Edge()
    {
        var screen = new Rectangle { Width = 57.7, Height = 41.7, RadiusX = 6.85, RadiusY = 6.85, Stroke = Theme.Text, StrokeThickness = 1.7 };
        Canvas.SetLeft(screen, 7.15);
        Canvas.SetTop(screen, 5.15);
        // The usual arrow, in both themes.
        var arrow = Line("M28,18 L28,33.5 L31.7,30.2 L34.2,35.9 L36.9,34.7 L34.4,29.2 L39.4,28.9 Z");
        (arrow.Fill, arrow.Stroke, arrow.StrokeThickness) = (new SolidColorBrush(Theme.Hex(0x241D19)), Theme.White, 1.4);
        return Sign(screen, Line("M44,26 L54,26 M50,22 L54,26 L50,30"), arrow);
    }

    static Canvas Sign(params UIElement[] parts)
    {
        var sign = new Canvas { Width = 72, Height = 52 };
        foreach (var part in parts) sign.Children.Add(part);
        AutomationProperties.SetAccessibilityView(sign, AccessibilityView.Raw);
        return sign;
    }

    static Canvas Finger(double x, double y)
    {
        static Ellipse Circle(double radius, Brush fill)
        {
            var circle = new Ellipse { Width = 2 * radius, Height = 2 * radius, Fill = fill };
            Canvas.SetLeft(circle, -radius);
            Canvas.SetTop(circle, -radius);
            return circle;
        }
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
