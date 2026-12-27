namespace Tiptop;

/// How much of the title bar belongs to Windows' own buttons.
sealed class CaptionRoom
{
    public double Width { get; private set; } = 146;

    /// While the window can't be seen, Windows may answer anything, even less than nothing, and no column can be that wide. So the last good answer stays.
    public double Look(bool isSeen, int inset, double scale)
    {
        if (isSeen && inset >= 0 && scale > 0) Width = inset / scale + 4;
        return Width;
    }
}
