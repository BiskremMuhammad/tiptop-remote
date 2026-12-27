using System.Diagnostics;
using System.Reflection;
using Microsoft.UI.Dispatching;
using Tiptop.Engine;
using Core = global::Tiptop.Engine.Tiptop;

namespace Tiptop;

/// The owner's account, as the engine sees it. It decides which devices are the owner's; opening one still asks, every time.
sealed class AccountModel : Observable, AccountEvents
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
    /// Another device wants to be added.
    public event Action? Asked;

    /// Null in the demo, and on a new PC until somebody signs in: the engine wants this PC's key for it, and making that asks for Windows Hello.
    AccountService? service;
    readonly Func<AccountService>? make;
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

    static string? Built(string key) => Assembly.GetExecutingAssembly().GetCustomAttributes<AssemblyMetadataAttribute>().FirstOrDefault(one => one.Key == key)?.Value is { Length: > 0 } value ? value : null;

    /// The server's address is part of the build: `-p:TiptopServer=…`. Without one there are no accounts, and pairing still works.
    public static AccountModel? Make(DispatcherQueue queue, Core core, WindowsPc pc)
    {
        var server = Built("TiptopServer");
#if DEMO
        if (Demo.IsOn) return Demo.Option("--account") is { } scene ? new(queue, Demo.Account(scene)) : null;
        server = Environment.GetEnvironmentVariable("TIPTOP_SERVER") ?? server;
#endif
        return string.IsNullOrEmpty(server) ? null : new(queue, core, server, pc);
    }

    AccountModel(DispatcherQueue queue, Core core, string server, WindowsPc pc) : base(queue)
    {
        HasGoogle = Built("TiptopGoogleClient") != null;
        HasApple = Built("TiptopAppleSignIn") == "YES";
        HasTestSignIn = !HasGoogle && EngineTools.IsLocalServer(server);
        this.pc = pc;
        make = () => core.Account(server, DevicePlatform.Windows, DeviceLook.ThisPc, this);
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
    AccountModel(DispatcherQueue queue, AccountState scene) : base(queue) => (HasTestSignIn, HasGoogle, HasApple, State, isPretendMissing, IsLeftOut) = (false, true, true, scene, Demo.IsHeld, Demo.IsLeftOut);

    bool isPretendMissing;
    /// For the pictures: as if the browser had the question.
    public void PretendBrowser(string who) { InBrowserWith = who; Notify(); }
    public void PretendTo(AccountState scene) { isPretendMissing = false; Pretend(_ => scene); IsLeftOut &= !IsActive; }
#endif

    void AccountEvents.Changed() => Queue.TryEnqueue(() =>
    {
        var before = State.Request?.Id;
        State = service!.State();
        IsLeftOut &= !IsActive;
        // However a sign-in ends, the next one starts from its first card.
        if (State.Phase is not AccountPhase.Waiting) (TypedCode, IsRecovering) = ("", false);
        Notify();
        if (State.Request is { } request && request.Id != before) Asked?.Invoke();
    });

    public void Start() => service?.Start();

    /// `answered`: the browser is done, so this app can come to the front again.
    public async Task SignInWithGoogle(Action answered)
    {
        if (Built("TiptopGoogleClient") is not { } client) return;
        var google = new GoogleSignIn(client, Built("TiptopGoogleSecret") ?? "", Open);
        await InBrowser("Google", answered, asking => service?.SignIn("google", new GoogleTokens(google, asking)));
    }

    public async Task SignInWithApple(Action answered)
    {
        using var apple = new AppleSignIn(Open);
        await InBrowser("Apple", answered, asking => service?.SignInWithApple(new AppleWay.Windows(apple.Port), new AppleAnswers(apple, asking)));
    }

    /// Windows would start any program for another kind of address.
    static void Open(Uri page)
    {
        if (page.Scheme != Uri.UriSchemeHttps) throw new ArgumentException("Only web pages.");
        Process.Start(new ProcessStartInfo(page.AbsoluteUri) { UseShellExecute = true });
    }

    /// One question in the browser. `Show`: it is open now, or not any more. `Late`: nobody answered in time.
    sealed record Asking(Action<bool> Show, Action Late, CancellationToken Stop);

    async Task InBrowser(string who, Action answered, Func<Asking, Task?> signIn)
    {
        // Not `IsInBrowser`, which comes a moment later: a second press in between would take the first one's cancel away.
        if (browser != null) return;
        using var stop = browser = new CancellationTokenSource();
        (IsLate, Trouble) = (false, null);
        void Show(bool now) => Queue.TryEnqueue(() => { InBrowserWith = now ? who : null; Notify(); if (!now && !stop.IsCancellationRequested) answered(); });
        void Late() => Queue.TryEnqueue(() => { IsLate = browser == stop; Notify(); });
        try { if (await IsReady() && !stop.IsCancellationRequested) await Do(() => signIn(new(Show, Late, stop.Token))); }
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

    public async Task SignInForTesting() { if (await IsReady()) await Do(() => service?.SignIn("test", new TestTokens())); }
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
    public void ProblemSeen() => service?.ProblemSeen();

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
        try { return await ask(); }
        catch (OperationCanceledException) { throw new PlatformException.Cancelled(); }
        catch (TimeoutException) { asking.Late(); throw new PlatformException.Cancelled(); }
        catch (Exception) { throw new PlatformException.Failed(Words.SignInFailed); }
        finally { asking.Show(false); }
    }

    sealed class TestTokens : IdTokens
    {
        public Task<string> Ask(string nonce) => Task.FromResult(EngineTools.TestIdToken("test@example.com", nonce));
    }
}
