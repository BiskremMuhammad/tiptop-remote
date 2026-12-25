#if DEMO
using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Tiptop.Engine;
using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Graphics.Imaging;

namespace Tiptop;

/// Pretend computers, to see and test every screen on one PC: `--demo`, with `--pin` as if Windows Hello was dismissed, `--look light`,
/// `--account code`, and `--steps "press:Open open keys type:246810 shot:name"` with the pictures in `--shots`. Not in the released app.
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
            new("1", "Studio PC", "Studio PC", DevicePlatform.Windows, "tower-classic", true, true, true, ago(0)),
            new("2", "Travel Mac", "MacBook Air", DevicePlatform.Mac, "laptop-slim", false, true, true, ago(0)),
            new("3", "iPhone", "iPhone", DevicePlatform.Ios, null, false, false, false, ago(3)),
        ];
        var active = new AccountState(new AccountPhase.Active(), devices, null, false, null, false, null, false, "you@example.com", "Alex Morgan", null, true, ago(0), null);
        var outside = new AccountState(new AccountPhase.SignedOut(), [], null, false, null, false, null, false, null, null, null, false, null, null);
        return scene switch
        {
            "waiting" => outside with { Phase = new AccountPhase.Waiting(null) },
            "code" => outside with { Phase = new AccountPhase.Waiting("482913") },
            "request" => active with { Request = new("1", "android", null, null) },
            "approve" => active with { Request = new("1", "android", "Pixel", "482913") },
            "recovery" => active with { RecoveryCode = ["K7Q2M", "9XTRA", "4HWPD", "ZC81N", "VB36E"] },
            "unsaved" => active with { IsRecoveryCodeUnsaved = true },
            "lost" => outside with { Problem = new AccountProblem.NotOnAccount() },
            "offline" => active with { IsConnected = false, LastChecked = ago(26) },
            "devices" => active,
            _ => outside,
        };
    }

    // MARK: Files

    /// Never the real Downloads folder.
    public static string Inbox => Directory.CreateDirectory(Path.Combine(Path.GetTempPath(), "Tiptop demo, over here")).FullName;

    static string Sample(string name, int size)
    {
        var folder = Directory.CreateDirectory(Path.Combine(Path.GetTempPath(), "Tiptop demo, samples")).FullName;
        File.WriteAllBytes(Path.Combine(folder, name), Enumerable.Range(0, size).Select(i => (byte)(i * 7)).ToArray());
        return Path.Combine(folder, name);
    }

    static async Task Send(AppModel model)
    {
        var there = EngineTools.DemoCopy([]);
        model.Viewer.Session!.Files.Send([Sample("Summer.mov", 30_000_000)]);
        await Saved("Summer.mov", 30_000_000, there);
    }

    static async Task Saved(string name, int size, string folder)
    {
        var file = Path.Combine(folder, name);
        for (var i = 0; !File.Exists(file); i++)
        {
            if (i > 200) throw new TimeoutException($"{name} never arrived");
            await Task.Delay(50);
        }
        Must(File.ReadAllBytes(file).SequenceEqual(Enumerable.Range(0, size).Select(i => (byte)(i * 7))), $"{name} arrived whole");
        Must(File.ReadAllText(file + ":Zone.Identifier").Contains("ZoneId=3"), "Windows knows that it came from another computer");
        Must(Directory.GetDirectories(folder).Length == 0, "nothing hidden stays behind");
        File.Delete(file);
        await Task.Delay(400);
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
                    // Types a name and clicks somewhere else, which keeps it.
                    case "write": await Write(window, value); break;
                    case "photo": await Photo(model); break;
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
                    case "check": await Check(model); break;
                    case "send": await Send(model); break;
                    case "copy": EngineTools.DemoCopy([Sample("Notes from there.txt", 3)]); await Task.Delay(700); break;
                    case "saved": await Saved("Notes from there.txt", 3, Inbox); break;
                    case "forget": EngineTools.DemoForget(); break;
                    case "keys": await Keys(window); break;
                    case "front": await InFront(window, model); break;
                    case "scroll": Find<ScrollViewer>(window).First().ChangeView(null, double.Parse(value), null, true); break;
                    case "full": window.ToggleFullScreen(); break;
                    case "shot": await Picture(window, value); break;
                    case "zoom": await Zoom(window, value); break;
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

    static async Task Write(MainWindow window, string text)
    {
        var box = Find<TextBox>(window).Single();
        Must(NameField.IsOpen && box.FocusState != FocusState.Unfocused, "the name can be typed");
        box.Text = text;
        Find<ButtonBase>(window).First(button => button.IsTabStop && button.IsEnabled).Focus(FocusState.Programmatic);
        await Task.Delay(700);
        Must(!NameField.IsOpen && !Find<TextBox>(window).Any(), "typing the name is over");
    }

    static async Task Photo(AppModel model)
    {
        async Task<Windows.Storage.Streams.IRandomAccessStream> Drawn(uint width, uint height, byte alpha)
        {
            var file = new Windows.Storage.Streams.InMemoryRandomAccessStream();
            var png = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, file);
            var pixels = new byte[width * height * 4];
            // Copper on the left and cream on the right, so a picture that isn't cut in the middle shows.
            for (var i = 0; i < pixels.Length; i += 4)
                (pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]) = i / 4 % width < width / 2 ? ((byte)0x3A, (byte)0x58, (byte)0xA4, alpha) : ((byte)0xDC, (byte)0xE8, (byte)0xF5, alpha);
            png.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Straight, width, height, 96, 96, pixels);
            await png.FlushAsync();
            file.Seek(0);
            return file;
        }
        foreach (var (width, height) in ((uint, uint)[])[(40, 700), (1, 1), (900, 300)])
        {
            var photo = await ProfilePhoto.Make(await Drawn(width, height, 255));
            Must(photo is [0xFF, 0xD8, 0xFF, ..] && photo.Length <= ProfilePhoto.Largest && await ProfilePhoto.Read(photo) is { PixelWidth: 256, PixelHeight: 256 }, $"a picture of {width} x {height} becomes a small square");
        }
        var clear = await ProfilePhoto.Make(await Drawn(300, 300, 0));
        Must((await ProfilePhoto.Read(clear!))!.PixelBuffer.ToArray().All(part => part > 250), "see-through becomes white");
        Must(await ProfilePhoto.Make(await Drawn(1, 2000, 255)) == null, "a thread is refused");
        Must(await ProfilePhoto.Make(new MemoryStream("nonsense"u8.ToArray()).AsRandomAccessStream()) == null, "so is what isn't a picture");
        Must(await ProfilePhoto.Read([0xFF, 0xD8, 0xFF, 0]) == null, "and a broken one from the server");
        Must(AccountPage.LettersOf("Alex van der morgan") == "AM" && AccountPage.LettersOf(" sam ") == "S" && AccountPage.LettersOf("  ") == null, "without a picture there are letters");
        await model.Account!.Use(await ProfilePhoto.Make(await Drawn(900, 600, 255)));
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
        // An open menu is in front of the window, not in it.
        return VisualTreeHelper.GetOpenPopupsForXamlRoot(window.Content.XamlRoot).SelectMany(popup => popup.Child is { } child ? Inside(child) : []).Concat(Inside(window.Content));
    }

    static void Must(bool isTrue, string what) { if (!isTrue) throw new InvalidOperationException(what); Log("ok: " + what); }

    /// Really presses keys on this PC while the other computer is in front, and looks at what arrived there.
    static async Task Keys(MainWindow window)
    {
        window.ComeForward();
        await Task.Delay(700);
        EngineTools.DemoHeard();
        var (place, size) = (window.AppWindow.Position, window.AppWindow.Size);
        var (x, y) = ((place.X + size.Width / 2.0) / Native.GetSystemMetrics(0), (place.Y + size.Height / 2.0) / Native.GetSystemMetrics(1));
        await Task.Run(() => EngineTools.DemoPress(x, y));
        await Task.Delay(800);
        var heard = string.Join(", ", EngineTools.DemoHeard());
        Log("heard: " + heard);
        Must(heard.StartsWith("key E2 down held 4, key 2B down held 4, key 2B up held 4, key E2 up held 0, key E3 down held 8, key E3 up held 0"), "Alt+Tab and the Windows key go to the other computer");
        Must(heard.Contains("key E0 down held 2, button 0 down x1 held 2, button 0 up x1 held 2, key E0 up held 0"), "a click there carries the key that is held here");
        Must(heard.EndsWith("scroll 0 -3 held 0"), "the wheel turns the same way there");
        Must(Native.GetForegroundWindow() == window.Handle, "and Windows itself did nothing with them");
    }

    [LibraryImport("user32.dll", EntryPoint = "SendMessageW")] private static partial nint SendMessage(nint window, uint message, nint w, nint l);

    /// Other computers are asked for their wallpapers only while the window is in front. What the engine then does has tests of its own.
    static async Task InFront(MainWindow window, AppModel model)
    {
        async Task Asks(bool wanted, string what)
        {
            for (var i = 0; model.Wallpapers.IsAsking != wanted && i < 50; i++) await Task.Delay(100);
            // And it stays like that.
            await Task.Delay(300);
            Must(model.Wallpapers.IsAsking == wanted, what);
        }
        var isLocked = Native.IsLocked();
        Log($"locked, says Windows: {isLocked?.ToString() ?? "no answer"}");
        window.ComeForward();
        if (isLocked == null)
        {
            await Asks(false, "without an answer, nobody is asked");
            window.Front.Touched();
        }
        await Asks(true, "in front, other computers are asked for their wallpapers");
        ((Microsoft.UI.Windowing.OverlappedPresenter)window.AppWindow.Presenter).Minimize();
        await Asks(false, "minimised, nobody is asked");
        window.ComeForward();
        await Asks(true, "and again when it is back");
        window.AppWindow.Hide();
        await Asks(false, "closed to the icon near the clock, nobody is asked");
        window.ComeForward();
        await Asks(true, "and again when it is opened");
        var other = new Window();
        other.Activate();
        Native.SetForegroundWindow(WinRT.Interop.WindowNative.GetWindowHandle(other));
        await Asks(false, "behind another window, nobody is asked");
        other.Close();
        window.ComeForward();
        await Asks(true, "and again in front of it");
        // What Windows says when this PC is locked and unlocked.
        SendMessage(window.Handle, 0x2B1, 7, 0);
        await Asks(false, "locked, nobody is asked");
        SendMessage(window.Handle, 0x2B1, 8, 0);
        await Asks(true, "and again when it is unlocked");
    }

    /// The parts without a screen of their own.
    /// Windows Hello's answer, when it should take a while, and why this PC can't be opened.
    public static Task<string?>? Owner { get; private set; }
    public static string? HostProblem { get; private set; }

    static async Task Check(AppModel model)
    {
        Must(ClipboardText.Write("one\ntwo", isSecret: false) && ClipboardText.TryRead(out var text) && text == "one\ntwo", "copied text comes back with the same lines");
        Must(ClipboardText.Write("secret", isSecret: true) && ClipboardText.TryRead(out text) && text == null, "text marked as secret is never read");
        var file = Path.Combine(Folder, "settings.json");
        var settings = Settings.Read(file);
        (settings.IdleMinutes, settings.Looks["a"]) = (60, "laptop-pro-sand");
        settings.Save();
        Must(Settings.Read(file) is { IdleMinutes: 60, ShareClipboard: true } again && again.Looks["a"] == "laptop-pro-sand", "settings are kept");
        // A folder is in the way, so nothing can be written.
        Directory.CreateDirectory(file + ".new");
        Must(!settings.TryShareWallpaper(false) && settings.ShareWallpaper && Settings.Read(file).ShareWallpaper, "a switch that can't be saved goes back");
        Must(!settings.TryIdleMinutes(5) && settings.IdleMinutes == 60 && settings.IsSaved, "so does the time");
        settings.TurnClipboardOff();
        Must(!settings.ShareClipboard && !settings.IsSaved && Settings.Read(file) is { ShareClipboard: true, IdleMinutes: 60 }, "the clipboard is off at once, and the app knows that this isn't saved");
        Must(!settings.TryShareClipboard(true) && !settings.ShareClipboard && !settings.IsSaved, "and it isn't turned on without being saved");
        Directory.Delete(file + ".new");
        settings.SaveAgain();
        Must(settings.IsSaved && !Settings.Read(file).ShareClipboard, "the next try saves that the clipboard is off");
        Must(settings.TryShareWallpaper(false) && !settings.ShareWallpaper && !Settings.Read(file).ShareWallpaper, "and one that can stays");
        Must(settings.TryIdleMinutes(5) && Settings.Read(file) is { ShareClipboard: false, IdleMinutes: 5 }, "the time too");
        Must(settings.TryShareClipboard(true) && settings.TryIdleMinutes(60), "and back again");
        Directory.CreateDirectory(file + ".new");
        Must(!settings.TryTurnHostingOn() && !settings.HostEnabled && !Settings.Read(file).HostEnabled, "this PC isn't opened when that can't be saved");
        Directory.Delete(file + ".new");
        Must(settings.TryTurnHostingOn() && Settings.Read(file).HostEnabled, "and is when it can");
        Directory.CreateDirectory(file + ".new");
        using (File.Open(file, FileMode.Open, FileAccess.Read, FileShare.Read))
            Must(!settings.TurnHostingOff() && !settings.HostEnabled && !settings.IsSaved, "when nothing can be written, it is off now, and the app knows that this isn't saved");
        Must(settings.SaveAgain() && settings.IsSaved && Settings.Read(file) is { HostEnabled: false, IdleMinutes: 60, ShareClipboard: true, ShareWallpaper: false }, "where nothing new fits, the settings take the place of the old ones");
        Directory.Delete(file + ".new");
        Must(settings.TryTurnHostingOn(), "on again");
        var whole = File.ReadAllBytes(file);
        for (var count = 0; count < whole.Length; count++)
        {
            File.WriteAllBytes(file, whole[..count]);
            Must(!Settings.Read(file).HostEnabled, $"a half written file opens nothing: {count} bytes");
        }
        File.WriteAllBytes(file, whole);
        Must(Settings.Read(file).HostEnabled, "and a whole one does");
        Directory.CreateDirectory(file + ".new");
        using (File.Open(file, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete))
            Must(settings.TurnHostingOff() && !settings.IsSaved, "an old file that can't be written goes away");
        Must(!File.Exists(file) && !Settings.Read(file).HostEnabled, "so a restart opens nothing");
        Directory.Delete(file + ".new");
        Must(settings.Save() && settings.IsSaved && Settings.Read(file) is { HostEnabled: false, IdleMinutes: 60, ShareWallpaper: false }, "the next try saves all of it");
        foreach (var broken in (string[])["{ broken", "", "null", """{"IdleMinutes":60,"HostEnabled":true,""", """{"IdleMinutes":60,"HostEnabled":true,"Looks":7}""", """{"IdleMinutes":60,"HostEnabled":"true"}"""])
        {
            File.WriteAllText(file, broken);
            Must(Settings.Read(file) is { IdleMinutes: 15, HostEnabled: false }, $"a broken settings file starts over, and this PC can't be opened: {broken}");
        }
        File.WriteAllText(file, """{"HostEnabled":true}""");
        using (File.Open(file, FileMode.Open, FileAccess.Read, FileShare.None)) Must(!Settings.Read(file).HostEnabled, "nor when it can't be read");
        File.Delete(file);
        Must(DeviceLook.Read("laptop-pro")?.Id == "laptop-pro-sand" && DeviceLook.Read("laptop-../x") == null && DeviceLook.Read(null) == null, "only looks that exist are accepted");
        Must(model.Viewer.Devices is [{ Runs: HostSystem.Mac }, .., { IsPaired: false, Runs: null }], "the system of a paired computer is known, and a stranger's isn't");
        Must(DeviceLook.Kinds.All(kind => DeviceLook.Shapes(kind).Length > 0) && DeviceLook.Shapes("desktop")[0].Id == DeviceLook.Fallback.Shape, "the shapes come from the list of the pictures");
        var made = "";
        var recent = new Recent<char, char>(2);
        foreach (var name in "abacab") recent.Get(name, () => { made += name; return name; });
        Must(made == "abcb", "only the last few large pictures are kept");
        var (wallpapers, id) = (model.Wallpapers, model.Viewer.Devices[0].Id);
        Must(wallpapers.HasSwitches && wallpapers.IsOn && wallpapers.IsOnFor(id), "real wallpapers are on from the start");
        wallpapers.Set(id, false);
        Must(!wallpapers.IsOnFor(id) && wallpapers.IsOnFor(model.Viewer.Devices[1].Id) && wallpapers.IsOn, "one computer can be without");
        wallpapers.Set(id, true);
        wallpapers.Set(false);
        Must(!wallpapers.IsOn && wallpapers.IsOnFor(id), "or all, and each keeps its own switch");
        wallpapers.Set(true);
        var was = LoginItem.IsOn;
        LoginItem.Set(true);
        Must(LoginItem.IsOn, "it starts with Windows");
        LoginItem.Set(false);
        Must(!LoginItem.IsOn, "and stops doing so");
        if (was) LoginItem.Set(true);
        var host = model.Host;
        Must(host.State.Devices.Length == 0, "the demo can't be opened");
        var (hadChosen, answer) = (host.IsChosen, new TaskCompletionSource<string?>());
        await host.SetOn(false);
        Owner = answer.Task;
        var slow = host.SetOn(true);
        await host.SetOn(false);
        answer.SetResult(null);
        await slow;
        Must(!host.IsChosen && !host.IsOn, "turned off while Windows Hello was asking, it stays off");
        (Owner, HostProblem) = (null, "Couldn't start");
        await host.SetOn(true);
        Must(host.IsChosen && !host.IsOn && host.State.Problem != null, "what doesn't start shows as chosen, and isn't called open");
        await host.SetOn(false);
        Must(!host.IsChosen && host.State.Problem == null, "and can be turned off");
        HostProblem = null;
        if (hadChosen) await host.SetOn(true);
        DeviceLook[] looks = [.. DeviceLook.Kinds.SelectMany(kind => DeviceLook.Shapes(kind).SelectMany(shape => DeviceLook.Finishes.Select(finish => new DeviceLook(kind, shape.Id, finish.Id))))];
        string Named(string name) => Path.Combine(AppContext.BaseDirectory, "Devices", name + ".webp");
        Must(looks.Length == 36 * 5 && looks.All(look => File.Exists(Named("s-" + look.Id)) && Enumerable.Range(0, DeviceArt.Frames).All(i => File.Exists(Named($"{look.Id}-{i:00}")))), "every picture is there");
        // The shapes from before there were 36.
        string[] old = ["desktop-studio", "desktop-frame", "desktop-wide", "desktop-round", "desktop-duo", "laptop-classic", "laptop-slim", "laptop-pro", "laptop-power", "laptop-fold", "tower-classic", "tower-cube", "tower-glass", "tower-slim", "tower-mini"];
        Must(old.All(shape => DeviceLook.Finishes.All(finish => DeviceLook.Read($"{shape}-{finish.Id}")?.Id == $"{shape}-{finish.Id}")), "a look that was chosen before is still the same one");
        await Task.Run(() =>
        {
            foreach (var look in looks.Where(one => one.Finish == "sand"))
                Must(EngineTools.ReadWebp(Named($"{look.Id}-07"), [], null, []) is { Width: 800, Height: 640 } && EngineTools.ReadWebp(Named($"{look.Id}-00"), [], null, []) is { Width: 1350, Height: 1080 }, $"{look.Hint} can be read");
        });
        var tent = new DeviceLook("laptop", "tent", "sand");
        Must(DeviceArt.HasScreens && DeviceArt.Shadow(tent, 0) > DeviceArt.Shadow(tent, 15), "their screens are black, and the shadow moves along with the turn");
        Must(LicenceText.Read(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "Licences.txt"))).Count(piece => piece.Kind == LicenceText.Kind.Name) > 20, "the licences are there");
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
        await Save(name, size, Copy(place.X, place.Y, size.Width, size.Height));
    }

    /// The way into the screen of the open computer, held at five places. A picture takes longer than the whole movement. Its end is
    /// what the app itself calculated and moved to, and its start is no movement at all. All four numbers move on the same curve,
    /// so the real movement goes through each of these places.
    static async Task Zoom(MainWindow window, string name)
    {
        var home = Find<Home>(window).Single();
        var camera = (CompositeTransform)home.Children[0].RenderTransform;
        // The other computer's picture lies over it by now.
        var session = Find<SessionView>(window).Single();
        var (scale, x, y) = (camera.ScaleX, camera.TranslateX, camera.TranslateY);
        Must(scale > 1.2 && Math.Abs(camera.CenterX + x - home.ActualWidth / 2) < 1 && Math.Abs(camera.CenterY + y - home.ActualHeight / 2) < 1, "the app went into the middle of the screen");
        session.Visibility = Visibility.Collapsed;
        foreach (var percent in (int[])[0, 25, 50, 75, 100])
        {
            var far = percent / 100.0;
            var held = 1 + (scale - 1) * far;
            foreach (var (path, value) in ((string, double)[])[("ScaleX", held), ("ScaleY", held), ("TranslateX", x * far), ("TranslateY", y * far)])
                Motion.To(camera, path, value, Motion.Dive, still: true);
            await Picture(window, $"{name}-{percent:000}");
            Must(Math.Abs(camera.ScaleX - held) < 0.001 && Math.Abs(camera.TranslateY - y * far) < 0.1, $"held at {percent} percent");
        }
        session.Visibility = Visibility.Visible;
    }

    static async Task Save(string name, Windows.Graphics.SizeInt32 size, byte[] pixels)
    {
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
