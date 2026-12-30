using System.Globalization;

namespace Tiptop;

/// What is said about files that can be got from the open computer. The same words in all four apps.
static class FileWords
{
    public static string Hint(string computer) => $"Now copy the files on {NameWords.Marked(computer)}";

    /// What the tile says. `copied`: how many files wait there, and the name of the first.
    public static (string Title, string Note, string Spoken) Tile(string computer, (uint Count, string Name)? copied, Func<string, bool> fits)
    {
        if (copied is not var (count, name)) return ("Get files", $"from {NameWords.Marked(computer)}", $"Get files from {computer}");
        var title = count == 1 ? "Get 1 file" : $"Get {count} files";
        var more = count == 1 ? "" : " …";
        return (title, NameWords.Marked(Shorter(name, shorter => fits(shorter + more))) + more, $"{title}, {name}{Rest(count)}");
    }

    public static string Save(uint count, string name) => $"Save “{name}”{Rest(count)}";
    /// On the button, where the name must have room.
    public static string Save(uint count, string name, Func<string, bool> fits) => Save(count, NameWords.Marked(Shorter(name, shorter => fits(Save(count, shorter)))));

    static string Rest(uint count) => count > 1 ? $" and {count - 1} more" : "";

    /// Cut in the middle, because both the beginning of a file's name and its end say what it is.
    public static string Shorter(string name, Func<string, bool> fits)
    {
        if (fits(name)) return name;
        // Never inside a letter with its accent, or half of an emoji.
        var letters = new List<string>();
        for (var all = StringInfo.GetTextElementEnumerator(name); all.MoveNext();) letters.Add(all.GetTextElement());
        // Half as long until it fits, and then as long as it can be.
        var (least, most) = (0, letters.Count - 1);
        while (least < most)
        {
            var middle = (least + most + 1) / 2;
            if (fits(Cut(letters, middle))) least = middle; else most = middle - 1;
        }
        return Cut(letters, least);
    }

    static string Cut(List<string> letters, int left)
    {
        var end = left / 2;
        return string.Concat(letters.Take(left - end)) + "…" + string.Concat(letters.Skip(letters.Count - end));
    }
}
