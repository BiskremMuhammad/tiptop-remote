namespace Tiptop;

/// Which computers stand in the row, and which one is in front. The one that was pressed stays there until it is closed again or
/// didn't open, so that the page always speaks of the computer that really opens.
static class Row
{
    /// `found`: what is there now. If the pressed one isn't among them any more, it stays as it was `before`.
    public static IEnumerable<T> With<T>(IReadOnlyCollection<T> found, T? pressed, IEnumerable<T> before, Func<T, string> id) where T : class =>
        pressed == null || found.Any(one => id(one) == id(pressed)) ? found : found.Append(before.FirstOrDefault(one => id(one) == id(pressed)) ?? pressed);

    /// The pressed one before anything else, then the one the person chose, then the first that is ready.
    public static int InFront<T>(T[] row, string? pressed, string? chosen, Func<T, string> id, Func<T, bool> isReady)
    {
        var found = Array.FindIndex(row, one => id(one) == (pressed ?? chosen));
        return Math.Max(found >= 0 ? found : Array.FindIndex(row, one => isReady(one)), 0);
    }
}
