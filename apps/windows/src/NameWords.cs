namespace Tiptop;

/// What is said about one computer by its name. The same words in all four apps.
static class NameWords
{
    public static string Pin(string name) => $"PIN to open {Marked(name)}";
    public static string Hello(string name) => $"Windows Hello to open {Marked(name)}";
    public static string Gone(string name) => $"{Marked(name)} is no longer paired. Pair it again.";
    public static string Wrong(uint left) => left == 1 ? "Wrong PIN. 1 try left." : $"Wrong PIN. {left} tries left.";

    public static string Code(string name) => $"Does {Marked(name)} show this code?";

    /// `picked`: the name on the page. `saved`: the one the computer gives over the encrypted connection. Nothing when they are the same.
    public static string Picked(string picked, string saved) => IsSame(picked, saved) ? "" : $"You picked {Marked(picked)}. It will be saved as {Marked(saved)}.";

    /// The engine has taken invisible characters and spaces at the ends out of both already. The same letters can still be written in two ways,
    /// and a name is announced with spaces for its dots. This is only for comparing: what is shown and saved keeps them.
    static bool IsSame(string one, string other)
    {
        (one, other) = (one.Replace('.', ' ').Trim(), other.Replace('.', ' ').Trim());
        if (one == other) return true;
        try { return one.Normalize() == other.Normalize(); }
        // Some characters have no such form, and a name can hold them.
        catch (ArgumentException) { return false; }
    }

    /// Between marks that keep a name written from right to left from turning the words around it.
    public static string Marked(string name) => $"\u2068{name}\u2069";
}
