using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.XamlTypeInfo;
using Microsoft.Windows.AppLifecycle;

namespace Tiptop;

static class Program
{
    [STAThread]
    static void Main()
    {
#if DEMO
        if (Demo.IsClick) { Demo.Click(); return; }
#endif
        WinRT.ComWrappersSupport.InitializeComWrappers();
        // One copy at a time. A second start brings up the first.
        var own = AppInstance.FindOrRegisterForKey(IsDemo ? "demo" : "main");
        if (!own.IsCurrent)
        {
            var started = AppInstance.GetCurrent().GetActivatedEventArgs();
            Task.Run(async () => await own.RedirectActivationToAsync(started)).Wait();
            return;
        }
        Application.Start(started =>
        {
            SynchronizationContext.SetSynchronizationContext(new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread()));
            new App(own);
        });
    }

#if DEMO
    static bool IsDemo => Demo.IsOn;
#else
    static bool IsDemo => false;
#endif
}

/// The screens are written in C# alone, so this says what a XAML file would.
sealed partial class App : Application, IXamlMetadataProvider
{
    readonly XamlControlsXamlMetaDataProvider types = new();
    readonly AppInstance instance;
    MainWindow? window;
    AppModel? model;
    Tray? tray;
    SystemNotices? notices;
    Updates? updates;
    NewVersions? versions;
    /// It outlives an `AppModel`: what was answered and counted belongs to this PC.
    WeeklyReport? report;

    public App(AppInstance instance)
    {
        this.instance = instance;
#if DEMO
        UnhandledException += (_, e) => { e.Handled = true; Demo.Fail(e.Exception); };
#endif
    }

    public IXamlType GetXamlType(Type type) => types.GetXamlType(type);
    public IXamlType GetXamlType(string fullName) => types.GetXamlType(fullName);
    public XmlnsDefinition[] GetXmlnsDefinitions() => types.GetXmlnsDefinitions();

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        Resources.MergedDictionaries.Add(new XamlControlsResources());
        Theme.Apply("auto");
        window = new MainWindow();
        var queue = window.DispatcherQueue;
        var model = Make();
        Theme.Apply(model.Settings.Appearance);
        Theme.Follow(() => queue.TryEnqueue(() => Theme.Apply(this.model!.Settings.Appearance)));
        // Also while it can't be opened, because it keeps trying.
        window.StaysOpen = () => this.model!.Host.IsChosen;
        window.Closed += (_, _) => Quit();
        instance.Activated += (_, _) => queue.TryEnqueue(window.ComeForward);

        tray = new Tray(window.Handle, Path.Combine(AppContext.BaseDirectory, "Tiptop.ico"), window.ComeForward, Menu);
        // An open computer closes when this PC locks or sleeps. Opening it again asks again.
        tray.Left += () => this.model!.Viewer.Session?.Leave();
        tray.Heard += window.Front.Hear;
        window.Front.Changed += () => { this.model!.Wallpapers.InFront(window.Front.Is); this.model.Notices?.Look(); };
        window.Front.Started(Native.IsLocked());
        report = window.Report = OwnReport.Make(window, model, () => versions);
        Run(model);
        var isQuiet = Updates.IsBackQuietly() || Environment.GetCommandLineArgs().Contains(LoginItem.Quietly);
        if (!isQuiet) window.Activate();
        if (Native.IsPackaged)
        {
            if (model.Host.IsChosen) LoginItem.TakeOver();
            updates = new(window, () => this.model!, Quit);
        }
        else if (OwnUpdates.Make(window, () => this.model, model.Settings, Quit) is { } versions)
        {
            this.versions = window.Versions = versions;
            versions.Changed += tray.Update;
        }
#if DEMO
        if (Demo.IsOn) Demo.Act(window, model);
#endif
    }

    /// `asNew`: after the last one deleted its keys.
    AppModel Make(AsNew? asNew = null)
    {
        try { return model = new(window!.DispatcherQueue, window.Handle, asNew, model?.Settings); }
        catch (Exception error)
        {
            if (Words.IsTakenOver(error))
            {
                LoginItem.Set(false);
                // Windows started it, and nobody asked for it.
                if (Environment.GetCommandLineArgs().Contains(LoginItem.Quietly)) Environment.Exit(0);
            }
            Native.MessageBox(0, Words.CannotStart(error), Words.IsTakenOver(error) ? "Use the other Tiptop on this PC" : "Tiptop can’t start", Words.IsTakenOver(error) ? 0x40u : 0x10);
            Environment.Exit(1);
            throw;
        }
    }

    void Run(AppModel model)
    {
        model.Viewer.Report = report;
        window!.Show(model);
        model.Wallpapers.InFront(window.Front.Is);
        model.Host.Changed += tray!.Update;
        // Requests that need an answer, even when the window is closed.
        model.Host.Asked += window.ComeForward;
        // A device that asks to be added never brings the window up: a notification tells its owner, and only a click opens it.
        if (model.Account is { } asked)
        {
            model.Notices = new(asked, notices ??= new(window, () => this.model!.Settings, () => this.model!.Notices?.Clicked()), window.Layout);
            asked.Changed += model.Notices.Look;
        }
        model.Renewed += asNew =>
        {
            model.Notices?.EndClick();
            Run(Make(asNew));
            if (asNew != null) return;
            this.model!.Account?.CouldNotRenew();
            // The first page says it by itself.
            if (this.model.First == null) window.SignIn();
        };
        model.Start();
        // They pressed the button, and the old keys went for that.
        if (model.Account is { } account && account.Own.TakeGoesOn()) _ = account.StartOwn(window.ComeForward);
    }

    (string, (string, Action?)?[]) Menu()
    {
        var host = model!.Host;
        var viewer = host.State.Viewer;
        var state = viewer != null ? $"{viewer} is viewing this PC" : host.IsOn ? "Your devices can open this PC" : host.IsChosen ? "Your devices may not reach this PC right now" : "This PC can’t be opened";
        (string, Action?)?[] asks = model.Account?.RequestId != null ? [("New sign-in request…", window!.ComeForward), null] : [];
        (string, Action?)?[] ends = viewer != null ? [($"Disconnect {viewer}", host.Disconnect)] : [];
        (string, Action?)?[] newer = [];
        // While somebody is connected it only says so, because nothing goes in before that ends.
        if (versions is { HasNewer: true } waiting && model.IsBusy) newer = waiting.Step is UpdateStep.Found or UpdateStep.Ready ? [(waiting.StepWords, null)] : [];
        else if (versions is { HasNewer: true } ready) newer = ready.Step == UpdateStep.Ready ? [("Restart Tiptop", () => _ = ready.Press())] : [("Update Tiptop", window!.ShowHelp)];
        return ($"Tiptop Remote\n{state}",
        [
            .. asks,
            (state, null), .. ends, null, .. newer,
            ("Open Tiptop Remote", window!.ComeForward), ("Quit Tiptop Remote", Quit),
        ]);
    }

    void Quit()
    {
        model?.Viewer.Session?.Leave();
        model?.Host.Stop();
        tray?.Dispose();
        notices?.Dispose();
        if (!OwnUpdates.IsWindowsEnding) versions?.Quits();
        Environment.Exit(0);
    }
}
