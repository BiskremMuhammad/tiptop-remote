namespace Tiptop;

/// How close the picture of an open computer is, and in which steps. 1 shows all of it. The same steps as on the Mac. Where the picture is
/// then, only the engine knows.
static class ZoomSteps
{
    public const double Most = 5;
    static readonly double[] all = [1, 1.25, 1.5, 2, 3, 4, Most];
    /// A pinch stops between two steps, and rounding must not make a step of nothing.
    const double close = 0.005;

    public static bool IsFit(double zoom) => zoom < 1 + close;
    /// Null at the end.
    public static double? Closer(double zoom) => all.Where(step => step > zoom + close).Select(step => (double?)step).FirstOrDefault();
    public static double? Further(double zoom) => all.Where(step => step < zoom - close).Select(step => (double?)step).LastOrDefault();

    public static int Percent(double zoom) => (int)Math.Round(zoom * 100);
    public static string Words(double zoom) => IsFit(zoom) ? "Fit" : $"{Percent(zoom)}\u00A0%";
    public static string Spoken(double zoom) => IsFit(zoom) ? "Zoom, fit" : $"Zoom, {Percent(zoom)} percent";
}

/// The wheel, the touchpad and the mouse at an edge, while a computer is open.
sealed class Zooming
{
    /// The Windows key is held alone: `holdsKey`. Or it is a pinch on the touchpad: Windows says Ctrl, and nobody holds one. Everything else is a turn for
    /// the other computer, also with a Ctrl that is really held.
    public static bool IsMeant(bool holdsKey, bool saysControl, bool holdsControl) => holdsKey || saysControl && !holdsControl;

    double wanted = 1;
    TimeSpan last = TimeSpan.MinValue / 2;

    /// The zoom after so many notches, or parts of one. Close to the whole picture it shows all of it. Many small parts still add up there, as
    /// long as they come one after the other.
    public double Turn(double notches, double zoom, TimeSpan now)
    {
        if (now - last > TimeSpan.FromSeconds(0.5)) wanted = zoom;
        last = now;
        wanted = Math.Clamp(wanted * Math.Pow(1.1, notches), 1, ZoomSteps.Most);
        return wanted < 1.05 ? 1 : wanted;
    }

    /// How fast the picture goes when the mouse is here, along one side that is so long. In a second, and faster closer to the edge. More than
    /// nothing at its beginning, less at its end.
    public static double Push(double at, double length)
    {
        const double edge = 32;
        static double Speed(double away) => away >= edge ? 0 : 200 + 1000 * (1 - Math.Max(away, 0) / edge);
        if (length < 2 * edge) return 0;
        return at < length / 2 ? Speed(at) : 0 - Speed(length - at);
    }
}

/// The wheel pressed on a zoomed picture. It waits: moved, it is ours and takes the picture along, and otherwise it was a click for the other computer.
sealed class WheelDrag
{
    /// Until here a hand only trembles.
    const double Far = 4;
    (double X, double Y) from;

    public bool IsDown { get; private set; }
    public bool Moves { get; private set; }
    /// The place on the other computer's screen that was pressed. The picture may have changed under the mouse since.
    public (double X, double Y) Spot { get; private set; }

    public void Press(double x, double y, (double X, double Y) spot) => (IsDown, Moves, from, Spot) = (true, false, (x, y), spot);

    /// How far the picture goes with it. The first time all of the way at once, so that it stays under the mouse.
    public (double X, double Y) To(double x, double y)
    {
        var (dx, dy) = (x - from.X, y - from.Y);
        if (!IsDown || !Moves && Math.Sqrt(dx * dx + dy * dy) <= Far) return (0, 0);
        (Moves, from) = (true, (x, y));
        return (dx, dy);
    }

    /// Whether it was a click.
    public bool LetGo() { var isClick = IsDown && !Moves; Forget(); return isClick; }
    /// Neither. Its release says nothing any more.
    public void Forget() => (IsDown, Moves) = (false, false);
}
