namespace Tiptop;

/// What kind of thing went wrong, where a page has words or buttons of its own for it. `Known`: the usual words say it best.
enum AccountTrouble { MadeAccount, NoNewAccounts, NotDone, Known, Other }

enum OwnStep { Ask, Working, Unsure, Over }

/// "Not your account? Start your own", from the press on that link. Only on the window's thread.
sealed class StartingOwn(Action changed)
{
    /// Its page is shown, and nothing of the other account is: no six digits come up over it.
    public bool IsOpen { get; private set; }
    public bool IsWorking { get; private set; }
    /// The server refused the sign-in, because somebody there had said yes. This PC is off that list again, and the person has to sign in a second time.
    public bool IsOnceMore { get; private set; }
    /// Why there is no button any more. The link to the page goes too, except after `MadeAccount`.
    public AccountTrouble? End { get; private set; }
    TaskCompletionSource? press;
    bool hasAsked;

    /// The second sign-in waits for the button. No page of Google or Apple opens by itself.
    public bool WaitsForPress => press != null;
    public bool CanLeave => !IsWorking || WaitsForPress;

    public OwnStep Step(bool mayBeListed) => End != null ? OwnStep.Over : !CanLeave ? OwnStep.Working : mayBeListed ? OwnStep.Unsure : OwnStep.Ask;

    public void Open()
    {
        (IsOpen, IsOnceMore) = (true, false);
        if (!IsWorking) hasAsked = false;
        changed();
    }

    public void Back()
    {
        (IsOpen, IsOnceMore) = (false, false);
        press?.TrySetCanceled();
        // They picked another account at Google than before. With the first one it still works, so the link stays.
        if (End == AccountTrouble.MadeAccount) End = null;
        changed();
    }

    public void GoOn() => press?.TrySetResult();

    /// It wasn't certain that this PC is off that list. Before they signed in at all there is nothing to tell.
    public void WasUnsure()
    {
        if (IsOnceMore == hasAsked) return;
        IsOnceMore = hasAsked;
        changed();
    }

    /// This PC doesn't wait at the account any more. The next one it waits at has nothing to do with this.
    public void Left()
    {
        if (!IsOpen && !IsOnceMore && End == null) return;
        (IsOpen, IsOnceMore, End) = (false, false, null);
        changed();
    }

    /// `trouble`: what went wrong, once `work` is over.
    public async Task Run(Func<AccountTrouble?> trouble, Func<Task> work)
    {
        if (IsWorking) return;
        (IsWorking, IsOnceMore, hasAsked) = (true, false, false);
        changed();
        try
        {
            await work();
            if (IsOpen && trouble() is AccountTrouble.MadeAccount or AccountTrouble.NoNewAccounts or AccountTrouble.NotDone) End = trouble();
        }
        finally
        {
            IsWorking = false;
            changed();
        }
    }

    /// Before each sign-in. Throws `OperationCanceledException` when they go back instead.
    public async Task BeforeAsking()
    {
        if (!hasAsked) { hasAsked = true; return; }
        press = new();
        IsOnceMore = true;
        changed();
        try { await press.Task; }
        finally { press = null; }
        IsOnceMore = false;
        changed();
    }

    // MARK: Words

    /// `way`: as this app calls the sign-in they came with.
    public static string Note(string way) => $"You get a new, empty account. {way} then opens that one, not the account it leads to now.";

    /// `problem`: the words of every other page.
    public string? Words(string way, string? problem) => End switch
    {
        AccountTrouble.MadeAccount => $"This account was made with your {way} sign-in, so {way} can’t leave it.",
        AccountTrouble.NoNewAccounts => "New accounts aren’t open yet. Nothing has changed.",
        AccountTrouble.NotDone => "That didn’t work. Nothing was changed.",
        _ => problem ?? (IsOnceMore ? $"That account had added this PC. It’s off again. Continue with {way} once more." : null),
    };
}
