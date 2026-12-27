namespace Tiptop;

/// One way to sign in to the account. `Made`: it made the account, so it can't be taken off.
readonly record struct SignInWay(string Provider, bool Made);

enum Standing { Made, On, Off }

/// What the group needs from the account.
interface IWaysAccount
{
    /// On the account, and the server can be asked.
    bool CanAskWays { get; }
    AccountTrouble? TroubleKind { get; }
    /// The trouble is about the list of devices. It stays until the engine finds the list right again, so nothing here may take it away.
    bool IsWarned { get; }
    string? ProblemWords { get; }
    void ProblemSeen();
    /// Null when it can't be known now. Empty from an older server.
    Task<SignInWay[]?> SignIns();
    /// Asks for Windows Hello. False without a trouble: they changed their mind.
    Task<bool> TakeOffSignIn(string provider);
}

/// The ways to sign in to this account, for one visit to its page. Only the server's word, so an old answer is never shown and nothing else depends on it.
/// `said`: for a screen reader.
sealed class WaysToSignIn(IWaysAccount account, Action changed, Action<string> said)
{
    /// Null: not known now. Then nothing is shown.
    public SignInWay[]? Ways { get; private set; }
    public string? TakingOff { get; private set; }
    /// It has taken a second already.
    public bool IsSlow { get; private set; }
    public string? Problem { get; private set; }
    /// Goes up with everything that shows.
    public int Version { get; private set; }
    /// What goes wrong meanwhile gets its words here, or none.
    public bool IsAsking => isReading || TakingOff != null;
    int visit;
    bool hasRead, isReading;
    /// What this group may use the words of.
    AccountTrouble? Trouble => account.IsWarned ? null : account.TroubleKind;
    void Seen() { if (!account.IsWarned) account.ProblemSeen(); }

    void Tell() { Version++; changed(); }

    /// The page opens.
    public void Open()
    {
        Forget();
        Problem = null;
    }

    void Forget()
    {
        visit++;
        (Ways, hasRead, isReading) = (null, false, false);
    }

    /// With every change of the account. Reads once for each visit, and again when the connection is back.
    public async Task Look()
    {
        if (!account.CanAskWays) { if (hasRead) { Forget(); Version++; } return; }
        // Asking would take away what the page says now, before anybody has read it.
        if (hasRead || Trouble != null) return;
        (hasRead, isReading) = (true, true);
        var mine = visit;
        var found = await Ask();
        if (mine != visit) return;
        (Ways, isReading) = (found, false);
        Tell();
    }

    async Task<SignInWay[]?> Ask()
    {
        var found = await account.SignIns();
        // The page has its own words for being offline, and nobody asked for this.
        if (found == null) Seen();
        return found is { Length: > 0 } ? found : null;
    }

    public async Task TakeOff(string provider)
    {
        if (TakingOff != null) return;
        (TakingOff, Problem, IsSlow) = (provider, null, false);
        Tell();
        using var over = new CancellationTokenSource();
        _ = Slow(over.Token);
        try
        {
            if (await account.TakeOffSignIn(provider)) { IsOff(provider); return; }
            if (Trouble is not { } trouble) return;
            var words = account.ProblemWords;
            Seen();
            if (trouble != AccountTrouble.Known)
            {
                var mine = visit;
                var now = await Ask();
                if (trouble != AccountTrouble.MadeAccount && now != null && now.All(way => way.Provider != provider)) { IsOff(provider); return; }
                if (mine == visit) Ways = now;
                words = trouble == AccountTrouble.MadeAccount ? $"{NameOf(provider)} made this account, so it stays." : "That didn’t work. Try again.";
            }
            Problem = words;
            if (words != null) said(words);
        }
        finally
        {
            over.Cancel();
            (TakingOff, IsSlow) = (null, false);
            Tell();
        }
    }

    async Task Slow(CancellationToken over)
    {
        try { await Task.Delay(1000, over); } catch (OperationCanceledException) { return; }
        if (over.IsCancellationRequested) return;
        IsSlow = true;
        Tell();
    }

    void IsOff(string provider)
    {
        Ways = Ways?.Where(way => way.Provider != provider).ToArray();
        said($"{NameOf(provider)} is off your account");
    }

    /// Our own names, never a text from the server. Null: this app doesn't know it.
    public static string? NameOf(string? provider) => provider switch { "apple" => "Apple", "google" => "Google", _ => null };

    /// Always both that this app knows: a way can go without its owner doing it, and a missing row isn't noticed. The one that made the account comes first.
    public static (string Provider, Standing Standing)[] Rows(SignInWay[] ways) => [.. ((string[])["google", "apple"]).Select(provider =>
        (provider, ways.Any(way => way == new SignInWay(provider, true)) ? Standing.Made : ways.Any(way => way.Provider == provider) ? Standing.On : Standing.Off)).OrderBy(row => row.Item2 != Standing.Made)];

    /// `others`: the ways that stay.
    public static string Note(IEnumerable<SignInWay> others) => "Devices added with it stay. Remove any you don’t know."
        + (others.Select(way => NameOf(way.Provider)).FirstOrDefault(name => name != null) is { } name ? $" From now on, sign in with {name} on every device." : "");
}
