namespace Tiptop;

/// The file that licences/licences.py writes, cut into the paragraphs of the page.
static class LicenceText
{
    public enum Kind { Name, Licence, Text }
    /// `Above` is the free space over it.
    public sealed record Piece(Kind Kind, string Text, double Above);

    public static List<Piece> Read(string file)
    {
        var pieces = new List<Piece>();
        // Git may have given the file the line ends of Windows.
        foreach (var block in file.Replace("\r\n", "\n").Split("\n\n"))
        {
            var text = block.Trim('\n');
            if (text == "") continue;
            if (text.StartsWith("@@ ") && text.Split('\n') is [var name, var licence])
            {
                pieces.Add(new(Kind.Name, name[3..], 36));
                pieces.Add(new(Kind.Licence, licence, 4));
            }
            else pieces.Add(new(Kind.Text, text, pieces.Count == 0 ? 0 : pieces[^1].Kind == Kind.Licence ? 12 : 10));
        }
        return pieces;
    }
}
