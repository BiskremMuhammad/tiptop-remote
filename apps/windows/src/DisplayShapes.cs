namespace Tiptop;

/// One display of the other computer, where it stands on the desk. The first of a list is the main one.
readonly record struct Desk(uint Id, int X, int Y, double Width, double Height);

/// Where the shape of a display stands in the panel.
readonly record struct Spot(double Left, double Top, double Width, double Height)
{
    public double Right => Left + Width;
    public double Bottom => Top + Height;
    public double X => Left + Width / 2;
    public double Y => Top + Height / 2;
}

/// The same as on every other platform.
static class DisplayShapes
{
    public const double Gap = 4, Highest = 96;
    /// Smaller ones can't be pressed well.
    public const double LeastWithMouse = 28, LeastToTouch = 44;

    /// As on the desk, at most so wide and high, in the order of the list. If one would be too small, all stand in rows.
    public static Spot[] Spots(IReadOnlyList<Desk> displays, double width, double high, double least)
    {
        if (displays.Count == 0) return [];
        double left = displays.Min(one => one.X), top = displays.Min(one => one.Y);
        // As if each had half a gap around it.
        var scale = Math.Min((width + Gap) / (displays.Max(one => one.X + one.Width) - left), (high + Gap) / (displays.Max(one => one.Y + one.Height) - top));
        Spot[] real = [.. displays.Select(one => new Spot((one.X - left) * scale, (one.Y - top) * scale, one.Width * scale - Gap, one.Height * scale - Gap))];
        return real.All(one => one.Width >= least && one.Height >= least) ? real : Rows(displays, width);
    }

    /// All equally big: from left to right, then from top to bottom.
    static Spot[] Rows(IReadOnlyList<Desk> displays, double width)
    {
        const double high = 52;
        var wide = displays.Count > 3 ? 52.0 : 76;
        var many = Math.Max((int)((width + Gap) / (wide + Gap)), 1);
        var order = Enumerable.Range(0, displays.Count).OrderBy(i => displays[i].X).ThenBy(i => displays[i].Y).ToList();
        return [.. displays.Select((_, i) => order.IndexOf(i)).Select(i => new Spot(i % many * (wide + Gap), i / many * (high + Gap), wide, high))];
    }

    /// The one to press next with an arrow key: the closest on that side. One that is also to the side counts as farther. Null: there is none.
    public static int? Neighbour(IReadOnlyList<Spot> spots, int from, int x, int y)
    {
        var here = spots[from];
        double Far(Spot one)
        {
            var (dx, dy) = (one.X - here.X, one.Y - here.Y);
            var (along, beside) = x != 0 ? (dx * x, Math.Abs(dy)) : (dy * y, Math.Abs(dx));
            return along < 1 || beside > along * 2 && beside > (x != 0 ? here.Height : here.Width) ? double.MaxValue : along + 2 * beside;
        }
        var best = Enumerable.Range(0, spots.Count).Where(i => i != from).Select(i => (Far: Far(spots[i]), i)).DefaultIfEmpty((double.MaxValue, 0)).Min();
        return best.Item1 < double.MaxValue ? best.Item2 : null;
    }

    /// The one after it, and after the last the first.
    public static Desk? Next(IReadOnlyList<Desk> displays, uint? now)
    {
        if (displays.Count == 0) return null;
        var at = -1;
        for (var i = 0; i < displays.Count; i++) if (displays[i].Id == now) at = i;
        return displays[(at + 1) % displays.Count];
    }

    public static string Name(int number) => $"Display {number}";
    /// For a screen reader, in the panel.
    public static string Spoken(int number) => number == 1 ? "Display 1, main" : Name(number);
}
