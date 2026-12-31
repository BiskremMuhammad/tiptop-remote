namespace Tiptop;

/// Where everything stands in the panel of the shortcuts: the pictures of the displays, the tiles, and the lines between them.
sealed record ShortcutPlan(double Width, double Height, Spot[] Pictures, Spot[] Tiles, Spot[] Lines)
{
    /// Between two tiles, between two pictures, and on each side of a line.
    const double Gap = 4, Apart = 12, Air = 16;
    const double Narrowest = 48;
    static readonly double[] heights = [92, 72, 56];

    /// The first way that fits into `room`: one row, the displays above the rest, or tiles in rows of three. `widths`: of the tiles. With displays the
    /// first one switches between them. `groups`: how many of the others belong together. `high`: a tile.
    public static ShortcutPlan Of(IReadOnlyList<Desk> displays, double[] widths, int[] groups, double high, double room)
    {
        var first = displays.Count > 0 ? 1 : 0;
        var rest = widths.Sum() - (first > 0 ? widths[0] : 0) + Gap * (widths.Length - first - groups.Length) + (2 * Air + 1) * (groups.Length - 1);
        List<Spot> tiles = [], lines = [];
        if (first == 0 && rest <= room)
        {
            Row(0, 0);
            return new(rest, high, [], [.. tiles], [.. lines]);
        }
        if (first > 0 && rest <= room && widths[0] <= room)
        {
            var beside = Strip.Of(displays, widths[0], room - rest - 2 * Air - 1, high, onlyLargest: true);
            var strip = beside ?? Strip.Of(displays, widths[0], room, high)!;
            var wide = beside != null ? strip.Wide + 2 * Air + 1 + rest : Math.Max(strip.Wide, rest);
            var (pictures, next) = strip.Put(beside != null ? strip.Wide : wide);
            tiles.Add(next!.Value);
            lines.Add(beside != null ? new(strip.Wide + Air, 8, 1, high - 16) : new(0, strip.High + Air, wide, 1));
            if (beside != null) Row(strip.Wide + 2 * Air + 1, 0); else Row((wide - rest) / 2, strip.High + 2 * Air + 1);
            return new(wide, tiles[^1].Bottom, pictures, [.. tiles], [.. lines]);
        }
        return Threes(displays, widths, high, room);

        void Row(double x, double y)
        {
            var at = first;
            for (var group = 0; group < groups.Length; group++)
            {
                if (group > 0) { lines.Add(new(x + Air, y + 8, 1, high - 16)); x += 2 * Air + 1; }
                for (var i = 0; i < groups[group]; i++, at++) { tiles.Add(new(x, y, widths[at], high)); x += widths[at] + Gap; }
                x -= Gap;
            }
        }
    }

    /// Only in large text: all tiles equally wide, without lines.
    static ShortcutPlan Threes(IReadOnlyList<Desk> displays, double[] widths, double high, double room)
    {
        var widest = widths.Max();
        var many = new[] { 3, 2 }.FirstOrDefault(count => count * widest + (count - 1) * Gap <= room, 1);
        var strip = displays.Count > 0 ? Strip.Of(displays, null, room, high) : null;
        var width = Math.Max(Math.Min(many * widest + (many - 1) * Gap, room), strip?.Wide ?? 0);
        var wide = (width - (many - 1) * Gap) / many;
        var top = strip == null ? 0 : strip.High + Air;
        var tiles = widths.Select((_, i) =>
        {
            var row = i / many;
            var here = Math.Min(widths.Length - row * many, many);
            return new Spot((width - here * wide - (here - 1) * Gap) / 2 + i % many * (wide + Gap), top + row * (high + Gap), wide, high);
        }).ToArray();
        return new(width, tiles[^1].Bottom, strip?.Put(width).Pictures ?? [], tiles, []);
    }

    /// As wide as the display's own shape, within reason. The other computer says what that is.
    static double Wide(Desk display, double high) => display.Width > 0 && display.Height > 0 ? Math.Clamp(high * display.Width / display.Height, Narrowest, 2 * high) : high;

    /// The pictures, and the tile that belongs to them, on one line or more. The tile comes after the last picture.
    sealed class Strip
    {
        readonly record struct Part(double Before, double Width, double High);
        readonly List<List<Part>> rows = [[]];
        bool hasTile;

        static double Length(List<Part> row) => row.Sum(part => part.Width) + row.Skip(1).Sum(part => part.Before);
        static double Height(List<Part> row) => row.Max(part => part.High);
        public double Wide => rows.Max(Length);
        public double High => rows.Sum(Height) + Apart * (rows.Count - 1);

        /// As large as they fit on one line. If even the smallest don't, they go on below. Null: `onlyLargest`, and those don't fit.
        public static Strip? Of(IReadOnlyList<Desk> displays, double? tile, double room, double high, bool onlyLargest = false)
        {
            foreach (var size in heights)
            {
                var strip = new Strip { hasTile = tile != null };
                List<Part> all = [.. displays.Select(display => new Part(Apart, ShortcutPlan.Wide(display, size), size))];
                if (tile is { } wide) all.Add(new(Air, wide, high));
                strip.rows[0].AddRange(all);
                if (strip.Wide <= room) return strip;
                if (onlyLargest) return null;
                if (size != heights[^1]) continue;
                strip.rows[0].Clear();
                foreach (var part in all)
                {
                    if (strip.rows[^1].Count > 0 && Length(strip.rows[^1]) + part.Before + part.Width > room) strip.rows.Add([]);
                    strip.rows[^1].Add(part);
                }
                return strip;
            }
            return null;
        }

        /// Each line in the middle of `width`.
        public (Spot[] Pictures, Spot? Tile) Put(double width)
        {
            List<Spot> all = [];
            var y = 0.0;
            foreach (var row in rows)
            {
                var x = (width - Length(row)) / 2;
                for (var i = 0; i < row.Count; i++)
                {
                    if (i > 0) x += row[i].Before;
                    all.Add(new(x, y + (Height(row) - row[i].High) / 2, row[i].Width, row[i].High));
                    x += row[i].Width;
                }
                y += Height(row) + Apart;
            }
            return hasTile ? ([.. all[..^1]], all[^1]) : ([.. all], null);
        }
    }
}
