using Microsoft.UI.Dispatching;
using Tiptop.Engine;
using Windows.Security.Credentials.UI;
using Core = global::Tiptop.Engine.Tiptop;

namespace Tiptop;

/// Something the screens show. Lives on the window's thread and tells them when it changed, once for several changes in a row.
abstract class Observable(DispatcherQueue queue)
{
    protected readonly DispatcherQueue Queue = queue;
    bool isTold;
    public event Action? Changed;

    protected void Notify()
    {
        if (isTold) return;
        isTold = true;
        Queue.TryEnqueue(() => { isTold = false; Changed?.Invoke(); });
    }

    /// Another one goes on in its place, so nobody hears of this one any more.
    public void Retire() => Changed = null;
}

/// Everything the app has, for as long as it runs, or until this PC goes on with new keys.
sealed class AppModel
{
    public readonly Settings Settings;
    public readonly WindowsPc Pc;
    public readonly Core Core;
    public readonly Viewer Viewer;
    public readonly WallpaperModel Wallpapers;
    public readonly HostModel Host;
    /// Null when this copy was built without a server.
    public readonly AccountModel? Account;
    /// Null without an account to ask for something.
    public Notices? Notices;
    public readonly nint Window;
    /// Where the lists are. Null with pretend computers.
    public readonly string? Folder;
    /// Its keys are gone for good, and another `AppModel` has to go on. Null: they couldn't be deleted. Then it goes on as after a restart.
    public event Action<AsNew?>? Renewed;

    /// Throws when this PC can't keep Tiptop's keys. `asNew` and `kept`: after `Renewed`, and the settings from before.
    public AppModel(DispatcherQueue queue, nint window, AsNew? asNew = null, Settings? kept = null)
    {
        Window = window;
#if DEMO
        if (Demo.IsOn)
        {
            // Past the first start, unless that is what one wants to see.
            Settings = kept ?? new() { Appearance = Demo.Option("--look") ?? "auto", HostEnabled = Demo.IsHeld || Demo.IsLeftOut, SkippedWelcome = !Demo.Has("--first"), WasAsked = !Demo.Has("--first") };
            Pc = WindowsPc.Demo(Demo.Has("--pin"));
        }
        else
#endif
        {
            var folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Tiptop Remote");
            // Before anything reads or saves. In a package it is another one, and the lists of a plain copy move there first.
            folder = EngineTools.OwnFolder(folder);
            Directory.CreateDirectory(folder);
            Settings = kept ?? Settings.Read(Path.Combine(folder, "settings.json"));
            (Folder, Pc) = (folder, new(Environment.MachineName, folder));
        }
        Core = Pc.Tiptop();
        if (Inbox.Folder is { } inbox) Core.SetInbox(inbox);
        Pc.SetWindow(window);
        Viewer = new(queue, Pc, Core, Settings);
        Wallpapers = new(queue, Core, Viewer);
        Host = new(queue, this);
        // Whoever turned it on somewhere else was asked already, and turning it off is an answer too.
        Host.Changed += () => { if (Host.IsChosen && !Settings.WasAsked) { Settings.WasAsked = true; Settings.Save(); } };
        Account = AccountModel.Make(queue, this, asNew);
        if (Account != null)
        {
            Viewer.Account = Account;
            // Making the account may have changed which computers can be opened.
            Viewer.Refresh();
            Account.Changed += () => { Viewer.Refresh(); Host.Refresh(); };
        }
    }

    /// The page of the first start that is due. Null: none, so the home screen.
    public FirstPage? First => new FirstStart(HasServer: Account != null, IsSignedOut: Account?.State.Phase is AccountPhase.SignedOut or AccountPhase.Working, IsOnAccount: Account?.IsActive == true,
        HasComputers: Viewer.Devices.Any(device => device.IsPaired), IsOn: Host.IsChosen, Settings.SkippedWelcome, Settings.WasAsked).Page;

    /// "Not now" on the first page, also while the browser is open.
    public void SkipWelcome()
    {
        Account?.LeaveSignIn();
        Account?.ProblemSeen();
        Settings.SkippedWelcome = true;
        Settings.Save();
    }

    public void SkipQuestion() { Settings.WasAsked = true; Settings.Save(); }

    /// Settings answers: Windows Hello asks for a new PIN, or it is being typed or saved.
    public Func<bool> IsSettingPin = () => false;
    /// A computer is open here, or somebody is at this one.
    public bool IsConnected => Host.State.Viewer != null || Viewer.Session != null;
    /// Somebody uses a computer through this app, or is in the middle of something. An update restarts the app, so whatever mustn't be interrupted goes in here.
    public bool IsBusy => IsSettingPin() ||
        Viewer.Report?.IsAsking == true || Host.State is { Viewer: not null } or { IsPairing: true } or { Request: not null } || Host.IsAsking
        || Viewer.Session != null || Viewer.Opening != null || Viewer.CodeCheck != null || !Settings.IsSaved
        || Account is { } account && (account.State.Request != null || account.State.RecoveryCode != null || account.IsPreparing || account.IsInBrowser
            || account.State.Phase is not (AccountPhase.Active or AccountPhase.SignedOut));

    public void Start()
    {
        Host.StartIfEnabled();
        Viewer.Browse();
        Account?.Start();
    }

    // MARK: New keys

    IEnumerable<Peer> Pairs => Core.Hosts().Where(peer => !peer.FromAccount);
    /// Computers that this PC opens, or devices that open this PC, which were paired by hand.
    public bool HasPairs =>
#if DEMO
        !Demo.Has("--alone") &&
#endif
        (Pairs.Any() || Host.HasPairs);

    /// Ends every pairing made by hand and deletes both keys for good. After that, `Renewed`.
    /// This one never goes on, also when it fails: if only a part is deleted, the next `WindowsPc` deletes the rest before it uses any key.
    public async Task Renew(AsNew next)
    {
        // Nothing may use the keys any more, or save something where the next ones keep it.
        Viewer.Cancel();
        Viewer.Session?.Leave();
        Host.Rest();
        Account?.Rest();
        var paired = Pairs.Select(peer => peer.Id()).ToArray();
        var isDone = true;
        try { await Task.Run(Pc.ForgetKeys); }
        catch (EngineException) { isDone = false; }
#if DEMO
        if (Demo.Option("--then") == "broken") isDone = false;
#endif
        if (isDone)
        {
            foreach (var id in paired) Settings.Looks.Remove(id);
            Settings.Save();
        }
        Wallpapers.InFront(false);
        foreach (var part in (Observable?[])[Viewer, Wallpapers, Host, Account]) part?.Retire();
        Account?.End();
        Pc.Dispose();
        Renewed?.Invoke(isDone ? next : null);
    }

    public void SetAppearance(string look)
    {
        Settings.Appearance = look;
        Settings.Save();
        Theme.Apply(look);
    }

    public const string SetUpHello = "First set up Windows Hello in Windows Settings.";
    public const string HelloFailed = "Windows Hello didn’t work. Try again.";
    public static async Task<bool> HasHello()
    {
#if DEMO
        if (Demo.IsOn) return !Demo.Has("--no-hello");
#endif
        return await UserConsentVerifier.CheckAvailabilityAsync() == UserConsentVerifierAvailability.Available;
    }

    /// Someone at an unlocked PC must not be able to give themselves a way back in. Null if they are the owner, or what to tell them.
    public async Task<string?> OwnerIsHere(string reason)
    {
#if DEMO
        if (Demo.IsOn) return Demo.Owner == null ? null : await Demo.Owner;
#endif
        const string refused = "";
        try
        {
            if (!await HasHello()) return SetUpHello;
            var answer = await UserConsentVerifierInterop.RequestVerificationForWindowAsync(Window, reason);
            return answer == UserConsentVerificationResult.Verified ? null : refused;
        }
        catch (Exception) { return HelloFailed; }
    }
}
