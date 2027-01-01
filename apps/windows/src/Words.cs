using Tiptop.Engine;

namespace Tiptop;

/// What the person reads when something didn't work. The same words as on the Mac.
static class Words
{
    /// What ended an attempt to open. Not for an attempt that the person called off: there is nothing to say about that.
    public static OpeningProblem Why(Exception error) => error switch
    {
        EngineException.Unreachable or EngineException.Away => OpeningProblem.NoAnswer,
        EngineException.NotRunning => OpeningProblem.NotRunning,
        EngineException.Closed => OpeningProblem.EndedTooSoon,
        EngineException.WrongVersion or EngineException.NeedsUpdate => OpeningProblem.OtherVersion,
        EngineException.TimedOut => OpeningProblem.TookTooLong,
        EngineException.NotTiptop or EngineException.Broken => OpeningProblem.Broken,
        EngineException.HostNotGenuine => OpeningProblem.NotProved,
        EngineException.HostChanged => OpeningProblem.OtherOne,
        EngineException.AlreadyKnown => OpeningProblem.AlreadyKnown,
        EngineException.OtherHost => OpeningProblem.OtherAnswered,
        EngineException.PinDiffers => OpeningProblem.PinChanged,
        EngineException.Denied denied => denied.reason switch
        {
            DenialReason.UnknownDevice => OpeningProblem.NotSignedInThere,
            DenialReason.PairingClosed => OpeningProblem.NotAdding,
            DenialReason.Declined => OpeningProblem.SaidNo,
            DenialReason.PinNotSet => OpeningProblem.NoPinThere,
            DenialReason.PinLocked => OpeningProblem.PinLocked,
            _ => OpeningProblem.KeyRefused,
        },
        EngineException.NoPicture { allowed: false } => OpeningProblem.PictureNotAllowed,
        EngineException.NoPicture => OpeningProblem.NoPicture,
        // What it carries comes from Windows, mostly a number.
        EngineException.Platform => OpeningProblem.OwnKey,
        _ => OpeningProblem.Failed,
    };

    /// What closed one that was open.
    public static OpeningProblem WhyEnded(Exception? error) => error switch
    {
        EngineException.NeedsUpdate or EngineException.NoPicture => Why(error),
        EngineException.TimedOut => OpeningProblem.StoppedAnswering,
        _ => OpeningProblem.Ended,
    };

    const string TakenOver = "has taken over";
    public static bool IsTakenOver(Exception error) => (error as EngineException.Platform)?.why.Contains(TakenOver) == true;

    /// Before there is a window. The engine says in `why` what happened; its words are in `moving.rs` and `keys.rs`.
    public static string CannotStart(Exception error) => (error as EngineException.Platform)?.why switch
    {
        { } why when why.Contains("chip was cleared") => "This PC’s security chip was cleared, so Tiptop can’t read its files. Remove Tiptop’s folder to start again.",
        { } why when why.Contains("no security chip") => "Tiptop needs a security chip (TPM 2.0). This PC has none, or it’s turned off. Look for “TPM” in the PC’s start-up settings (BIOS) and turn it on. For help, go to tiptop.biskremer.com/support.",
        { } why when why.Contains("copy of Tiptop is open") => "Another copy of Tiptop is still running. Right-click its icon near the clock and choose “Quit Tiptop Remote”. Then open this one again.",
        { } why when why.Contains(TakenOver) => "Tiptop from the Microsoft Store has taken over on this PC. Open that one. You can remove this one in Windows Settings, under Installed apps.",
        { } why when why.Contains("disk is full") => "This PC is full. Make some space, then open Tiptop again.",
        // Never to restart, remove or install it again: with its files, this PC's place on the account would go.
        { } why when why.Contains("folder isn't ready") => "Tiptop couldn’t open its files. Open it again. If that doesn’t help, go to tiptop.biskremer.com/support.",
        _ => Why(error).Words(),
    };

    public static string For(FileProblem problem) => problem switch
    {
        FileProblem.Cancelled => "Stopped.",
        FileProblem.NoSpace => "There isn’t enough free space.",
        FileProblem.Changed => "A file changed while it was on its way. Nothing was saved. Try again.",
        FileProblem.TooMany => "That’s more than 10,000 files. Send fewer at a time.",
        FileProblem.IsApp => "Mac apps can’t be sent as they are. Compress it there first, then save the zip file.",
        FileProblem.NeedsUpdate => "Update Tiptop on the other computer to send files.",
        FileProblem.Stalled => "The other computer stopped answering. Nothing was saved.",
        FileProblem.Disconnected => "The connection ended first. Nothing was saved.",
        _ => "Something went wrong. Nothing was saved.",
    };

    /// What this app tells the engine when the browser brought nothing. The engine gives it back as it was.
    public const string SignInFailed = "sign-in failed";

    public static string? For(AccountProblem? problem) => problem switch
    {
        null => null,
        AccountProblem.UntrustedList => "The list of your devices doesn’t add up, so nothing was changed. If you didn’t expect this, remove devices you don’t know.",
        AccountProblem.NeedsUpdate => "Another of your devices runs a newer Tiptop. Update this one.",
        AccountProblem.NotOnAccount => "This device isn’t on your account any more. Sign in again to add it.",
        AccountProblem.SignInFailed => "Signing in didn’t work. Try again.",
        AccountProblem.Declined => "The request was declined, so this device was not added.",
        AccountProblem.Expired => "That took too long. Try again.",
        AccountProblem.WrongRecoveryCode => "That recovery code isn’t right. Check it and try again.",
        AccountProblem.OnlyDevice => "This is now your only device. Signing out deletes your account.",
        AccountProblem.Busy => "Too many tries. Wait a minute, then try again.",
        AccountProblem.Offline => "Can’t reach the Tiptop server. Check your internet connection.",
        AccountProblem.NoAppleHere => "Signing in with Apple doesn’t work here yet. Try another way.",
        AccountProblem.NoAccountHere => "New accounts aren’t open yet. Have one? Sign in as you did before.",
        AccountProblem.MadeAccount => "This account was made with that sign-in, so the two stay together.",
        AccountProblem.SameAccount => "That didn’t work. Nothing was changed.",
        // Anything else it carries comes from Windows.
        AccountProblem.Device { Why: SignInFailed } => For(new AccountProblem.SignInFailed()),
        AccountProblem.Device => OpeningProblem.Failed.Words(),
        _ => "The Tiptop server had a problem. Try again in a moment.",
    };

    /// "Seen 3 hours ago"
    public static string Seen(long milliseconds) => "Seen " + Ago(milliseconds);

    /// Since 1970.
    public static string Ago(long milliseconds)
    {
        var ago = DateTimeOffset.Now - DateTimeOffset.FromUnixTimeMilliseconds(milliseconds);
        static string Count(double number, string unit) => $"{(int)number} {unit}{((int)number == 1 ? "" : "s")} ago";
        return ago.TotalMinutes < 2 ? "just now" : ago.TotalHours < 1 ? Count(ago.TotalMinutes, "minute") : ago.TotalDays < 1 ? Count(ago.TotalHours, "hour") : Count(ago.TotalDays, "day");
    }
}
