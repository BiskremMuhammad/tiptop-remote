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
}

/// Everything the app has, for as long as it runs.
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
    public readonly nint Window;

    /// Throws when this PC can't keep Tiptop's keys.
    public AppModel(DispatcherQueue queue, nint window)
    {
        Window = window;
#if DEMO
        if (Demo.IsOn)
        {
            // Past the first start, unless that is what one wants to see.
            Settings = new() { Appearance = Demo.Option("--look") ?? "auto", HostEnabled = Demo.IsHeld || Demo.IsLeftOut, SkippedWelcome = !Demo.Has("--first"), WasAsked = !Demo.Has("--first") };
            Pc = WindowsPc.Demo(Demo.Has("--pin"));
        }
        else
#endif
        {
            var folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Tiptop Remote");
            Directory.CreateDirectory(folder);
            Settings = Settings.Read(Path.Combine(folder, "settings.json"));
            Pc = new(Environment.MachineName, folder);
        }
        Core = Pc.Tiptop();
        if (Inbox.Folder is { } inbox) Core.SetInbox(inbox);
        Pc.SetWindow(window);
        Viewer = new(queue, Pc, Core, Settings);
        Wallpapers = new(queue, Core, Viewer);
        Host = new(queue, this);
        // Whoever turned it on somewhere else was asked already, and turning it off is an answer too.
        Host.Changed += () => { if (Host.IsChosen && !Settings.WasAsked) { Settings.WasAsked = true; Settings.Save(); } };
        Account = AccountModel.Make(queue, Core, Pc);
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

    public void Start()
    {
        Host.StartIfEnabled();
        Viewer.Browse();
        Account?.Start();
    }

    public void SetAppearance(string look)
    {
        Settings.Appearance = look;
        Settings.Save();
        Theme.Apply(look);
    }

    public const string SetUpHello = "First set up Windows Hello in Windows Settings.";
    public static async Task<bool> HasHello() => await UserConsentVerifier.CheckAvailabilityAsync() == UserConsentVerifierAvailability.Available;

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
        catch (Exception) { return "Windows Hello didn’t work. Try again."; }
    }
}
