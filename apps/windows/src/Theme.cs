using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Windows.Foundation;
using Windows.UI;
using Windows.UI.ViewManagement;

namespace Tiptop;

/// Deep, warm and quiet. The same colours as `Theme.swift`. Brushes change in place, so everything follows at once.
static class Theme
{
    public static readonly SolidColorBrush Base = new(), Text = new(), Soft = new(), Line = new(), Fill = new(), Button = new(),
        ButtonText = new(), Panel = new(), Accent = new(), Raised = new(), GoogleLine = new(), AppleFill = new(), AppleText = new(), Online = new(Hex(0x6FA36B)), White = new(Hex(0xFFFFFF)), Selection = new(Hex(0x9F5437)), GoogleText = new(Hex(0x1F1F1F)), Knob = new(Hex(0xFFFFFF)), Clear = new(Hex(0, 0)), Black = new(Hex(0)), Veil = new();
    /// Around the question about the weekly report: paler, because the letter stands over the computer.
    public static readonly SolidColorBrush PaleVeil = new();
    /// Over another computer's picture, around the card with the tips. See `SeeThrough`.
    public static readonly SolidColorBrush Cover = new();
    /// Of a switch that is off.
    public static readonly SolidColorBrush Track = new();
    public static readonly RadialGradientBrush Glow = Radial(0.5, 0.38, 0.72), Shadow = Radial(0.5, 0.5, 0.5);
    /// At the top of a card 400 wide, behind the letter.
    public static readonly RadialGradientBrush CardGlow = new() { MappingMode = BrushMappingMode.Absolute, Center = new Point(200, 0), GradientOrigin = new Point(200, 0), RadiusX = 260, RadiusY = 170 };
    /// What scrolls out of a list fades away, at its top and at its bottom.
    public static readonly LinearGradientBrush FadeAbove = Down(), FadeBelow = Down();
    /// The same in a panel.
    public static readonly LinearGradientBrush FadePanel = Down();
    /// The sizes of text and the corners, by the names in `design/DESIGN.md`.
    public const double Title = 28, Heading = 20, Body = 15, Small = 13;
    public static class Corner { public const double Inner = 10, Field = 14, Group = 20, Card = 26; }
    /// Of every shadow.
    public static (Color Color, float Strength) Shade { get; private set; }
    static readonly UISettings system = new();

    /// How much bigger the person has made all text in Windows. 1 is normal.
    public static double TextScale => system.TextScaleFactor;

    /// Told after the colours changed.
    public static event Action? Changed;
    public static bool IsDark { get; private set; }

    public static void Apply(string appearance)
    {
        var background = system.GetColorValue(UIColorType.Background);
        IsDark = appearance == "dark" || appearance != "light" && background.R + background.G + background.B < 384;
        void Set(SolidColorBrush brush, Color light, Color dark) => brush.Color = IsDark ? dark : light;
        Set(Base, Hex(0xEFEAE4), Hex(0x171210));
        Set(Veil, Hex(0xEFEAE4, 0.7), Hex(0x171210, 0.7));
        Set(PaleVeil, Hex(0xEFEAE4, 0.88), Hex(0x171210, 0.88));
        Set(Text, Hex(0x241D19), Hex(0xF5EEE7));
        Set(Soft, Hex(0x695E56), Hex(0xAB9D92));
        Set(Line, Hex(0x3C281C, 0.1), Hex(0xFFEBDC, 0.09));
        Set(Fill, Hex(0x463022, 0.07), Hex(0xFFEBDC, 0.08));
        Set(Track, Hex(0xD9D6D2), Hex(0x4A423D));
        Set(Button, Hex(0x2A211C), Hex(0xF3E9DF));
        Set(ButtonText, Hex(0xFBF7F2), Hex(0x231A15));
        Set(Panel, Hex(0xFBF9F6), Hex(0x2A211D));
        Set(Raised, Hex(0xFFFFFF), Hex(0x4A3D36));
        Set(GoogleLine, Hex(0x747775), Hex(0, 0));
        Set(AppleFill, Hex(0), Hex(0xFFFFFF));
        Set(AppleText, Hex(0xFFFFFF), Hex(0));
        Set(Accent, Hex(0x9F5437), Hex(0xDD9A76));
        var glow = IsDark ? Hex(0x241C18) : Hex(0xF8F5F1);
        Fade(Glow, glow, 1);
        Fade(CardGlow, glow, 1);
        // The ground up there, where a third of the light behind the computer is left. Slow at its end, or a dark device would show a straight edge there.
        Fade(FadeAbove, Mix(Base.Color, glow, 0.33), (0, 1), (0.3, 0.88), (0.65, 0.45), (1, 0));
        Fade(FadeBelow, Base.Color, (0, 0), (1, 0.9));
        Fade(FadePanel, Panel.Color, (0, 0), (1, 1));
        Shade = IsDark ? (Hex(0), 0.42f) : (Hex(0x4A3020), 0.2f);
        Fade(Shadow, Shade.Color, Shade.Strength);
        SeeThrough();
        Changed?.Invoke();
    }

    /// One recognises what is behind, unless the person asked Windows for less of that, or for more contrast. Windows doesn't tell when that changes.
    public static void SeeThrough()
    {
        var isSolid = !system.AdvancedEffectsEnabled || Native.IsHighContrast();
        Cover.Color = Color.FromArgb((byte)Math.Round((isSolid ? 0.94 : 0.35) * 255), Base.Color.R, Base.Color.G, Base.Color.B);
    }

    /// Windows switched between light and dark. It says so on a thread of its own.
    public static void Follow(Action changed) => system.ColorValuesChanged += (_, _) => changed();
    public static bool IsStill => !system.AnimationsEnabled;

    public static Color Hex(uint rgb, double opacity = 1) =>
        Color.FromArgb((byte)Math.Round(opacity * 255), (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb);

    static RadialGradientBrush Radial(double x, double y, double radius) => new()
    {
        Center = new Point(x, y), GradientOrigin = new Point(x, y), RadiusX = radius, RadiusY = radius,
    };

    static LinearGradientBrush Down() => new() { StartPoint = new Point(0, 0), EndPoint = new Point(0, 1) };

    static Color Mix(Color one, Color other, double share)
    {
        byte Part(byte from, byte to) => (byte)Math.Round(from + (to - from) * share);
        return Color.FromArgb(255, Part(one.R, other.R), Part(one.G, other.G), Part(one.B, other.B));
    }

    static void Fade(LinearGradientBrush brush, Color color, params (double At, double Strength)[] stops)
    {
        brush.GradientStops.Clear();
        foreach (var (at, strength) in stops) brush.GradientStops.Add(new GradientStop { Offset = at, Color = Color.FromArgb((byte)(255 * strength), color.R, color.G, color.B) });
    }

    static void Fade(RadialGradientBrush brush, Color color, double strength)
    {
        brush.GradientStops.Clear();
        // As soft as a blur: the middle keeps its colour, the edge has none.
        for (var i = 0; i <= 8; i++)
        {
            var at = i / 8.0;
            var left = (1 + Math.Cos(at * Math.PI)) / 2;
            brush.GradientStops.Add(new GradientStop { Offset = at, Color = Color.FromArgb((byte)(255 * strength * left), color.R, color.G, color.B) });
        }
    }
}

/// Movement with the same curves as on the Mac.
static class Motion
{
    public static readonly (double X1, double Y1, double X2, double Y2, int Ms) Settle = (0.3, 0.9, 0.3, 1, 600), Glide = (0.3, 0.9, 0.3, 1, 500), Dive = (0.65, 0, 0.2, 1, 800), Quick = (0, 0, 0.58, 1, 300), Soon = (0, 0, 0.58, 1, 250), Light = (0, 0, 0.58, 1, 600);

    public static CompositeTransform Transform(UIElement element)
    {
        if (element.RenderTransform is CompositeTransform own) return own;
        element.RenderTransformOrigin = new Point(0.5, 0.5);
        return (CompositeTransform)(element.RenderTransform = new CompositeTransform());
    }

    /// Moves `path` of `target` to a value, from where it is now or from `start`. With a `start` it can also `wait` there for some milliseconds.
    public static void To(DependencyObject target, string path, double value, (double, double, double, double, int) curve, bool still = false, double? start = null, int wait = 0)
    {
        var (x1, y1, x2, y2, ms) = curve;
        var move = new DoubleAnimationUsingKeyFrames { EnableDependentAnimation = false };
        var time = TimeSpan.FromMilliseconds(still || Theme.IsStill ? 0 : ms);
        if (start is { } first && time > TimeSpan.Zero)
        {
            move.KeyFrames.Add(new DiscreteDoubleKeyFrame { KeyTime = TimeSpan.Zero, Value = first });
            if (wait > 0)
            {
                var begin = TimeSpan.FromMilliseconds(wait);
                move.KeyFrames.Add(new DiscreteDoubleKeyFrame { KeyTime = begin, Value = first });
                time += begin;
            }
        }
        move.KeyFrames.Add(new SplineDoubleKeyFrame
        {
            KeyTime = time, Value = value, KeySpline = new KeySpline { ControlPoint1 = new Point(x1, y1), ControlPoint2 = new Point(x2, y2) },
        });
        Storyboard.SetTarget(move, target);
        Storyboard.SetTargetProperty(move, path);
        var board = new Storyboard();
        board.Children.Add(move);
        board.Begin();
    }

    public static void Fade(UIElement element, bool show, (double, double, double, double, int)? curve = null)
    {
        element.IsHitTestVisible = show;
        To(element, "Opacity", show ? 1 : 0, curve ?? Quick);
    }

    /// Something new on the screen comes in softly, `from` that many pixels lower.
    public static void Arrive(UIElement element, double from = 10)
    {
        var place = Transform(element);
        if (Theme.IsStill) { element.Opacity = 1; place.TranslateY = 0; return; }
        element.Opacity = 0;
        place.TranslateY = from;
        To(element, "Opacity", 1, Settle);
        To(place, "TranslateY", 0, Settle);
    }
}
