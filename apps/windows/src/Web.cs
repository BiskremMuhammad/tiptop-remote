using System.Diagnostics;

namespace Tiptop;

/// Pages in the person's own browser.
static class Web
{
    /// Opened as they stand here: nothing about this copy, this PC or the account goes along.
    /// `Report`: the part about the weekly report.
    public const string Report = "https://tiptop-remote.com/privacy#better";
    public const string Support = "https://wa.me/201550799688", Privacy = "https://tiptop.biskremer.com/privacy", Developer = "https://biskremer.com/";

    /// Windows would start any program for another kind of address.
    public static void Open(Uri page)
    {
        if (page.Scheme != Uri.UriSchemeHttps) throw new ArgumentException("Only web pages.");
#if DEMO
        Asked = page.AbsoluteUri;
#else
        Process.Start(new ProcessStartInfo(page.AbsoluteUri) { UseShellExecute = true })?.Dispose();
#endif
    }

    /// False when nothing here can show it.
    public static bool Shows(string page)
    {
        try { Open(new(page)); return true; }
        catch (Exception) { return false; }
    }

#if DEMO
    /// The demo opens nothing. This is what it would have opened last.
    public static string? Asked;
#endif
}
