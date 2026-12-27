namespace Tiptop;

/// Where a device is in its picture, as fractions of it.
readonly record struct Bounds(double X, double Y, double Width, double Height)
{
    /// About where most of them are, for the moment before one was measured.
    public static readonly Bounds Usual = new(0.12, 0.16, 0.76, 0.7);

    /// `pixels`: 4 bytes each, the last one how solid it is. `floor`: the device's lower edge from the large picture, which is more exact.
    public static Bounds Of(ReadOnlySpan<byte> pixels, int width, int height, double? floor)
    {
        var (left, right, top, bottom) = (width, -1, height, -1);
        for (var y = 0; y < height; y++)
            for (var x = 0; x < width; x++)
                if (pixels[(y * width + x) * 4 + 3] > 127) (left, right, top, bottom) = (Math.Min(left, x), Math.Max(right, x), Math.Min(top, y), y);
        if (right < 0) return Usual;
        var above = (double)top / height;
        return new((double)left / width, above, (right + 1.0 - left) / width, (floor ?? (bottom + 1.0) / height) - above);
    }
}

/// Where everything is on the home screen when it shows the computers as a list. The designer's numbers for the Mac, the same as
/// `HomeList` in RemoteKit. With few computers the rows are larger, as long as all of them fit.
/// `Extra`: how much higher the rows are together because of a long message in one of them.
sealed record HomeList(double Width, double Height, int Count, double Extra = 0)
{
    /// Where the first row may begin, and what always stays free at the bottom.
    public const double Top = 48, Least = 16;
    /// From the left edge of a row to the place for the picture, and from there to the words.
    public const double Inset = 12, Gap = 16;
    public const double NameSize = 15, StateSize = 13;
    /// How high the fade at the bottom is, when there is more than fits.
    public const double Fade = 48;
    const double Smallest = 84, Largest = 104;

    double Room => Math.Max(0, Height - Least - Top);
    double Free => Room - Count * Row - Extra;
    double Between(double least, double most) => least + (most - least) * Q;

    /// 0 for the smallest rows, 1 for the largest. Every measure with a range follows it.
    public double Q => Math.Clamp((Room / Math.Max(1, Count) - Smallest) / (Largest - Smallest), 0, 1);
    public double Row => Between(Smallest, Largest);
    /// How wide the place for the picture is.
    public double Slot => Between(104, 128);
    /// How large the device itself may be there, without the air around it in its picture.
    public (double Width, double Height) Device => (Between(88, 112), Between(60, 76));
    public double Wide => Math.Max(0, Math.Min(560, Width - 48));
    public bool Scrolls => Free < -0.01;
    /// Where the first row is before anybody scrolls, and what stays free below the last one. Scrolled to the end, that one stands clear of the fade.
    public double First => Top + Math.Max(0, Free) * 0.44;
    public double Below => Scrolls ? Fade : Least;

    /// The middle of the whole picture inside a row, and its width, so that the device itself stands in the middle of its place.
    public (double X, double Y, double Width) Picture(Bounds device)
    {
        var width = Math.Min(Device.Width / device.Width, Device.Height / device.Height / 0.8);
        return (Slot / 2 - (device.X + device.Width / 2 - 0.5) * width, Row / 2 - 1 - (device.Y + device.Height / 2 - 0.5) * width * 0.8, width);
    }
}
