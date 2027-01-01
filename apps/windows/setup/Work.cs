using System;
using System.Diagnostics;
using System.IO;
using System.Threading;
using System.Threading.Tasks;

namespace Tiptop.Setup;

/// What goes on behind the window.
interface IWork
{
    /// Done, or false when it didn't work. Everything is as before then. `window`: its handle, for the progress.
    Task<bool> Do(IntPtr window);
    bool CanStop { get; }
    void Stop();
}

/// The same Tiptop-Setup.exe once more, without a window of its own. It sends its real progress, see `Tell` in installer.iss.
sealed class Installing(string setup) : IWork
{
    Mutex? stop;
    string stops = "";
    public bool CanStop => true;
    /// It looks for this name while it works.
    public void Stop() => stop ??= new Mutex(false, stops);

    public async Task<bool> Do(IntPtr window)
    {
        stop?.Dispose();
        (stop, stops) = (null, $"Tiptop-Setup-stop-{window}");
        try
        {
            using var run = Process.Start(new ProcessStartInfo(setup, $"/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /AFTER=window /WINDOW={window}") { UseShellExecute = false });
            await Task.Run(run.WaitForExit);
            return run.ExitCode == 0 && File.Exists(Program.App);
        }
        catch (System.ComponentModel.Win32Exception) { return false; }
    }
}

/// The uninstaller started this window and waits for its answers. Each signal is only a name that exists: `<name>.go1` from here, `.failed1` or `.done` from there.
sealed class Removing(string name) : IWork
{
    int round;
    Mutex? go;
    public bool CanStop => false;
    public void Stop() { }

    public async Task<bool> Do(IntPtr window)
    {
        go?.Dispose();
        go = new Mutex(false, $"{name}.go{++round}");
        // It takes two seconds. After a minute it isn't there any more.
        for (var i = 0; i < 600; i++)
        {
            if (Is("done")) return true;
            if (Is($"failed{round}")) return false;
            await Task.Delay(100);
        }
        return !File.Exists(Program.App);
    }

    bool Is(string what)
    {
        if (!Mutex.TryOpenExisting($"{name}.{what}", out var found)) return false;
        found.Dispose();
        return true;
    }
}
