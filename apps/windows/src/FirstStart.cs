namespace Tiptop;

/// The page that somebody sees before the home screen. One question at a time, and each only once. The same order in all apps.
/// Windows has nothing else to allow, so there is no page for that here.
enum FirstPage
{
    /// Signing in, right on the first page.
    Welcome,
    /// Whether the owner's devices may open this PC.
    Question,
}

/// It only says what to show. Whether this PC can be opened is up to its switch, and turning that on always asks for its owner.
/// `HasServer`: this copy of the app has one to sign in to. `HasComputers`: some computer can be opened from here already.
/// `IsOn`: the switch "Let my devices open this PC". `SkippedWelcome`: "Not now" on the first page.
/// `WasAsked`: the question was answered, or the switch was on before.
readonly record struct FirstStart(bool HasServer, bool IsSignedOut, bool IsOnAccount, bool HasComputers, bool IsOn, bool SkippedWelcome, bool WasAsked)
{
    /// Null for the home screen.
    public FirstPage? Page => HasServer && IsSignedOut && !SkippedWelcome && !HasComputers && !IsOn ? FirstPage.Welcome
        : IsOnAccount && !IsOn && !WasAsked ? FirstPage.Question : null;
}

static class HostWords
{
    /// The devices of the account may open this PC only while the account is there to say which ones they are.
    public const string SignIn = "Sign in, so your devices can open this PC again.";

    /// Why this PC can't be opened. The engine adds what Windows said, which is no text for people.
    public static string? Short(string? problem) => problem == null ? null : problem.Split(": ")[0].TrimEnd('.').Replace('\'', '’') + ".";
}
