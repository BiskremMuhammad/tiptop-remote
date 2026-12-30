namespace Tiptop;

/// Where the one round button of the small controls stands along the top edge. The same on every platform.
static class TopEdge
{
    /// Before the corners of the screen.
    public const double Margin = 12;
    /// Before a drag begins it is a press.
    public const double StillWithMouse = 4, StillToTouch = 8;

    /// `place` is 0 at the left end, 1 at the right one, so that it means the same when the room changes. The answer is the middle of the button.
    public static double Middle(double place, double size, double width)
    {
        var (first, last) = Ends(size, width);
        return first + (last - first) * Math.Clamp(place, 0, 1);
    }
    public static double Place(double middle, double size, double width)
    {
        var (first, last) = Ends(size, width);
        return last > first ? Math.Clamp((middle - first) / (last - first), 0, 1) : 0.5;
    }
    static (double, double) Ends(double size, double width)
    {
        var (first, last) = (Margin + size / 2, width - Margin - size / 2);
        return last > first ? (first, last) : (width / 2, width / 2);
    }

    /// For those who can't drag: the start, the middle and the end, whichever is closest.
    public static double Step(double place) => place < 0.25 ? 0 : place > 0.75 ? 1 : 0.5;

    /// The next of those three to the left (-1) or to the right (1). Nothing at the end.
    public static double? Next(double place, int by) => by < 0 ? place > 0.51 ? 0.5 : place > 0.01 ? 0 : null : place < 0.49 ? 0.5 : place < 0.99 ? 1 : null;

    /// Where something this wide begins that hangs below the button. Never closer to the sides than the button itself.
    public static double Below(double middle, double wide, double width) => Math.Max(Margin, Math.Min(middle - wide / 2, width - Margin - wide));
}

/// One press on the round button: it opens Controls, or drags the button. Never both.
struct PressOrDrag(double still)
{
    public bool IsDrag { get; private set; }
    /// How far it went since it came down. The answer is how far the button goes along, nothing while it is still a press. Once it is a drag it
    /// stays one, also back where it began.
    public double? Moved(double x, double y)
    {
        if (Math.Sqrt(x * x + y * y) >= still) IsDrag = true;
        return IsDrag ? x : null;
    }
}
