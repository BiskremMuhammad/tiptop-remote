namespace Tiptop;

/// What the notifications need to know of the account.
interface INoticeAccount
{
    bool IsActive { get; }
    /// Of the new device that asks.
    string? RequestId { get; }
    /// When the last look began that showed whether a device asks, in milliseconds since 1970.
    long? LastLooked { get; }
    void LookAgain();
}

/// Windows' side.
interface INoticeSystem
{
    /// Windows shows what this app notifies.
    bool IsAllowed { get; }
    /// The person can see a card now.
    bool IsInFront { get; }
    /// When it notified, in milliseconds since 1970.
    long[] Rang { get; set; }
    void Show();
    void Clear();
    void OpenWindow();
    void OpenSettings();
}

/// After a click on the notification, when there is no request to show.
enum AfterClick { Moment, Nothing, Offline }

/// "Are you trying to sign in on a new device?", when a new device asks to be added and nobody has the app in front of them. It comes only while Tiptop runs. It never
/// says more, and nothing is read from it: a click opens the window, and what waits is asked from the account. The same as `Notices` in RemoteKit.
/// For the window's thread. `changed`: the card is another one.
sealed class Notices(INoticeAccount account, INoticeSystem system, Action changed)
{
    /// In milliseconds. Tests wait for less.
    public (int MomentAfter, int OfflineAfter, int LookEvery, int Tick, int AwayAfter) Times = (500, 10_000, 2000, 100, 60_000);
    public AfterClick? Card { get; private set; }
    public bool IsAllowed => system.IsAllowed;
    string? seen;
    /// The last one that notified. When it was gone for a moment and is back, it stays silent.
    string? rung;
    bool isShown;
    /// Goes up with every click and every end of one.
    int click;

    /// With every change of the account, and when the window comes to the front.
    public void Look()
    {
        var now = account.IsActive ? account.RequestId : null;
        if (!account.IsActive) EndClick();
        if (isShown && (now == null || system.IsInFront)) { isShown = false; system.Clear(); }
        if (now == seen) return;
        seen = now;
        if (now == null) return;
        // The request takes the place of the card.
        EndClick();
        if (now == rung || system.IsInFront || !system.IsAllowed) return;
        var limit = new NoticeLimit(system.Rang);
        if (!limit.Allows(DateTimeOffset.UtcNow.ToUnixTimeMilliseconds())) return;
        system.Rang = limit.Rang;
        rung = now;
        isShown = true;
        system.Show();
    }

    /// All that is known from the notification is that somebody clicked it.
    public void Clicked()
    {
        system.OpenWindow();
        EndClick();
        if (account.IsActive) _ = Wait(click);
    }

    async Task Wait(int mine)
    {
        var since = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        var (waited, nextLook, away) = (0, Times.LookEvery, 0);
        account.LookAgain();
        while (mine == click)
        {
            // Behind the lock screen nobody waits for a card, and after a while nobody comes for one.
            if (!system.IsInFront)
            {
                if ((away += Times.Tick) >= Times.AwayAfter) { EndClick(); return; }
            }
            else
            {
                // One from before the click may have been answered meanwhile.
                if (account.LastLooked >= since) { Turn(account.RequestId == null ? AfterClick.Nothing : null); return; }
                if (waited >= Times.OfflineAfter) { Turn(account.RequestId == null ? AfterClick.Offline : null); return; }
                if (waited >= Times.MomentAfter && account.RequestId == null) Turn(AfterClick.Moment);
                if (waited >= nextLook) { nextLook += Times.LookEvery; account.LookAgain(); }
                waited += Times.Tick;
            }
            await Task.Delay(Times.Tick);
        }
    }

    /// "OK" or "Cancel", or a request that takes the place of the card.
    public void EndClick() { click++; Turn(null); }

    void Turn(AfterClick? now)
    {
        if (Card == now) return;
        Card = now;
        changed();
    }

    /// The button in Settings.
    public void OpenSettings() => system.OpenSettings();
}

/// Every new request notifies. This only stops a flood: at most ten in any ten minutes.
/// `rang`: kept by the app, or a restart would set it back.
sealed class NoticeLimit(long[] rang)
{
    const long Window = 600_000;
    const int Most = 10;
    public long[] Rang { get; private set; } = rang;

    public bool Allows(long now)
    {
        // One from the future is from a clock that was wrong.
        Rang = [.. Rang.Where(one => one <= now && now - one < Window)];
        if (Rang.Length >= Most) return false;
        Rang = [.. Rang, now];
        return true;
    }
}
