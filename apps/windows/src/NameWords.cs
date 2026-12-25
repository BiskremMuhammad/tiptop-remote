namespace Tiptop;

/// What is said about one computer by its name. The same words in all four apps.
static class NameWords
{
    public static string Pin(string name) => $"PIN to open {Marked(name)}";
    public static string Hello(string name) => $"Windows Hello to open {Marked(name)}";
    public static string Gone(string name) => $"{Marked(name)} is no longer paired. Pair it again.";
    public static string Wrong(uint left) => left == 1 ? "Wrong PIN. 1 try left." : $"Wrong PIN. {left} tries left.";

    /// Between marks that keep a name written from right to left from turning the words around it.
    static string Marked(string name) => $"\u2068{name}\u2069";
}
