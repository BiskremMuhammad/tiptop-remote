namespace Tiptop;

/// Why a computer didn't open, or closed by itself. The same cases and the same words in all apps, see `OpeningProblem.swift`.
/// They stand where "Ready" stands, with the computer's name above them. At most ten words, and never a text from the system.
/// Two are said by the computer's name instead, see `NameWords`: that it is no longer paired, and that a PIN was wrong.
enum OpeningProblem
{
    // It couldn't be reached.
    NoAnswer, NotRunning, NoInternet, TooManyTries,
    // It isn't the one that was meant.
    NotProved, OtherOne, OtherAnswered, AlreadyKnown,
    // It said no.
    SaidNo, NotSignedInThere, NotAdding, KeyRefused, PinChanged, NoPinThere, PinLocked,
    // Something on the way, or on this PC.
    TookTooLong, OtherVersion, Broken, EndedTooSoon, CannotAsk, OwnKey, NotSaved, Failed,
    // It was open.
    NoPicture, PictureNotAllowed, Ended, StoppedAnswering, Unused,
}

static class OpeningWords
{
    public static string Words(this OpeningProblem problem) => problem switch
    {
        OpeningProblem.NoAnswer => "Didn’t answer. Is it awake?",
        OpeningProblem.NotRunning => "Tiptop isn’t running there. Open it.",
        OpeningProblem.NoInternet => "No internet. Your network still works.",
        OpeningProblem.TooManyTries => "Too many tries. Wait a minute.",
        // Longer than the others, and it stays word for word.
        OpeningProblem.NotProved => "That computer couldn't prove who it is, so it was not opened.",
        OpeningProblem.OtherOne => "This isn’t the computer you paired with. Not opened.",
        OpeningProblem.OtherAnswered => "A different computer answered. Nothing was paired.",
        OpeningProblem.AlreadyKnown => "Already on your list. Open it there.",
        OpeningProblem.SaidNo => "The other computer said no.",
        OpeningProblem.NotSignedInThere => "Doesn’t know this device yet. Is it signed in?",
        OpeningProblem.NotAdding => "First choose “Add a device” there, in Settings.",
        OpeningProblem.KeyRefused => "The other computer refused this device’s key.",
        OpeningProblem.PinChanged => "Your PIN changed. Open it once with Windows Hello.",
        OpeningProblem.NoPinThere => "Your PIN isn’t there yet. Use Windows Hello once.",
        OpeningProblem.PinLocked => "Too many wrong PINs. Open it with Windows Hello.",
        OpeningProblem.TookTooLong => "Took too long. Nothing was opened.",
        OpeningProblem.OtherVersion => "Different versions of Tiptop. Update both.",
        OpeningProblem.Broken => "The connection was changed or broken. Nothing was opened.",
        OpeningProblem.EndedTooSoon => "The connection ended too soon.",
        OpeningProblem.CannotAsk => "Couldn’t ask for Windows Hello.",
        OpeningProblem.OwnKey => "Couldn’t use this device’s key. Restart this device.",
        OpeningProblem.NotSaved => "Couldn’t save this. Try again.",
        OpeningProblem.NoPicture => "It couldn’t show its screen.",
        OpeningProblem.PictureNotAllowed => "It may not show its screen. Allow it there.",
        OpeningProblem.Ended => "The connection ended.",
        OpeningProblem.StoppedAnswering => "It stopped answering.",
        OpeningProblem.Unused => "Closed. Nobody was using it.",
        _ => "Something went wrong.",
    };

    /// Whether the button says "Try again". Otherwise it says what it always does.
    public static bool CanTryAgain(this OpeningProblem problem) => problem is not (OpeningProblem.AlreadyKnown or OpeningProblem.NotSaved or OpeningProblem.Unused);
}

/// What is said, and about which computer. `Id`: null when it is about none. `Name`: for where the computer itself isn't on the screen, unless the words name it.
sealed record Trouble(string Words, string? Id = null, string? Name = null, bool CanTryAgain = false)
{
    public Trouble(OpeningProblem problem, string id, string name) : this(problem.Words(), id, name, problem.CanTryAgain()) { }

    /// What a screen reader says.
    public string Spoken => Name == null ? Words : $"{Name}. {Words}";

    /// Whether it has no computer on the screen to stand with. Then it floats.
    public bool IsLoose(IEnumerable<string> shown) => Id == null || !shown.Contains(Id);
}

/// What happens while a computer is being opened.
enum OpeningStep { Reaching, Hello, TheirYes, Pin, CheckingPin }

static class OpeningSteps
{
    /// Windows Hello came or went. Its words are there exactly as long as it is.
    /// `saidYes`: the person said that the codes are the same, so now somebody at the new computer has to.
    public static OpeningStep After(bool isAsking, bool saidYes) => isAsking ? OpeningStep.Hello : saidYes ? OpeningStep.TheirYes : OpeningStep.Reaching;

    /// What the page says while there is nothing to do here.
    public static string Waiting(OpeningStep step) => step == OpeningStep.TheirYes ? "Now say yes there" : "Connecting…";
}
