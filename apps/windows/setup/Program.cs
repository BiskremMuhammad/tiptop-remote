using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows;

namespace Tiptop.Setup;

/// What it is started with, always by our installer or uninstaller:
///   --install <Tiptop-Setup.exe>    puts Tiptop in, or a newer one over it
///   --says old|arm|newer|other      why it doesn't go in
///   --remove <name>                 asks, and tells the uninstaller through `Signals` with that name
///   --again <unins000.exe>          starts the uninstaller once more in our way, for whoever opened it in its folder
///   --look <page>                   only shows a page, for the pictures
static class Program
{
    public static readonly string Folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Tiptop Remote");
    public static readonly string App = Path.Combine(Folder, "Tiptop Remote.exe");

    [STAThread]
    static int Main(string[] args)
    {
        string? After(string name) => args.SkipWhile(one => one != name).Skip(1).FirstOrDefault();
        if (After("--again") is { } uninstaller) return Again(uninstaller);

        using var only = new Mutex(true, "Tiptop-Setup-window", out var isFirst);
        if (!isFirst) { Native.CallOther(); return 0; }
        // The uninstaller waits as long as this is there.
        using var alive = After("--remove") is { } name ? new Mutex(false, name) : null;
        var start = After("--look") is { } look ? (Page)Enum.Parse(typeof(Page), look, true)
            : alive != null ? Page.Remove
            : After("--says") switch { "old" => Page.OldWindows, "arm" => Page.Arm, "newer" => Page.Newer, "other" => Page.Other, _ => File.Exists(App) ? Page.Update : Page.Install };
        IWork? work = After("--look") != null ? null : alive != null ? new Removing(After("--remove")!) : After("--install") is { } setup ? new Installing(setup) : null;
        new Application().Run(new SetupWindow(start, work));
        return 0;
    }

    /// The uninstaller that started this must be gone first, because it holds its own file.
    static int Again(string uninstaller)
    {
        var data = Path.ChangeExtension(uninstaller, ".dat");
        for (var i = 0; i < 50; i++)
        {
            try { using (File.Open(data, FileMode.Open, FileAccess.ReadWrite, FileShare.None)) break; }
            catch (IOException) { Thread.Sleep(200); }
            catch (UnauthorizedAccessException) { return 1; }
        }
        Process.Start(new ProcessStartInfo(uninstaller, "/VERYSILENT /SUPPRESSMSGBOXES /ASK") { UseShellExecute = false, WorkingDirectory = Path.GetTempPath() });
        return 0;
    }
}
