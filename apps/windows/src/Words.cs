using Tiptop.Engine;

namespace Tiptop;

/// What the person reads when something didn't work. The same words as on the Mac.
static class Words
{
    /// `computer`: its name, where it is known.
    public static string For(Exception error, string computer = "That computer") => error switch
    {
        EngineException.NotTiptop => "That address isn't running Tiptop.",
        EngineException.WrongVersion => "The two devices run different versions of Tiptop. Update both.",
        EngineException.Broken => "The connection was tampered with or broken, so it was closed.",
        EngineException.Closed => "The connection closed.",
        EngineException.Unreachable => "Can't reach that device.",
        EngineException.NotRunning => "Tiptop isn’t running there. Open it.",
        EngineException.Away => "That device isn't online.",
        EngineException.HostNotGenuine => "That computer couldn’t prove who it is, so it was not opened.",
        EngineException.HostChanged => "This isn't the computer you paired with, so it was not opened.",
        EngineException.AlreadyKnown => "This computer is already on your list. Open it there.",
        EngineException.OtherHost => "A different computer answered, so nothing was paired.",
        EngineException.CodeRejected => "Pairing cancelled.",
        EngineException.PinDiffers => "Your PIN was changed on one of these computers. Open it once with Windows Hello to match them.",
        EngineException.Denied denied => denied.reason switch
        {
            DenialReason.UnknownDevice => NameWords.Gone(computer),
            DenialReason.PairingClosed => "On the other device, click Add a Device first, then try again.",
            DenialReason.Declined => "The other device declined.",
            DenialReason.PinNotSet => "That computer doesn't have your PIN yet. Open it once with Windows Hello.",
            DenialReason.PinLocked => "Too many wrong PINs. Open it with Windows Hello to turn the PIN back on.",
            _ => "The other device rejected this one's key.",
        },
        EngineException.NeedsUpdate => "Tiptop on that computer needs an update before this PC can show it.",
        EngineException.NoPicture { allowed: false } => "Tiptop isn't allowed to show that computer's screen. Allow it there, in Tiptop's settings.",
        EngineException.NoPicture => "That computer couldn't show its screen. Try again.",
        EngineException.TimedOut => "Took too long, so the connection was closed.",
        EngineException.Cancelled => "Not unlocked, so nothing was opened.",
        EngineException.Platform platform => platform.why,
        _ => "Something went wrong. Try again.",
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

    public static string? For(AccountProblem? problem) => problem switch
    {
        null => null,
        AccountProblem.UntrustedList => "The list of your devices doesn't add up, so nothing was changed. If you didn't expect this, remove devices you don't know.",
        AccountProblem.NeedsUpdate => "Another of your devices runs a newer Tiptop. Update this one.",
        AccountProblem.NotOnAccount => "This device isn't on your account any more. Sign in again to add it.",
        AccountProblem.SignInFailed => "Signing in didn't work. Try again.",
        AccountProblem.Declined => "The request was declined, so this device was not added.",
        AccountProblem.Expired => "That took too long. Try again.",
        AccountProblem.WrongRecoveryCode => "That recovery code isn't right. Check it and try again.",
        AccountProblem.OnlyDevice => "This is now your only device. Signing out deletes your account.",
        AccountProblem.Busy => "Too many tries. Wait a minute, then try again.",
        AccountProblem.Offline => "Can't reach the Tiptop server. Check your internet connection.",
        AccountProblem.NoAppleHere => "Signing in with Apple doesn't work here yet. Try another way.",
        AccountProblem.NoAccountHere => "New accounts aren't open yet. Have one? Sign in as you did before.",
        AccountProblem.Device device => device.Why,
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
