using System.Reflection;
using Microsoft.UI.Dispatching;
using Tiptop.Engine;
using Core = global::Tiptop.Engine.Tiptop;

namespace Tiptop;

/// The owner's account, as the engine sees it. It decides which devices are the owner's; opening one still asks, every time.
sealed class AccountModel : Observable, AccountEvents
{
    static readonly AccountState nothing = new(new AccountPhase.SignedOut(), [], null, null, false, null, false, null, null);
    public AccountState State { get; private set; } = nothing;
    public bool IsActive => State.Phase is AccountPhase.Active;
    public bool IsOnlyDevice => State.Devices.Length <= 1;
    /// Only a server for development lets anyone sign in as anyone.
    public readonly bool HasTestSignIn;
    /// Another device wants to be added.
    public event Action? Asked;

    readonly AccountService? service;

    /// The server's address is part of the build: `-p:TiptopServer=…`. Without one there are no accounts, and pairing still works.
    public static AccountModel? Make(DispatcherQueue queue, Core core)
    {
        var server = Assembly.GetExecutingAssembly().GetCustomAttributes<AssemblyMetadataAttribute>().FirstOrDefault(one => one.Key == "TiptopServer")?.Value;
#if DEMO
        if (Demo.IsOn) return Demo.Option("--account") is { } scene ? new(queue, Demo.Account(scene)) : null;
        server = Environment.GetEnvironmentVariable("TIPTOP_SERVER") ?? server;
#endif
        return string.IsNullOrEmpty(server) ? null : new(queue, core, server);
    }

    AccountModel(DispatcherQueue queue, Core core, string server) : base(queue)
    {
        HasTestSignIn = EngineTools.IsLocalServer(server);
        service = core.Account(server, DevicePlatform.Windows, DeviceLook.ThisPc, this);
        State = service.State();
    }

#if DEMO
    AccountModel(DispatcherQueue queue, AccountState scene) : base(queue) => (HasTestSignIn, State) = (true, scene);
#endif

    void AccountEvents.Changed() => Queue.TryEnqueue(() =>
    {
        var before = State.Request?.Id;
        State = service!.State();
        Notify();
        if (State.Request is { } request && request.Id != before) Asked?.Invoke();
    });

    public void Start() => service?.Start();

    public Task SignInForTesting() => Do(() => service?.SignIn("test", new TestTokens()));
    public Task Recover(string code) => Do(() => service?.Recover(code));
    public Task Look(string request) => Do(() => service?.Look(request));
    public Task Approve() => Do(() => service?.Approve());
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

    sealed class TestTokens : IdTokens
    {
        public Task<string> Ask(string nonce) => Task.FromResult(EngineTools.TestIdToken("test@example.com", nonce));
    }
}
