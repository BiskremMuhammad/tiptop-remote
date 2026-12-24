using System.Diagnostics;
using System.Reflection;
using Microsoft.UI.Dispatching;
using Tiptop.Engine;
using Core = global::Tiptop.Engine.Tiptop;

namespace Tiptop;

/// The owner's account, as the engine sees it. It decides which devices are the owner's; opening one still asks, every time.
sealed class AccountModel : Observable, AccountEvents
{
    static readonly AccountState nothing = new(new AccountPhase.SignedOut(), [], null, null, false, null, null, null, false, null, null);
    public AccountState State { get; private set; } = nothing;
    public bool IsActive => State.Phase is AccountPhase.Active;
    public bool IsOnlyDevice => State.Devices.Length <= 1;
    /// This copy was built to sign in with Google: `-p:TiptopGoogleClient=… -p:TiptopGoogleSecret=…`.
    public readonly bool HasGoogle;
    /// The browser has the question, and this waits for its answer.
    public bool IsInBrowser { get; private set; }
    /// Only a server for development lets anyone sign in as anyone.
    public readonly bool HasTestSignIn;
    /// Something only this PC knows, such as a picture it can't read.
    public string? Trouble { get; private set; }
    /// Another device wants to be added.
    public event Action? Asked;

    readonly AccountService? service;
    CancellationTokenSource? browser;

    static string? Built(string key) => Assembly.GetExecutingAssembly().GetCustomAttributes<AssemblyMetadataAttribute>().FirstOrDefault(one => one.Key == key)?.Value is { Length: > 0 } value ? value : null;

    /// The server's address is part of the build: `-p:TiptopServer=…`. Without one there are no accounts, and pairing still works.
    public static AccountModel? Make(DispatcherQueue queue, Core core)
    {
        var server = Built("TiptopServer");
#if DEMO
        if (Demo.IsOn) return Demo.Option("--account") is { } scene ? new(queue, Demo.Account(scene)) : null;
        server = Environment.GetEnvironmentVariable("TIPTOP_SERVER") ?? server;
#endif
        return string.IsNullOrEmpty(server) ? null : new(queue, core, server);
    }

    AccountModel(DispatcherQueue queue, Core core, string server) : base(queue)
    {
        HasGoogle = Built("TiptopGoogleClient") != null;
        HasTestSignIn = !HasGoogle && EngineTools.IsLocalServer(server);
        service = core.Account(server, DevicePlatform.Windows, DeviceLook.ThisPc, this);
        State = service.State();
    }

#if DEMO
    AccountModel(DispatcherQueue queue, AccountState scene) : base(queue) => (HasTestSignIn, HasGoogle, State) = (false, true, scene);
#endif

    void AccountEvents.Changed() => Queue.TryEnqueue(() =>
    {
        var before = State.Request?.Id;
        State = service!.State();
        Notify();
        if (State.Request is { } request && request.Id != before) Asked?.Invoke();
    });

    public void Start() => service?.Start();

    /// `answered`: the browser is done, so this app can come to the front again.
    public async Task SignInWithGoogle(Action answered)
    {
        if (IsInBrowser || Built("TiptopGoogleClient") is not { } client) return;
        using var stop = browser = new CancellationTokenSource();
        var google = new GoogleSignIn(client, Built("TiptopGoogleSecret") ?? "", page => Process.Start(new ProcessStartInfo(page.AbsoluteUri) { UseShellExecute = true }));
        void InBrowser(bool now) => Queue.TryEnqueue(() => { IsInBrowser = now; Notify(); if (!now && !stop.IsCancellationRequested) answered(); });
        try { await Do(() => service?.SignIn("google", new GoogleTokens(google, InBrowser, stop.Token))); }
        finally { browser = null; }
    }

    public void LeaveBrowser() => browser?.Cancel();

    public Task SignInForTesting() => Do(() => service?.SignIn("test", new TestTokens()));
    public Task Recover(string code) => Do(() => service?.Recover(code));
    public Task Look(string request) => Do(() => service?.Look(request));
    public Task Approve() => Do(() => service?.Approve());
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
    public void Decline() => service?.Decline();
    /// Asks for Windows Hello. False when it didn't come to that, so that they can try again.
    public Task<bool> CodesMatch() => service?.CodesMatch() ?? Task.FromResult(true);
    public void Cancel() => service?.CancelJoining();
    public void CodeSaved() => service?.RecoveryCodeSaved();
    public void ProblemSeen() => service?.ProblemSeen();

    /// What goes wrong is in `State.Problem`.
    static async Task Do(Func<Task?> work) { if (work() is { } task) await task; }

    sealed class GoogleTokens(GoogleSignIn google, Action<bool> inBrowser, CancellationToken stop) : IdTokens
    {
        public async Task<string> Ask(string nonce)
        {
            inBrowser(true);
            try { return await google.Ask(nonce, stop); }
            catch (OperationCanceledException) { throw new PlatformException.Cancelled(); }
            catch (Exception error) { throw new PlatformException.Failed(error.Message); }
            finally { inBrowser(false); }
        }
    }

    sealed class TestTokens : IdTokens
    {
        public Task<string> Ask(string nonce) => Task.FromResult(EngineTools.TestIdToken("test@example.com", nonce));
    }
}
