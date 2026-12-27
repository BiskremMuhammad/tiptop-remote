namespace Tiptop;

/// What kind of thing went wrong, where a page has words or buttons of its own for it. `Refused`: the server didn't take this one sign-in,
/// and another one may work. `Known`: offline, or something on this PC. For both the usual words say it best.
enum AccountTrouble { MadeAccount, NoNewAccounts, NotDone, Refused, Known, Other }

enum OwnStep { Ask, Working, Unsure, Over }

/// What the page says about the account that this PC was on. `PairsStay`: devices were paired by hand, and that ends with the next press.
enum OwnLeft { NoPairs, PairsStay, PairsGone }

/// The account that isn't theirs had added this PC, so it goes on with new keys. `HadPairs`: devices were paired by hand, and only know the old ones.
sealed record AsNew(string NotMine, string Provider, bool HadPairs);

/// "Not your account? Start your own", from the press on that link. Only on the window's thread.
/// `asNew`: both keys are new already. Then this PC is signed out, and the page stays all the same.
sealed class StartingOwn(Action changed, AsNew? asNew = null)
{
    public AsNew? AsNew { get; private set; } = asNew;
    /// Its page is shown, and nothing of the other account is: no six digits come up over it.
    public bool IsOpen { get; private set; } = asNew != null;
    public bool IsWorking { get; private set; }
    /// The old keys go, and everything begins again with new ones. Only after a press: it ends what was paired by hand, and the page has said so.
    public bool IsRenewing { get; private set; }
    /// Why there is no button any more. Whether the link to this page stays is for the server to say.
    public AccountTrouble? End { get; private set; }
    /// They pressed the button, and the old keys went for that. So the sign-in opens without another press, once.
    bool goesOn = asNew != null;
    bool hasAnswered, wasOwnerAsked;

    public bool CanLeave => !IsWorking && !IsRenewing;

    public OwnStep Step(bool mayBeListed) => End != null ? OwnStep.Over : !CanLeave ? OwnStep.Working : mayBeListed ? OwnStep.Unsure : OwnStep.Ask;

    public void Open()
    {
        (IsOpen, End) = (true, null);
        changed();
    }

    public void Back()
    {
        (IsOpen, End, AsNew) = (false, null, null);
        changed();
    }

    public void Renews(bool now)
    {
        IsRenewing = now;
        changed();
    }

    public bool TakeGoesOn()
    {
        var now = goesOn;
        goesOn = false;
        return now;
    }

    /// Google or Apple said who this is.
    public void Answered() => hasAnswered = true;
    /// Windows Hello, for starting the account.
    public void OwnerAsked() => wasOwnerAsked = true;

    /// Once this PC is somewhere else, the page has done its work.
    public void Follow(bool isWaiting, bool isActive)
    {
        if (IsOpen && (AsNew == null ? !isWaiting : isWaiting || isActive)) Back();
    }

    /// `trouble`: what went wrong, once `work` is over.
    public async Task Run(Func<AccountTrouble?> trouble, Func<Task> work)
    {
        if (!CanLeave) return;
        (IsWorking, hasAnswered, wasOwnerAsked) = (true, false, false);
        changed();
        try
        {
            await work();
            var why = trouble();
            // From here nobody knows where the server has this PC, or it has left already. The first page says what there is to say.
            var isOut = why == null ? wasOwnerAsked : hasAnswered && why is AccountTrouble.Known or AccountTrouble.Other;
            if (AsNew != null && isOut) Back();
            else if (IsOpen) End = why is AccountTrouble.MadeAccount or AccountTrouble.NoNewAccounts or AccountTrouble.NotDone ? why : null;
        }
        finally
        {
            IsWorking = false;
            changed();
        }
    }

    // MARK: Words

    /// `way`: as this app calls the sign-in they came with.
    public static string Note(string way) => $"You get a new, empty account. {way} then opens that one, not the account it leads to now.";

    /// `problem`: the words of every other page. Once this PC had to leave, nobody may say that nothing changed.
    public string? Words(string way, string? problem, OwnLeft? left) => (End, left) switch
    {
        (AccountTrouble.MadeAccount, _) => $"This account was made with your {way} sign-in, so {way} can’t leave it.",
        (AccountTrouble.NoNewAccounts, null) => "New accounts aren’t open yet. Nothing has changed.",
        (AccountTrouble.NoNewAccounts, _) => "New accounts aren’t open yet.",
        (AccountTrouble.NotDone, null) => "That didn’t work. Nothing was changed.",
        (AccountTrouble.NotDone, _) => "That didn’t work.",
        _ => problem ?? left switch
        {
            OwnLeft.NoPairs => $"This PC was on that account and has left it. Continue with {way} once more.",
            OwnLeft.PairsStay => "This PC was on that account and has left it. If you continue, you have to pair your other devices again.",
            OwnLeft.PairsGone => $"Continue with {way} once more, then pair your other devices again.",
            _ => null,
        },
    };
}
