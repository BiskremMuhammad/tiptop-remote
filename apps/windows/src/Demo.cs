#if DEMO
using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Tiptop.Engine;
using Windows.Graphics.Imaging;

namespace Tiptop;

/// Pretend computers, to see and test every screen on one PC: `--demo`, with `--pin` as if Windows Hello was dismissed, `--look light`,
/// `--account code`, and `--steps "press:Open wait:500 type:246810 shot:name"` with the pictures in `--shots`. Not in the released app.
static partial class Demo
{
    static readonly string[] arguments = Environment.GetCommandLineArgs();
    public static bool IsOn => Has("--demo");
    public static bool Has(string name) => arguments.Contains(name);
    public static string? Option(string name) => Array.IndexOf(arguments, name) is >= 0 and var i && i + 1 < arguments.Length ? arguments[i + 1] : null;
    static string Folder => Option("--shots") ?? Path.GetTempPath();

    public static AccountState Account(string scene)
    {
        long ago(double hours) => DateTimeOffset.Now.AddHours(-hours).ToUnixTimeMilliseconds();
        AccountDevice[] devices =
        [
            new("1", "This PC", DevicePlatform.Windows, "tower-classic", true, true, true, ago(0)),
            new("2", "MacBook Air", DevicePlatform.Mac, "laptop-slim", false, true, true, ago(0)),
            new("3", "iPhone", DevicePlatform.Ios, null, false, false, false, ago(3)),
        ];
        var active = new AccountState(new AccountPhase.Active(), devices, null, null, false, "you@example.com", true, ago(0), null);
        var outside = new AccountState(new AccountPhase.SignedOut(), [], null, null, false, null, false, null, null);
        return scene switch
        {
            "waiting" => outside with { Phase = new AccountPhase.Waiting(null) },
            "code" => outside with { Phase = new AccountPhase.Waiting("482913") },
            "request" => active with { Request = new("1", "android", null, null) },
            "approve" => active with { Request = new("1", "android", "Pixel", "482913") },
            "recovery" => active with { RecoveryCode = ["K7Q2M", "9XTRA", "4HWPD", "ZC81N", "VB36E"] },
            "devices" => active,
            _ => outside,
        };
    }

    // MARK: Steps

    public static async void Act(MainWindow window, AppModel model)
    {
        if (Option("--steps") is not { } steps) return;
        try
        {
            await Task.Delay(1500);
            foreach (var step in steps.Split(' ', StringSplitOptions.RemoveEmptyEntries))
            {
                var (name, value) = step.Split(':', 2) is [var a, var b] ? (a, b.Replace('_', ' ')) : (step, "");
                switch (name)
                {
                    case "press": Press(window, value); break;
                    case "type": foreach (var digit in value) { Find<PinField>(window).Single().Press(digit); await Task.Delay(40); } break;
                    case "wait": await Task.Delay(int.Parse(value)); break;
                    // Until the other computer's picture has been on the screen for a while.
                    case "open":
                        for (var i = 0; model.Viewer.Session is not { HasPicture: true, Status: not "" }; i++)
                        {
                            if (i > 200) throw new TimeoutException($"No picture. {model.Viewer.Problem}");
                            await Task.Delay(100);
                        }
                        await Task.Delay(2500);
                        Log($"{model.Viewer.Session.Name}: {model.Viewer.Session.Size}, {model.Viewer.Session.Status}");
                        break;
                    case "check": Check(model); break;
                    case "full": window.ToggleFullScreen(); break;
                    case "shot": await Picture(window, value); break;
                    default: throw new ArgumentException(step);
                }
            }
            Log("done");
            Environment.Exit(0);
        }
        catch (Exception error) { Fail(error); }
    }

    static void Log(string text) => File.AppendAllText(Path.Combine(Folder, "log.txt"), text + "\n");

    public static void Fail(Exception error)
    {
        Log("FAILED " + error);
        Environment.Exit(1);
    }

    /// As a screen reader would, so this also shows that every button has a name.
    static void Press(MainWindow window, string name)
    {
        var found = Find<ButtonBase>(window).Where(button => button.IsEnabled && NameOf(button) == name).ToArray();
        if (found.Length == 0) throw new KeyNotFoundException($"No button “{name}”. There are: {string.Join(", ", Find<ButtonBase>(window).Select(NameOf))}");
        var peer = FrameworkElementAutomationPeer.CreatePeerForElement(found[0]);
        if (peer.GetPattern(PatternInterface.Invoke) is Microsoft.UI.Xaml.Automation.Provider.IInvokeProvider invoke) invoke.Invoke();
        else if (peer.GetPattern(PatternInterface.SelectionItem) is Microsoft.UI.Xaml.Automation.Provider.ISelectionItemProvider choice) choice.Select();
        else ((Microsoft.UI.Xaml.Automation.Provider.IToggleProvider)peer.GetPattern(PatternInterface.Toggle)).Toggle();
    }

    static string NameOf(ButtonBase button) => AutomationProperties.GetName(button) is { Length: > 0 } name ? name : button.Content as string ?? "";

    static IEnumerable<T> Find<T>(MainWindow window) where T : DependencyObject
    {
        IEnumerable<T> Inside(DependencyObject from)
        {
            if (from is UIElement { Visibility: Visibility.Collapsed } or UIElement { IsHitTestVisible: false }) yield break;
            if (from is T one) yield return one;
            for (var i = 0; i < VisualTreeHelper.GetChildrenCount(from); i++) foreach (var found in Inside(VisualTreeHelper.GetChild(from, i))) yield return found;
        }
        return Inside(window.Content);
    }

    /// The parts without a screen of their own.
    static void Check(AppModel model)
    {
        static void Must(bool isTrue, string what) { if (!isTrue) throw new InvalidOperationException(what); Log("ok: " + what); }
        Must(ClipboardText.Write("one\ntwo", isSecret: false) && ClipboardText.TryRead(out var text) && text == "one\ntwo", "copied text comes back with the same lines");
        Must(ClipboardText.Write("secret", isSecret: true) && ClipboardText.TryRead(out text) && text == null, "text marked as secret is never read");
        var file = Path.Combine(Folder, "settings.json");
        var settings = Settings.Read(file);
        (settings.IdleMinutes, settings.Looks["a"]) = (60, "laptop-pro-sand");
        settings.Save();
        Must(Settings.Read(file) is { IdleMinutes: 60, ShareClipboard: true } again && again.Looks["a"] == "laptop-pro-sand", "settings are kept");
        File.WriteAllText(file, "{ broken");
        Must(Settings.Read(file).IdleMinutes == 15, "a broken settings file starts over");
        File.Delete(file);
        Must(DeviceLook.Read("laptop-pro")?.Id == "laptop-pro-sand" && DeviceLook.Read("laptop-../x") == null && DeviceLook.Read(null) == null, "only looks that exist are accepted");
        var was = LoginItem.IsOn;
        LoginItem.Set(true);
        Must(LoginItem.IsOn, "it starts with Windows");
        LoginItem.Set(false);
        Must(!LoginItem.IsOn, "and stops doing so");
        if (was) LoginItem.Set(true);
        Must(model.Host.State.Devices.Length == 0, "the demo can't be opened");
        Must(DeviceLook.Kinds.All(kind => DeviceLook.Shapes(kind).All(shape => DeviceLook.Finishes.All(finish => File.Exists(Path.Combine(AppContext.BaseDirectory, "Devices", $"{kind}-{shape.Id}-{finish.Id}-15.webp"))))), "every picture is there");
        Log($"starts as {DeviceLook.ThisPc}, HEVC {EngineTools.CanShowHevc()}, on mains power {EngineTools.IsPluggedIn()}");
    }

    // MARK: Pictures

    [LibraryImport("user32.dll")] private static partial nint GetDC(nint window);
    [LibraryImport("user32.dll")] private static partial int ReleaseDC(nint window, nint context);
    [LibraryImport("gdi32.dll")] private static partial nint CreateCompatibleDC(nint context);
    [LibraryImport("gdi32.dll")] private static partial nint CreateDIBSection(nint context, ref Header info, uint usage, out nint bits, nint section, uint offset);
    [LibraryImport("gdi32.dll")] private static partial nint SelectObject(nint context, nint thing);
    [LibraryImport("gdi32.dll")][return: MarshalAs(UnmanagedType.Bool)] private static partial bool BitBlt(nint to, int x, int y, int width, int height, nint from, int fromX, int fromY, uint how);
    [LibraryImport("gdi32.dll")][return: MarshalAs(UnmanagedType.Bool)] private static partial bool DeleteObject(nint thing);
    [LibraryImport("gdi32.dll")][return: MarshalAs(UnmanagedType.Bool)] private static partial bool DeleteDC(nint context);
    [StructLayout(LayoutKind.Sequential)]
    struct Header { public int Size, Width, Height; public short Planes, Bits; public int Compression, ImageSize, XPels, YPels, Used, Important; }

    /// What is really on the screen where the window is, also the parts that Direct3D draws.
    static async Task Picture(MainWindow window, string name)
    {
        window.ComeForward();
        await Task.Delay(700);
        var (place, size) = (window.AppWindow.Position, window.AppWindow.Size);
        var pixels = Copy(place.X, place.Y, size.Width, size.Height);
        using var file = File.Create(Path.Combine(Folder, name + ".png"));
        var png = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, file.AsRandomAccessStream());
        png.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore, (uint)size.Width, (uint)size.Height, 96, 96, pixels);
        await png.FlushAsync();
        Log($"shot {name} {size.Width}x{size.Height}");
    }

    static byte[] Copy(int x, int y, int width, int height)
    {
        var screen = GetDC(0);
        var context = CreateCompatibleDC(screen);
        var header = new Header { Size = Marshal.SizeOf<Header>(), Width = width, Height = -height, Planes = 1, Bits = 32 };
        var bitmap = CreateDIBSection(screen, ref header, 0, out var bits, 0, 0);
        SelectObject(context, bitmap);
        BitBlt(context, 0, 0, width, height, screen, x, y, 0x40CC0020);
        var pixels = new byte[width * height * 4];
        Marshal.Copy(bits, pixels, 0, pixels.Length);
        DeleteDC(context);
        DeleteObject(bitmap);
        ReleaseDC(0, screen);
        return pixels;
    }
}
#endif
