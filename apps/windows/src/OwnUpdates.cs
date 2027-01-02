using System.Reflection;
using Tiptop.Engine;

namespace Tiptop;

/// Has the engine bring new versions to a copy that no store looks after. See `NewVersions` for when, and `updates.rs` for what it takes.
sealed class OwnUpdates(Updater updater) : IVersions
{
    /// The number of this build, which grows with every one. 0: nobody released it, so it stays as it is.
    public static uint Own => uint.TryParse(Assembly.GetExecutingAssembly().GetCustomAttributes<AssemblyMetadataAttribute>().FirstOrDefault(one => one.Key == "TiptopBuild")?.Value, out var own) ? own : 0;

    /// Null in a package and in a build that nobody released.
    public static NewVersions? Make(MainWindow window, Func<AppModel?> model, Settings settings, Action quit)
    {
        Updater updater;
        try
        {
#if DEMO
            if (Demo.Option("--newer") is { } scene) { settings.UpdatesItself = scene != "found"; return Demo.Newer(scene, window); }
            if (Demo.Option("--updates") is { } home) updater = Updater.Pretend(Demo.Option("--folder")!, uint.Parse(Demo.Option("--own")!), home, Demo.Option("--key")!);
            else if (Demo.IsOn) return null;
            else
#endif
            if (Native.IsPackaged || Own == 0) return null;
            else updater = new Updater(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Tiptop Remote"), Own);
        }
        catch (UpdateException) { return null; }

        var queue = window.DispatcherQueue;
        var made = new NewVersions(new OwnUpdates(updater), settings.Updates, () => settings.UpdatesItself, () => model()?.IsBusy ?? true, Idle,
            () => Native.GetForegroundWindow() == window.Handle, settings.Save, quit, act => queue.TryEnqueue(() => act()), () => DateTimeOffset.UtcNow.ToUnixTimeSeconds());
        var timer = queue.CreateTimer();
        // The first one only after a minute: until then the installer that started this may still run from the folder.
        timer.Interval = Every;
        var isFirst = true;
        timer.Tick += async (_, _) =>
        {
            if (isFirst) await Task.Run(updater.Clear);
            isFirst = false;
            await made.Tick();
        };
        made.Changed += () => timer.Interval = made.IsWaiting ? TimeSpan.FromSeconds(2) : Every;
        window.Front.Changed += async () => { if (window.Front.Is && !isFirst) await made.Wake(); };
        timer.Start();
        return made;
    }

    static TimeSpan Idle() =>
#if DEMO
        Demo.Has("--after") ? TimeSpan.MaxValue :
#endif
        Native.Idle();
    static TimeSpan Every =>
#if DEMO
        Demo.Has("--after") ? TimeSpan.FromSeconds(2) :
#endif
        TimeSpan.FromMinutes(1);

    /// Windows shuts down or signs the person out. Nothing may be put in then.
    public static bool IsWindowsEnding => Native.GetSystemMetrics(0x2000) != 0;

    public Task<INewer?> Look(uint highest) => Told<INewer?>(async () => await updater.Look(highest) is { } found ? new Newer(found) : null);

    sealed class Newer(FoundUpdate found) : INewer
    {
        public string Name { get; } = found.Name();
        public uint Build { get; } = found.Build();
        public Task<ILoaded> Load(Action<int> percent) => Told<ILoaded>(async () => new Loaded(await found.Load(new Progress(percent))));
        public void Stop() => found.Stop();
    }

    sealed class Progress(Action<int> percent) : UpdateProgress { public void Percent(byte now) => percent(now); }

    sealed class Loaded(LoadedUpdate loaded) : ILoaded
    {
        public void Start(Afterwards after)
        {
            try { loaded.Start(after switch { Afterwards.Opens => AfterUpdate.Opens, Afterwards.OpensQuietly => AfterUpdate.OpensQuietly, _ => AfterUpdate.StaysClosed }); }
            catch (UpdateException error) { throw Why(error); }
        }
        public void Dispose() => loaded.Dispose();
    }

    static async Task<T> Told<T>(Func<Task<T>> work)
    {
        try { return await work(); }
        catch (UpdateException error) { throw Why(error); }
    }

    static UpdateFailed Why(UpdateException error) => new(error switch { UpdateException.Offline => UpdateTrouble.Offline, UpdateException.Unsafe => UpdateTrouble.Unsafe, _ => UpdateTrouble.Failed });
}
