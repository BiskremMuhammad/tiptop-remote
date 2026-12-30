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
        timer = window.DispatcherQueue.CreateTimer();
        timer.Interval = Every;
        timer.Tick += (_, _) =>
        {
            // The quick questions first.
            if (model().IsBusy || Native.Idle() < Away || !IsWaiting || WasTried) return;
            timer.Stop();
            if (ComeBack(Native.GetForegroundWindow() == window.Handle)) quit(); else timer.Start();
        };
        timer.Start();
    }

    static ApplicationDataContainer Notes => ApplicationData.Current.LocalSettings;
    static string Version { get { var own = Package.Current.Id.Version; return $"{own.Major}.{own.Minor}.{own.Build}.{own.Revision}"; } }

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

    /// Once a day at most, or a version that Windows can't put in would have it restart all day.
    static bool WasTried
    {
        get
        {
            try
            {
                return Notes.Values[Tried] is string tried && tried.Split(' ') is [var version, var time] && version == Version
                    && long.TryParse(time, out var then) && DateTimeOffset.UtcNow.ToUnixTimeSeconds() - then is >= 0 and < 24 * 60 * 60;
            }
            // While Windows puts the new one aside, it sometimes doesn't find this app. The next look asks again.
            catch (Exception) { return true; }
        }
    }

    /// Has Windows start this app a few seconds after it ended, which puts the new version in. Returns false if that can't be done.
    static bool ComeBack(bool wasInFront)
    {
        try
        {
            var now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            // Before anything is noted: when Windows doesn't find this app just now, this was no try.
            var (family, version) = (Package.Current.Id.FamilyName, Version);
            Notes.Values[Tried] = $"{version} {now}";
            Notes.Values[Back] = $"{(wasInFront ? "shown" : "hidden")} {now}";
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
