using System.Diagnostics;
using Microsoft.UI.Dispatching;
using Microsoft.Windows.Management.Deployment;
using Windows.ApplicationModel;
using Windows.Storage;

namespace Tiptop;

/// The Microsoft Store brings new versions. While Tiptop runs, Windows only puts one aside (`UpdateWhileInUse` in `AppxManifest.xml`), and Tiptop
/// always runs. So it restarts itself when that cuts nobody off and nobody sees it, as on a Mac. Windows never starts it again by itself, and
/// until it runs again this PC can't be opened.
sealed class Updates
{
    const string Back = "back", Tried = "tried";
    /// Nobody touched this PC for so long.
    static TimeSpan Away =>
#if DEMO
        Demo.Has("--after") ? TimeSpan.FromSeconds(5) :
#endif
        TimeSpan.FromMinutes(10);
    static TimeSpan Every =>
#if DEMO
        Demo.Has("--after") ? TimeSpan.FromSeconds(2) :
#endif
        TimeSpan.FromMinutes(1);

    readonly DispatcherQueueTimer timer;

    /// `quit`: ends the app in order. Only for a copy in a package.
    public Updates(MainWindow window, Func<AppModel> model, Action quit)
    {
        var waiting = new WaitingVersion(() => IsWaiting, Own, () => Notes.Values[Tried] as string, tried => Notes.Values[Tried] = tried,
            family => ComeBack(family, Native.GetForegroundWindow() == window.Handle), () => DateTimeOffset.UtcNow.ToUnixTimeSeconds());
        timer = window.DispatcherQueue.CreateTimer();
        timer.Interval = Every;
        timer.Tick += (_, _) =>
        {
            // The quick questions first.
            if (model().IsBusy || Native.Idle() < Away || !waiting.Look()) return;
            timer.Stop();
            quit();
        };
        timer.Start();
    }

    static ApplicationDataContainer Notes => ApplicationData.Current.LocalSettings;
    static (string Family, string Version) Own()
    {
        var own = Package.Current.Id;
        return (own.FamilyName, $"{own.Version.Major}.{own.Version.Minor}.{own.Version.Build}.{own.Version.Revision}");
    }

    /// Windows has a new version ready and waits for this one to end.
    public static bool IsWaiting
    {
        get
        {
            // Microsoft's page asks for the family's name, but it wants the whole name of the version that runs. Their own test does that too.
            try { return PackageDeploymentManager.GetDefault().IsPackageRegistrationPending(Package.Current.Id.FullName); }
#if DEMO
            catch (Exception error) { Demo.Note("updates: " + error); return false; }
#else
            catch (Exception) { return false; }
#endif
        }
    }

    /// Has Windows start this app a few seconds after it ended, which puts the new version in. Returns false if that can't be done.
    static bool ComeBack(string family, bool wasInFront)
    {
        try
        {
            Notes.Values[Back] = $"{(wasInFront ? "shown" : "hidden")} {DateTimeOffset.UtcNow.ToUnixTimeSeconds()}";
#if DEMO
            Demo.Keep(Notes);
#endif
            // By their full names, so that nothing else can answer to them. Windows knows this app by its package, and takes no options for it.
            var (system, windows) = (Environment.SystemDirectory, Environment.GetFolderPath(Environment.SpecialFolder.Windows));
            var later = $"/d /c \"\"{system}\\ping.exe\" -n 6 127.0.0.1 >nul & \"{windows}\\explorer.exe\" shell:AppsFolder\\{family}!App\"";
            using var started = Process.Start(new ProcessStartInfo($"{system}\\cmd.exe", later) { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = system });
            return started != null;
        }
        catch (Exception) { return false; }
    }

    /// Whether this start is the one after a new version, and the window wasn't in front before: it mustn't come up over a film. Ask only once.
    public static bool IsBackQuietly()
    {
        if (!Native.IsPackaged) return false;
        try
        {
            var back = Notes.Values[Back] as string;
            Notes.Values.Remove(Back);
            return back?.Split(' ') is ["hidden", var time] && long.TryParse(time, out var then) && DateTimeOffset.UtcNow.ToUnixTimeSeconds() - then is >= 0 and < 5 * 60;
        }
        catch (Exception) { return false; }
    }
}
