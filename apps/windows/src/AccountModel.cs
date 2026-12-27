using System.Reflection;
using Microsoft.UI.Dispatching;
using Tiptop.Engine;

namespace Tiptop;

/// The owner's account, as the engine sees it. It decides which devices are the owner's; opening one still asks, every time.
sealed class AccountModel : Observable, AccountEvents, IWaysAccount, INoticeAccount
{
    static readonly AccountState nothing = new(new AccountPhase.SignedOut(), [], null, false, null, false, null, false, null, null, null, false, null, null);
    public AccountState State { get; private set; } = nothing;
    public bool IsActive => State.Phase is AccountPhase.Active;
    /// Signed in, and not on the account yet.
    public bool IsWaiting => State.Phase is AccountPhase.Waiting;
    public bool IsOnlyDevice => State.Devices.Length <= 1;
    /// This copy was built to sign in with Google: `-p:TiptopGoogleClient=… -p:TiptopGoogleSecret=…`.
    public readonly bool HasGoogle;
    /// This copy was built to sign in with Apple: `-p:TiptopAppleSignIn=YES`. The server must know it too.
    public readonly bool HasApple;
    /// "Apple" or "Google" while the browser has the question and this waits for its answer.
    public string? InBrowserWith { get; private set; }
    public bool IsInBrowser => InBrowserWith != null;
    /// The last question in the browser wasn't answered in time. The engine only hears that nothing came of it.
    public bool IsLate { get; private set; }
    /// Only a server for development lets anyone sign in as anyone.
    public readonly bool HasTestSignIn;
    /// Something only this PC knows, such as a picture it can't read.
    public string? Trouble { get; private set; }
    /// Null in the demo, and on a new PC until somebody signs in: the engine wants this PC's key for it, and making that asks for Windows Hello.
    AccountService? service;
    readonly Func<AccountService>? make;
    readonly AppModel app;
    readonly WindowsPc? pc;
    /// Nobody looks after the list of the owner's devices, because this PC's key is gone or was never made.
    public bool IsMissing => make != null && service == null
#if DEMO
        || isPretendMissing
#endif
        ;
    /// This PC is on the account's list with a key that it no longer has. Then none of the account's devices can open it, until it is added again.
    /// Stays true when the message about that was seen.
    public bool IsLeftOut { get; private set; }
    /// How often somebody left the sign-in. What was asked before that doesn't count any more.
    int left;
    /// This PC's key is being made, which asks for Windows Hello.
    bool isPreparing;
    /// While Windows Hello asks for it, nothing else that needs the key can be started. Its question can't be taken back.
    public bool IsPreparing => isPreparing;
    public bool IsWorking => isPreparing || State.Phase is AccountPhase.Working;
    /// What to say where one signs in.
    public string? SignInProblem => IsLate ? Words.For(new AccountProblem.Expired()) : Trouble ?? Words.For(State.Problem);
    CancellationTokenSource? browser;
    /// `apple`, `google` or `test`: how somebody signed in since the app started.
    public string? SignedInWith { get; private set; }
    public string WayName => WaysToSignIn.NameOf(SignedInWith) ?? "Your sign-in";
    /// "Not your account? Start your own".
    public readonly StartingOwn Own;
    /// Only the way they came by would free this sign-in, so it has to be known. When new keys are due they may have gone back, and the page is still there for them.
    public bool CanStartOwn => (State.CanStartOwn || State.NeedsNewKeys != null) && SignedInWith != null;

    static string? Built(string key) => Assembly.GetExecutingAssembly().GetCustomAttributes<AssemblyMetadataAttribute>().FirstOrDefault(one => one.Key == key)?.Value is { Length: > 0 } value ? value : null;

    /// The server's address is part of the build: `-p:TiptopServer=…`. Without one there are no accounts, and pairing still works.
    public static AccountModel? Make(DispatcherQueue queue, AppModel app, AsNew? asNew)
    {
        var server = Built("TiptopServer");
#if DEMO
        if (Demo.IsOn) return Demo.Option("--account") is { } scene ? new(queue, app, asNew, Demo.Account(Demo.IsFirst() ? scene : "signin")) : null;
        server = Environment.GetEnvironmentVariable("TIPTOP_SERVER") ?? server;
#endif
        return string.IsNullOrEmpty(server) ? null : new(queue, app, asNew, server);
    }

    AccountModel(DispatcherQueue queue, AppModel app, AsNew? asNew, string server) : base(queue)
    {
        (this.app, pc, Own, SignedInWith) = (app, app.Pc, new StartingOwn(Notify, asNew), asNew?.Provider);
        HasGoogle = Built("TiptopGoogleClient") != null;
        HasApple = Built("TiptopAppleSignIn") == "YES";
        HasTestSignIn = !HasGoogle && EngineTools.IsLocalServer(server);
        make = () => app.Core.Account(server, DevicePlatform.Windows, DeviceLook.ThisPc, this);
        // Making the account would make the key too, and Windows Hello would ask before anybody pressed anything.
        if (!pc.HasKey()) return;
        try
        {
            Take(make());
        }
        // Such as after Windows Hello was set up again. Signing in tries once more, and says why if that fails.
        catch (EngineException) { }
    }

    void Take(AccountService made)
    {
        service = made;
        State = made.State();
        IsLeftOut = State.Problem is AccountProblem.NotOnAccount;
    }

    /// Whether somebody can sign in now. The first time, Windows Hello asks for this PC's key.
    async Task<bool> IsReady()
    {
        if (service != null || make == null) return true;
        if (isPreparing) return false;
        var mine = left;
        (isPreparing, Trouble) = (true, null);
        Notify();
        try
        {
            await pc!.Prepare();
            Take(make());
            service!.Start();
            return mine == left && !IsActive;
        }
        catch (EngineException.Cancelled) { return false; }
        catch (EngineException error)
        {
            var isMissing = false;
            try { isMissing = !await AppModel.HasHello(); }
            catch (Exception) { }
            if (mine == left) Trouble = isMissing ? AppModel.SetUpHello : Words.Why(error).Words();
            return false;
        }
        finally
        {
            isPreparing = false;
            Notify();
        }
    }

#if DEMO
    AccountModel(DispatcherQueue queue, AppModel app, AsNew? asNew, AccountState scene) : base(queue) => (this.app, Own, SignedInWith, HasTestSignIn, HasGoogle, HasApple, State, isPretendMissing, IsLeftOut) = (app, new StartingOwn(Notify, asNew), asNew?.Provider ?? Demo.Option("--way") ?? "google", false, true, true, scene, Demo.IsHeld, Demo.IsLeftOut);

    bool isPretendMissing;
    /// For the pictures: as if the browser had the question.
    public void PretendBrowser(string who) { InBrowserWith = who; Notify(); }
    public void PretendTo(AccountState scene) { isPretendMissing = false; Pretend(_ => scene); IsLeftOut &= !IsActive; }
#endif

    void AccountEvents.Changed() => Queue.TryEnqueue(Read);

    void Read()
    {
        if (service == null) return;
        State = service.State();
        IsLeftOut &= !IsActive;
        // However a sign-in ends, the next one starts from its first card.
        if (State.Phase is not AccountPhase.Waiting) (TypedCode, IsRecovering) = ("", false);
        FollowOwn();
        Notify();
    }

    public void Start() => service?.Start();
    public string? RequestId => State.Request?.Id;
    // Until the engine says when it began to look, and looks when it is told to.
    public long? LastLooked { get => field ?? State.LastChecked; private set; }
    public void LookAgain()
    {
#if DEMO
        if (service == null && State.IsConnected) { LastLooked = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(); Notify(); }
#endif
    }

    /// `answered`: the browser is done, so this app can come to the front again.
    public Task SignInWithGoogle(Action answered) => Google(answered, tokens => SignIn("google", () => service?.SignIn("google", tokens)));
    public Task SignInWithApple(Action answered) => Apple(answered, (way, tokens) => SignIn("apple", () => service?.SignInWithApple(way, tokens)));
    public async Task SignInForTesting() { if (await IsReady()) await Do(() => SignIn("test", () => service?.SignIn("test", new TestTokens(null)))); }
    Task? SignIn(string way, Func<Task?> start) { SignedInWith = way; return start(); }

    async Task Google(Action answered, Func<IdTokens, Task?> start)
    {
        if (Built("TiptopGoogleClient") is not { } client) return;
        var google = new GoogleSignIn(client, Built("TiptopGoogleSecret") ?? "", Web.Open);
        await InBrowser("Google", answered, asking => start(new GoogleTokens(google, asking)));
    }

    async Task Apple(Action answered, Func<AppleWay, AppleBrowser, Task?> start)
    {
        using var apple = new AppleSignIn(Web.Open);
        await InBrowser("Apple", answered, asking => start(new AppleWay.Windows(apple.Port), new AppleAnswers(apple, asking)));
    }

    // MARK: Start your own

    /// From the press on that link the page is there, and no six digits are, until "Back".
    public void OpenOwn()
    {
        TypedCode = "";
        Own.Open();
        ProblemSeen();
    }

    public void LeaveOwn()
    {
        (IsLate, Trouble) = (false, null);
        Own.Back();
        ProblemSeen();
    }

    /// The button: they sign in once more, in the way they came with. With keys that the other account knows, those go first.
    public async Task StartOwn(Action answered)
    {
        if (!Own.CanLeave) return;
        if (State.NeedsNewKeys is { } notMine) { await Renew(notMine); return; }
        await Own.Run(() => TroubleKind, async () =>
        {
            var next = Own.AsNew;
#if DEMO
            if (service == null) { await InBrowser(WayName, answered, PretendOwn); return; }
#endif
            switch (SignedInWith)
            {
                case "google": await Google(answered, tokens => next == null ? service?.StartOwn("google", tokens) : service?.StartOwnAsNew(next.NotMine, "google", tokens)); break;
                case "apple": await Apple(answered, (way, tokens) => next == null ? service?.StartOwnWithApple(way, tokens) : service?.StartOwnAsNewWithApple(next.NotMine, way, tokens)); break;
                case "test":
                    var test = new TestTokens(() => Queue.TryEnqueue(Own.Answered));
                    if (await IsReady()) await Do(() => next == null ? service?.StartOwn("test", test) : service?.StartOwnAsNew(next.NotMine, "test", test));
                    break;
            }
            // Its last news may still be on the way here.
            if (service != null) Read();
        });
        FollowOwn();
    }

    public OwnLeft? HasLeft => Own.AsNew is { } next ? next.HadPairs ? OwnLeft.PairsGone : OwnLeft.NoPairs
        : State.NeedsNewKeys == null ? null : app.HasPairs ? OwnLeft.PairsStay : OwnLeft.NoPairs;

    /// Both keys and everything that was paired by hand go for good, and another `AccountModel` goes on.
    async Task Renew(string notMine)
    {
        if (!Own.IsOpen || SignedInWith is not { } provider) return;
        (IsLate, Trouble) = (false, null);
        Own.Renews();
        await app.Renew(new(notMine, provider, app.HasPairs));
    }

    /// The keys couldn't be deleted, and this one began as after a restart.
    public void CouldNotRenew() { Trouble = "That didn’t work. Try again."; Notify(); }

    void FollowOwn()
    {
        Own.Follow(IsWaiting, IsActive);
        if (State.IsOwnerAsked) Own.OwnerAsked();
        // What went wrong before that has nothing to say afterwards.
        if (Own.IsOpen && Own.Step(State.MayBeListed) == OwnStep.Unsure && State.Problem != null) ProblemSeen();
    }

    /// The keys are being deleted. It never goes on, or it could overwrite what the next one saved.
    public void Rest() => service?.Pause();
    /// Its news may still be on the way.
    public void End()
    {
        service?.Dispose();
        service = null;
    }

    // MARK: Ways to sign in

    public bool CanAskWays => IsActive && State.IsConnected;
    public string? ProblemWords => Words.For(State.Problem);
    public bool IsWarned => State.Problem is AccountProblem.UntrustedList or AccountProblem.NeedsUpdate;
    public AccountTrouble? TroubleKind => State.Problem switch
    {
        null => null,
        AccountProblem.MadeAccount => AccountTrouble.MadeAccount,
        AccountProblem.NoAccountHere => AccountTrouble.NoNewAccounts,
        AccountProblem.SameAccount => AccountTrouble.NotDone,
        AccountProblem.Busy or AccountProblem.SignInFailed => AccountTrouble.Refused,
        AccountProblem.Offline or AccountProblem.Device => AccountTrouble.Known,
        _ => AccountTrouble.Other,
    };

    public async Task<SignInWay[]?> SignIns()
    {
#if DEMO
        if (service == null) { await Task.Delay(300); return pretendWays; }
#endif
        if (service == null) return null;
        var found = await service.SignIns();
        Read();
        return found?.Select(one => new SignInWay(one.Provider, one.Made)).ToArray();
    }

    public async Task<bool> TakeOffSignIn(string provider)
    {
#if DEMO
        if (service == null) return await PretendTakeOff(provider);
#endif
        if (service == null) return false;
        var isOff = await service.TakeOffSignIn(provider);
        Read();
        return isOff;
    }

#if DEMO
    SignInWay[] pretendWays = [new("apple", false), new("google", true)];

    /// `--own`: how "Start your own" and "Take off" end. As the engine does it, with a browser that answers after a while.
    async Task PretendOwn(Asking asking)
    {
        async Task<bool> Asks()
        {
            try { await Answered(asking, async () => { await Task.Delay(3000, asking.Stop); return ""; }); return true; }
            catch (PlatformException) { return false; }
        }
        // `--then`: how it ends with new keys.
        var isNew = Own.AsNew != null;
        var how = Demo.Option(isNew ? "--then" : "--own");
        if (!isNew) await Pretend(state => state with { Phase = new AccountPhase.Waiting(null), RequestEnded = true, Problem = null });
        else await Pretend(state => state with { Problem = null });
        if (!await Asks()) return;
        await Task.Delay(3500);
        AccountProblem? problem = how switch
        {
            "made" => new AccountProblem.MadeAccount(), "closed" => new AccountProblem.NoAccountHere(), "same" => new AccountProblem.SameAccount(),
            "refused" => new AccountProblem.SignInFailed(), "offline" or "lost" => new AccountProblem.Offline(), _ => null,
        };
        if (!isNew && how == "lost") { await Pretend(_ => Demo.Account("signin") with { Problem = problem }); return; }
        if (problem != null) { await Pretend(state => state with { Problem = problem, CanStartOwn = how is not ("closed" or "same") }); return; }
        if (!isNew && how is "once" or "pairs" or "unsure")
        {
            await Pretend(state => state with { MayBeListed = how == "unsure", CanStartOwn = false, NeedsNewKeys = how == "unsure" ? null : "other" });
            if (how == "unsure") _ = Later();
            return;
        }
        await Pretend(_ => Demo.Account("working"));
        await Task.Delay(1200);
        await Pretend(_ => Demo.Account("recovery") with { Devices = [.. Demo.Account("recovery").Devices.Take(1)] });

        async Task Later()
        {
            await Task.Delay(6000);
            await Pretend(state => state with { MayBeListed = false, NeedsNewKeys = "other" });
        }
    }

    async Task<bool> PretendTakeOff(string provider)
    {
        await Task.Delay(3500);
        var how = Demo.Option("--own");
        if (how == "made") pretendWays = [.. pretendWays.Select(way => way with { Made = true })];
        AccountProblem? problem = how switch { "made" => new AccountProblem.MadeAccount(), "failed" => new AccountProblem.Server("500"), "offline" => new AccountProblem.Offline(), _ => null };
        if (problem != null) await Pretend(state => state with { Problem = problem });
        else if (how != "cancelled") pretendWays = [.. pretendWays.Where(way => way.Provider != provider)];
        return problem == null && how != "cancelled";
    }
#endif

    /// One question in the browser. `Show`: it is open now, or not any more. `Late`: nobody answered in time. `Got`: the browser has brought an answer.
    sealed record Asking(Action<bool> Show, Action Late, CancellationToken Stop, Action Got);

    async Task InBrowser(string who, Action answered, Func<Asking, Task?> signIn)
    {
        // Not `IsInBrowser`, which comes a moment later: a second press in between would take the first one's cancel away.
        if (browser != null) return;
        using var stop = browser = new CancellationTokenSource();
        (IsLate, Trouble) = (false, null);
        void Show(bool now) => Queue.TryEnqueue(() => { InBrowserWith = now ? who : null; Notify(); if (!now && !stop.IsCancellationRequested) answered(); });
        void Late() => Queue.TryEnqueue(() => { IsLate = browser == stop; Notify(); });
        try { if (await IsReady() && !stop.IsCancellationRequested) await Do(() => signIn(new(Show, Late, stop.Token, () => Queue.TryEnqueue(Own.Answered)))); }
        finally { if (browser == stop) browser = null; }
    }

    /// A request that is on its way may still take seconds to end. The next sign-in doesn't wait for it.
    public void LeaveBrowser() { browser?.Cancel(); browser = null; }
    /// "Not now", also in the moments when the browser isn't open yet or has just answered.
    public void LeaveSignIn()
    {
        LeaveBrowser();
        left++;
        (IsLate, Trouble) = (false, null);
        if (State.Phase is AccountPhase.Working) service?.CancelJoining();
    }

    /// What was typed so far. A new problem makes a new card, and it must not take the code away.
    public string TypedCode { get; set; } = "";
    public bool IsRecovering { get; private set; }
    /// Which try it is. One that somebody left may still take seconds to end.
    int recovery;
    public async Task Recover(string code)
    {
        if (IsRecovering) return;
        IsRecovering = true;
        var mine = ++recovery;
        Notify();
        try { await Do(() => service?.Recover(code)); }
        finally
        {
            if (mine == recovery)
            {
                IsRecovering = false;
                Notify();
            }
        }
    }
    /// An answer is on its way, or Windows Hello asks for it. Until then there is no other one.
    public bool IsAnswering { get; private set; }
    async Task Answer(Func<Task?> work)
    {
        if (IsAnswering) return;
        IsAnswering = true;
        Notify();
        try { await Do(work); }
        finally
        {
            IsAnswering = false;
            Notify();
        }
    }
    public Task Look(string request) => Answer(() => service?.Look(request));
    public Task Approve() => Answer(() => service?.Approve());
    /// The person says that the codes are the same, which asks for Windows Hello. Then `State.HasAgreed`, and the other device has to say yes.
    public Task CodesMatch() => Answer(() => service?.CodesMatch() ?? Pretend(state => state with { HasAgreed = true }));
    /// A no to this request only. This PC stays signed in.
    public void Refuse()
    {
        if (service != null) service.Refuse();
        else Pretend(state => state with { Phase = new AccountPhase.Waiting(null), RequestEnded = true });
    }
    /// A new request with a new code, after the last one ended.
    public Task AskAgain() => Answer(() => service?.AskAgain() ?? Pretend(state => state with { RequestEnded = false, MayBeListed = false }));
    /// An empty name takes it away.
    public Task SetName(string name) => Do(() => service?.SetName(name) ?? Pretend(state => state with { Name = name == "" ? null : name }));
    /// On all the owner's devices. An empty name gives it back its own.
    public Task RenameDevice(string device, string name) => Do(() => service?.RenameDevice(device, name) ??
        Pretend(state => state with { Devices = [.. state.Devices.Select(one => one.Id == device ? one with { Name = name == "" ? one.OwnName : name } : one)] }));
    /// Null takes it away.
    public Task SetPhoto(byte[]? photo)
    {
        Trouble = null;
        return Do(() => service?.SetPhoto(photo) ?? Pretend(state => state with { Photo = photo }));
    }
    /// What `ProfilePhoto` made of the picture they chose. Null: it couldn't.
    public Task Use(byte[]? photo)
    {
        if (photo != null) return SetPhoto(photo);
        Trouble = "Tiptop can’t read that picture.";
        Notify();
        return Task.CompletedTask;
    }

    /// In the demo there is no server to do it.
    Task Pretend(Func<AccountState, AccountState> change)
    {
        State = change(State);
        FollowOwn();
        Notify();
        return Task.CompletedTask;
    }

    public Task Remove(string device) => Do(() => service?.Remove(device));
    public Task NewRecoveryCode() => Do(() => service?.NewRecoveryCode());
    public Task SignOut() => Do(() => service?.SignOut());
    public Task Delete() => Do(() => service?.DeleteAccount());
    public void Decline()
    {
        if (service != null) service.Decline();
        else Pretend(state => state with { Request = null });
    }
    public void Cancel() => service?.CancelJoining();
    public void CodeSaved() => service?.RecoveryCodeSaved();
    /// Gone at once, not only with the next news.
    public void ProblemSeen()
    {
        service?.ProblemSeen();
        State = State with { Problem = null };
        Notify();
    }

    /// What goes wrong is in `State.Problem`.
    static async Task Do(Func<Task?> work) { if (work() is { } task) await task; }

    sealed class GoogleTokens(GoogleSignIn google, Asking asking) : IdTokens
    {
        public Task<string> Ask(string nonce) => Answered(asking, () => google.Ask(nonce, asking.Stop));
    }

    sealed class AppleAnswers(AppleSignIn apple, Asking asking) : AppleBrowser
    {
        public Task<string> Ask(string page, string state) => Answered(asking, () => apple.Ask(page, state, asking.Stop));
    }

    /// In the words of the engine.
    static async Task<string> Answered(Asking asking, Func<Task<string>> ask)
    {
        asking.Show(true);
        try
        {
            var answer = await ask();
            asking.Got();
            return answer;
        }
        catch (OperationCanceledException) { throw new PlatformException.Cancelled(); }
        catch (TimeoutException) { asking.Late(); throw new PlatformException.Cancelled(); }
        catch (Exception) { throw new PlatformException.Failed(Words.SignInFailed); }
        finally { asking.Show(false); }
    }

    sealed class TestTokens(Action? got) : IdTokens
    {
        public Task<string> Ask(string nonce)
        {
            got?.Invoke();
            return Task.FromResult(EngineTools.TestIdToken("test@example.com", nonce));
        }
    }
}
