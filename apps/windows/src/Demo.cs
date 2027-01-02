#if DEMO
using System.Diagnostics;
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

/// Pretend computers, to see and test every screen on one PC: `--demo`, with `--pin` as if Windows Hello was dismissed, `--no-hello` as if it was never set up, `--time-to-type 6` for the seconds there are to type a new PIN, `--look light`,
/// `--account code`, `--own made` for how "Start your own" and "Take off" end, `--then closed` for how the first one ends with new keys, `--way apple`, `--report ask` for the weekly report, `--first` for the pages of the first start, `--alone` without any other computer, and `--steps "press:Open open keys type:246810 shot:name"` with the pictures in `--shots`. Not in the released app.
static partial class Demo
{
    static readonly string[] arguments = Arguments();
    /// Windows starts an updated app without options. So it leaves them for the next one, which then does the steps of `--after`.
    public static void Keep(Windows.Storage.ApplicationDataContainer notes) => notes.Values["demo"] = string.Join('\n', arguments);
    static string[] Arguments()
    {
        var own = Environment.GetCommandLineArgs();
        if (own.Length > 1 || !Native.IsPackaged || Windows.Storage.ApplicationData.Current.LocalSettings.Values["demo"] is not string kept) return own;
        Windows.Storage.ApplicationData.Current.LocalSettings.Values.Remove("demo");
        var before = kept.Split('\n');
        before[Array.IndexOf(before, "--steps") + 1] = before[Array.IndexOf(before, "--after") + 1];
        return before;
    }
    /// The variable is for the installer's test, because nobody can tell the installer what to start Tiptop with.
    public static bool IsOn => Has("--demo") || Environment.GetEnvironmentVariable("TIPTOP_DEMO") == "1";
    /// Two devices were paired with this PC by hand. The second has a long name.
    public static bool HasPaired => Environment.GetCommandLineArgs().Contains("--paired");
    /// As if the key was gone after Windows Hello was set up again: this PC may be opened, one of the account's devices is saved, and the account is missing.
    public static bool IsHeld => Option("--account") == "held";
    /// As if this PC had a new key since it was added to the account: it may be opened, and none of the account's devices can.
    public static bool IsLeftOut => Option("--account") == "leftout";
    public static bool Has(string name) => arguments.Contains(name);
    public static string? Option(string name) => Array.IndexOf(arguments, name) is >= 0 and var i && i + 1 < arguments.Length ? arguments[i + 1] : null;
    static string Folder => Option("--shots") ?? Path.GetTempPath();

    static bool wasMade;
    /// `--account` is for the start. An account that goes on after that begins signed out, as the real one.
    public static bool IsFirst() { var isFirst = !wasMade; wasMade = true; return isFirst; }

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
        // `--own`: the server lets a new device start an account of its own.
        outside = outside with { CanStartOwn = Has("--own") };
        return scene switch
        {
            "waiting" => outside with { Phase = new AccountPhase.Waiting(null) },
            "code" => outside with { Phase = new AccountPhase.Waiting("482913") },
            "request" => active with { Request = new("1", "android", null, null) },
            "approve" => active with { Request = new("1", "android", "Pixel", "482913") },
            "adding" => active with { Request = new("1", "android", "Pixel", "482913"), IsAdding = true },
            "agreed" => outside with { Phase = new AccountPhase.Waiting("482913"), HasAgreed = true },
            "unsure" => outside with { Phase = new AccountPhase.Waiting(null), RequestEnded = true, MayBeListed = true },
            "ended" => outside with { Phase = new AccountPhase.Waiting(null), RequestEnded = true },
            "only" => outside with { Phase = new AccountPhase.Waiting(null), RequestEnded = true, EndReason = new AccountProblem.NeedsRecoveryCode() },
            "wrongcode" => outside with { Phase = new AccountPhase.Waiting(null), Problem = new AccountProblem.WrongRecoveryCode() },
            "recovery" => active with { RecoveryCode = ["K7Q2M", "9XTRA", "4HWPD", "ZC81N", "VB36E"] },
            "unsaved" => active with { IsRecoveryCodeUnsaved = true },
            "lost" or "leftout" => outside with { Problem = new AccountProblem.NotOnAccount() },
            "offline" => active with { IsConnected = false, LastChecked = ago(26) },
            "devices" => active,
            "working" => outside with { Phase = new AccountPhase.Working() },
            "failed" => outside with { Problem = new AccountProblem.SignInFailed() },
            _ => outside,
        };
    }

    // MARK: The weekly report

    static string Reports => Path.Combine(Path.GetTempPath(), "Tiptop demo, report");

    /// `ask`: the question is there at once. `third`: two computers were opened before. `on`: nothing was sent yet. `sent`: that one went out. Anything else: it is off. Nothing ever leaves the demo.
    public static WeeklyReport? Report(MainWindow window)
    {
        if (Option("--report") is not { } scene) return null;
        if (Directory.Exists(Reports)) Directory.Delete(Reports, recursive: true);
        Directory.CreateDirectory(Reports);
        var memory = Path.Combine(Reports, "report.json");
        if (scene is "ask" or "third") File.WriteAllText(memory, $$"""{"Opened":{{(scene == "ask" ? 3 : 2)}}}""");
        var report = OwnReport.Make(window, memory, Path.Combine(Reports, "Report"), () => WeeklyNote.Version.Newest, null);
        if (scene == "ask") report.Ask();
        if (scene == "on") report.Set(true);
        if (scene == "sent")
            report.PretendSent(0, new()
            {
                Opened = 12, Worked = 9, Failed = new NoteCount().Failed.Add(WeeklyNote.Reason.NoAnswer, 2).Add(WeeklyNote.Reason.Line, 1), Pictures = new NoteCount().Pictures.Add(WeeklyNote.Picture.To2, 9),
                Seconds = 85 * 60, Days = [0, 1, 3, 4], Home = 8, Internet = 1, Computers = [WeeklyNote.System.Mac], Used = [WeeklyNote.Use.Clipboard, WeeklyNote.Use.Zoom],
            });
        return report;
    }

    /// What is kept after an answer. `page`: what the link opens.
    static void Answered(WeeklyReport report, string value)
    {
        var isKept = Directory.Exists(Path.Combine(Reports, "Report"));
        if (value == "page") Must(Web.Asked == "https://tiptop-remote.com/privacy#better", "the link opens the part of our page about this");
        else if (value == "yes") Must(report.IsOn && !report.IsAsking && isKept, "after a yes it counts");
        else Must(!report.IsOn && !report.IsAsking && !report.IsDue && !isKept && File.ReadAllText(Path.Combine(Reports, "report.json")) == "{\"WasAsked\":true}", "after a no there is nothing but that it was asked");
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
        // What is thrown in a callback of Windows ends the app before anybody hears of it.
        AppDomain.CurrentDomain.FirstChanceException += (_, e) =>
        {
            if (e.Exception is COMException or ArgumentException or InvalidOperationException or NullReferenceException) try { Log($"thrown: {e.Exception}\n{Environment.StackTrace}"); } catch (IOException) { }
        };
        try
        {
            await Task.Delay(1500);
            foreach (var step in steps.Split(' ', StringSplitOptions.RemoveEmptyEntries))
            {
                File.WriteAllText(Path.Combine(Folder, "step.txt"), step);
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
                        for (var i = 0; model.Viewer.Session is not { HasPicture: true }; i++)
                        {
                            if (i > 200) throw new TimeoutException($"No picture. {model.Viewer.Problem?.Spoken}");
                            await Task.Delay(100);
                        }
                        await Task.Delay(2500);
                        Log($"{model.Viewer.Session.Name}: {model.Viewer.Session.Size}{(model.Viewer.Session.IsSlow ? ", slow" : "")}");
                        break;
                    // Every answer comes that many milliseconds later. The bar says so after three looks, a second apart.
                    case "late":
                        model.Viewer.Session!.Late = double.Parse(value);
                        await Task.Delay(5000);
                        Must(model.Viewer.Session is { IsSlow: true }, "a slow connection is noticed");
                        break;
                    // Until these words are on the screen, or are gone from it.
                    case "says": await Until(model.Viewer, () => Says(window, value), $"It never said “{value}”"); await Task.Delay(500); break;
                    case "silent": Must(!Says(window, value), $"it doesn't say “{value}”"); break;
                    // What the account says now is another scene.
                    case "scene": model.Account!.PretendTo(Account(value)); await Task.Delay(900); break;
                    case "enter": Find<TextBox>(window).Single().Text = value; break;
                    case "kept": Must(Find<TextBox>(window).Single() is { FocusState: not FocusState.Unfocused } box && box.Text == value, "what was typed is still there, and so is the keyboard"); break;
                    case "held": await Held(window, model); break;
                    case "overopen": await OverOpen(window, model); break;
                    case "covered": await Covered(window, model); break;
                    case "coveredcard": await CoveredByCard(window, model); break;
                    // Presses it with the keyboard. It goes off, and the keyboard mustn't end on another button.
                    case "pressonce":
                        window.ComeForward();
                        await Task.Delay(700);
                        window.UsesKeyboard = true;
                        Find<Button>(window).Single(button => NameOf(button) == value).Focus(FocusState.Keyboard);
                        await Key(window, Windows.System.VirtualKey.Enter);
                        Must(Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(window.Content.XamlRoot) is StepPage && model.Viewer.Opening == null, "the keyboard stays on the page, on none of its buttons, and nothing behind it was pressed");
                        break;
                    // The keyboard is on this button already. Return presses it, and like every opening that asks first.
                    case "return":
                        var holder = Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(window.Content.XamlRoot);
                        Must(holder is Button here && NameOf(here) == value, $"the keyboard is on “{value}” ({(holder is ButtonBase other ? NameOf(other) : holder?.GetType().Name)})");
                        window.ComeForward();
                        await Task.Delay(700);
                        await Key(window, Windows.System.VirtualKey.Enter);
                        await Until(model.Viewer, () => model.Viewer.Stage == OpeningStep.Hello, "It never asked");
                        Must(model.Viewer.Opening != null && model.Viewer.Session == null, "Return asks for Windows Hello, and nothing is open yet");
                        break;
                    case "off": Must(Find<ButtonBase>(window).Any(button => NameOf(button) == value && !button.IsEnabled), $"“{value}” is off"); break;
                    case "browser": model.Account!.PretendBrowser(value); break;
                    case "turnon": await TurnOn(window, model, value); break;
                    // From now on, computers take that many milliseconds to answer.
                    case "slow": model.Viewer.Slow = int.Parse(value); break;
                    case "check": await Check(model); break;
                    case "send": await Send(model); break;
                    case "copy": EngineTools.DemoCopy([Sample("Notes from there.txt", 3)]); await Task.Delay(700); break;
                    case "saved": await Saved("Notes from there.txt", 3, Inbox); break;
                    case "forget": EngineTools.DemoForget(); break;
                    // The PC, once it is paired, with a wallpaper and a dark bar.
                    case "darkbar":
                        var pc = model.Viewer.Devices.Single(device => device.Runs == HostSystem.Windows);
                        string? Bar() => model.Wallpapers.On(pc.Id, pc.Runs)?.Bar;
                        model.Wallpapers.Pretend(pc.Id, hasLightBar: true);
                        Must(Bar() == "windows", "a PC with a light bar gets the light one");
                        model.Wallpapers.Pretend(pc.Id, hasLightBar: false);
                        Must(Bar() == "windows-dark", "and one with a dark bar the dark one");
                        break;
                    case "keys": await Keys(window); break;
                    case "controls": await Controls(window, model); break;
                    case "leaves": await Leaves(window, model, value); break;
                    case "closer": await Closer(window, model, value); break;
                    case "tips": await Tips(window, model); break;
                    case "round": await Round(window, model, value); break;
                    case "desk": Desk(value); break;
                    case "displays": await Displays(window, model, value); break;
                    case "pill": await Pill(window, model, value); break;
                    case "pan": await Pan(window); break;
                    case "shortcuts": await Shortcuts(window, model, value); break;
                    // Held until the list shows. It stays held.
                    case "holds": window.ComeForward(); await Task.Delay(700); await Strike(window, Own(true)); Must(Find<ShortcutRow>(window).Any(), "the list shows"); break;
                    // One of ours, and what it lights stays lit until `letgo`.
                    case "lights": ShortcutRow.StaysLit = true; var code = value[0] switch { 'D' => (byte)0x20, 'G' => (byte)0x22, _ => (byte)0x03 }; await Strike(window, ((byte)value[0], code, true), ((byte)value[0], code, false)); break;
                    case "letgo": await Strike(window, Own(false)); Must(!Find<ShortcutRow>(window).Any(), "and goes"); ShortcutRow.StaysLit = false; break;
                    case "dimmed": await Dimmed(window, model, value); break;
                    case "pushes": await Pushes(window); break;
                    case "picks": await Picks(window, model, int.Parse(value)); break;
                    case "fingers": await Hands(window, model, value); break;
                    case "shortcut": window.ComeForward(); await Task.Delay(700); await Shortcut(window); break;
                    case "moving": await Moving(window, model, isSending: value != "here", isLong: value == "long"); break;
                    case "say": model.Viewer.Session!.Files.Say("That can’t be sent."); await Task.Delay(300); break;
                    // Under a name that the picture then shows.
                    case "report": EngineTools.DemoCopy([.. Enumerable.Range(1, int.Parse(value)).Select(i => Sample(i == 1 ? "Report.pdf" : $"Picture {i}.png", 3))]); await Task.Delay(700); break;
                    case "answered": Answered(model.Viewer.Report!, value); break;
                    case "comes": window.ComeForward(); await Task.Delay(700); break;
                    case "front": await InFront(window, model); break;
                    case "notify": await Notify(window, model, value); break;
                    // As if somebody had clicked a notification.
                    case "clicked": model.Notices!.Clicked(); break;
                    case "windowspage": Must(SystemNotices.Asked == "ms-settings:notifications", "the button opens Windows' page about notifications"); break;
                    case "waiting":
                        // Asked twice, Windows may fail the second time.
                        var isWaiting = Updates.IsWaiting;
                        for (var i = 0; !isWaiting && i < 120; i++) { await Task.Delay(1000); isWaiting = Updates.IsWaiting; }
                        Must(isWaiting && model.Viewer.Session != null, "a new version waits while a computer is open");
                        await Task.Delay(15000);
                        Must(model.Viewer.Session != null, "and goes on waiting");
                        break;
                    case "close": window.AppWindow.Hide(); break;
                    case "updated":
                        var number = Windows.ApplicationModel.Package.Current.Id.Version;
                        Must($"{number.Major}.0.0.0" == value && !Updates.IsWaiting, $"it came back as version {number.Major}");
                        Must(!Native.IsWindowVisible(window.Handle), "and its window stayed closed");
                        window.ComeForward();
                        await Task.Delay(700);
                        Must(Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(window.Content.XamlRoot) is not Control { FocusState: FocusState.Keyboard }, "no ring before somebody uses the keyboard");
                        break;
                    case "never": throw new InvalidOperationException("It should have restarted before this");
                    case "starts": Must(LoginItem.Packaged?.ToString() == value, $"starting with Windows: {value} ({LoginItem.Packaged?.ToString() ?? "no answer"})"); break;
                    case "pressed": await Pressed(window, model, isRemoved: value == "removed"); break;
                    case "names": await Names(window, model); break;
                    case "cancelled": await Cancelled(window, model); break;
                    case "large": await Large(window, value); break;
                    // The new computer as it is announced, and as it calls itself when it answers. Nothing: as it really does.
                    case "picked": Announce(model.Viewer, value); break;
                    case "called": model.Viewer.Called = value == "" ? null : value; break;
                    // Several new ones as well, so that the list has more than fits. "away": one of them isn't there any more.
                    case "around": Crowd(model.Viewer, int.Parse(value)); break;
                    case "away": ((NearbyEvents)model.Viewer).Found([.. model.Viewer.Devices.Where(device => device.Address != null && device.Name != value).Select(Near)]); break;
                    case "over": await Over(window, value); break;
                    case "listed": await Listed(window, model); break;
                    case "small":
                        var scale = Native.GetDpiForWindow(window.Handle) / 96.0;
                        window.AppWindow.Resize(new((int)(820 * scale), (int)(600 * scale)));
                        break;
                    case "scroll": Find<ScrollViewer>(window).First().ChangeView(null, double.Parse(value), null, true); break;
                    case "helps": Helps(window); break;
                    case "narrow": await Narrow(window, value); break;
                    // As with the Tab key, so that the ring shows.
                    case "focus":
                        window.UsesKeyboard = true;
                        Find<Button>(window).First(button => button.IsTabStop && NameOf(button) == value).Focus(FocusState.Keyboard);
                        await Task.Delay(300);
                        break;
                    // What the Tab key would leave from, with its ring.
                    case "marked": Must(Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(window.Content.XamlRoot) is ButtonBase marked && NameOf(marked) == value && marked.FocusState != FocusState.Pointer, $"the keyboard is on “{value}”"); break;
                    // Whether an update may restart the app now.
                    case "busy": Must(model.IsBusy == (value == "yes"), value == "yes" ? "no update restarts the app now" : "an update may restart the app"); break;
                    // Only what is inside the window, in this size, as the Store wants it.
                    case "store":
                        // Square corners, and no line around it.
                        var (square, none) = (1, unchecked((int)0xFFFFFFFE));
                        DwmSetWindowAttribute(window.Handle, 33, ref square, 4);
                        DwmSetWindowAttribute(window.Handle, 34, ref none, 4);
                        window.AppWindow.Move(new(60, 40));
                        // One more in height, for Windows' own line at the top. It also adds the bar, which is ours here.
                        window.AppWindow.ResizeClient(new(1440, 901));
                        window.AppWindow.ResizeClient(new(1440, 901 - (window.AppWindow.ClientSize.Height - 901)));
                        window.ComeForward();
                        // The names were typed with real keys.
                        window.UsesKeyboard = false;
                        (Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(window.Content.XamlRoot) as Control)?.Focus(FocusState.Pointer);
                        await Task.Delay(1500);
                        Must(window.AppWindow.ClientSize is { Width: 1440, Height: 901 }, "the window has the size for the Store");
                        var corner = new Corner();
                        ClientToScreen(window.Handle, ref corner);
                        await Save(value, new(1440, 900), Copy(corner.X, corner.Y + 1, 1440, 900));
                        break;
                    case "escape":
                        window.ComeForward();
                        await Task.Delay(700);
                        await Key(window, Windows.System.VirtualKey.Escape);
                        await Task.Delay(700);
                        break;
                    case "full": window.ToggleFullScreen(); break;
                    case "shot": await Picture(window, value); break;
                    case "apart": Apart(window); break;
                    case "zoom": await Zoom(window, value); break;
                    default: throw new ArgumentException(step);
                }
            }
            Log("done");
            Environment.Exit(0);
        }
        catch (Exception error) { Fail(error); }
    }

    public static void Note(string text) => Log(text);
    static void Log(string text) => File.AppendAllText(Path.Combine(Folder, "log.txt"), text + "\n");

    public static void Fail(Exception error)
    {
        Log("FAILED " + error);
        Environment.Exit(1);
    }

    /// As a screen reader would, so this also shows that every button has a name.
    /// Presses real keys on this PC, while the demo's window is in front.
    static async Task Strike(MainWindow window, params (byte Key, byte Code, bool Down)[] keys)
    {
        foreach (var (key, code, down) in keys)
        {
            MustBeInFront(window.Handle);
            // The right Alt and the right Ctrl are the left ones with a mark, and the Windows key has it too.
            keybd_event(key, code, (down ? 0u : 2u) | (key is 0xA3 or 0xA5 or 0x5B ? 1u : 0), 0);
            await Task.Delay(40);
        }
        await Task.Delay(700);
    }

    /// What the other computer was told since the last look, except where the mouse went.
    static string Heard() { var heard = string.Join(", ", EngineTools.DemoHeard()); Log("heard: " + heard); return heard; }

    /// The real mouse, at a place in the window. 0x8001: only there. What else it does comes after that.
    static async Task Mouse(MainWindow window, double x, double y, params (uint What, int Data)[] does)
    {
        var scale = window.Content.XamlRoot.RasterizationScale;
        var corner = new Corner();
        ClientToScreen(window.Handle, ref corner);
        foreach (var (what, data) in (IEnumerable<(uint, int)>)[(0x8001, 0), .. does])
        {
            MustBeInFront(window.Handle);
            // Rounded up, or it may end one before the place.
            mouse_event(what | 0x8001, (int)Math.Ceiling((corner.X + x * scale) * 65535 / (Native.GetSystemMetrics(0) - 1)), (int)Math.Ceiling((corner.Y + y * scale) * 65535 / (Native.GetSystemMetrics(1) - 1)), unchecked((uint)data), 0);
            await Task.Delay(150);
        }
    }

    static async Task Click(MainWindow window, double x, double y) { await Mouse(window, x, y, (0x2, 0), (0x4, 0)); await Task.Delay(700); }

    /// Real fingers, as far as Windows can tell. Each is where it is at which second: down at the first, along a straight way to the next, and up after
    /// the last.
    static async Task Touch(MainWindow window, params (double At, double X, double Y)[][] fingers)
    {
        const uint down = 0x10006, on = 0x20006, up = 0x40000;
        if (!hasFingers) { hasFingers = InitializeTouchInjection(4, 3); if (!hasFingers) throw new InvalidOperationException($"No fingers: {Marshal.GetLastPInvokeError()}"); }
        var scale = window.Content.XamlRoot.RasterizationScale;
        var corner = new Corner();
        ClientToScreen(window.Handle, ref corner);
        var handle = window.Handle;
        // On a thread of its own, as a real finger: when the app is busy it must not stay down longer.
        var took = await Task.Run(async () =>
        {
            var isDown = new bool[fingers.Length];
            var isUp = new bool[fingers.Length];
            var clock = System.Diagnostics.Stopwatch.StartNew();
            while (isUp.Contains(false))
            {
                MustBeInFront(handle);
                var now = clock.Elapsed.TotalSeconds;
                var told = new List<Contact>();
                for (var i = 0; i < fingers.Length; i++)
                {
                    var way = fingers[i];
                    if (isUp[i] || now < way[0].At) continue;
                    var to = Array.FindIndex(way, place => place.At > now);
                    // Not up before it was seen at its last place.
                    var isOver = to < 0 && isDown[i];
                    if (!isDown[i]) to = 0; else if (to < 0) to = way.Length - 1;
                    var (a, b) = (way[Math.Max(to - 1, 0)], way[to]);
                    var part = b.At > a.At ? Math.Clamp((now - a.At) / (b.At - a.At), 0, 1) : 1;
                    var contact = new Contact { Type = 2, Id = (uint)i, Flags = !isDown[i] ? down : isOver ? up : on, X = corner.X + (int)Math.Round((a.X + (b.X - a.X) * part) * scale), Y = corner.Y + (int)Math.Round((a.Y + (b.Y - a.Y) * part) * scale) };
                    if (isOver && !rested.Remove(i)) { contact.Flags = on; rested.Add(i); isOver = false; }
                    (isDown[i], isUp[i]) = (true, isOver);
                    told.Add(contact);
                }
                if (told.Count > 0 && !InjectTouchInput((uint)told.Count, [.. told])) throw new InvalidOperationException($"Windows takes no fingers: {Marshal.GetLastPInvokeError()}");
                await Task.Delay(10);
            }
            return clock.Elapsed.TotalSeconds;
        });
        Log($"fingers: {took:0.00}");
        await Task.Delay(100);
    }
    static bool hasFingers;
    static readonly HashSet<int> rested = [];
    /// Windows' POINTER_TOUCH_INFO. What isn't named stays empty.
    [StructLayout(LayoutKind.Explicit, Size = 144)]
    struct Contact
    {
        [FieldOffset(0)] public uint Type;
        [FieldOffset(4)] public uint Id;
        [FieldOffset(12)] public uint Flags;
        [FieldOffset(32)] public int X;
        [FieldOffset(36)] public int Y;
    }
    [LibraryImport("user32.dll", SetLastError = true)] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool InitializeTouchInjection(uint most, uint shows);
    [LibraryImport("user32.dll", SetLastError = true)] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool InjectTouchInput(uint count, [In] Contact[] contacts);

    /// The key for shortcuts, on the keyboards of GitHub's machines.
    static (byte, byte, bool) Own(bool down) => (0xA5, 0x38, down);

    /// The key for shortcuts with real keys: quick, slow, over Controls, with others, and on a German keyboard.
    static async Task Shortcuts(MainWindow window, AppModel model, string look)
    {
        var view = Find<SessionView>(window).Single();
        var (wide, high) = (view.ActualWidth, view.ActualHeight);
        bool Shows() => Find<ShortcutRow>(window).Any();
        bool IsOpen() => Find<SessionControls>(window).Any();
        bool Nothing() => Heard().Replace("release all", "").Trim(',', ' ') == "";
        (byte, byte, bool)[] Tap(char letter, byte code) => [((byte)letter, code, true), ((byte)letter, code, false)];

        window.ComeForward();
        await Mouse(window, wide / 2, high - 40);
        await Task.Delay(700);
        Heard();
        await Strike(window, Own(true), Own(false));
        Must(Heard() == "key E6 down held 4, key E6 up held 0" && !Shows(), "alone and short it goes there");
        await Strike(window, [Own(true), .. Tap('F', 0x21), Own(false)]);
        await Task.Delay(900);
        Must(window.IsFull && !Shows() && Nothing(), "with F it is full screen, at once, and nothing goes there");
        await Strike(window, [Own(true), .. Tap('F', 0x21), .. Tap('D', 0x20), Own(false)]);
        await Task.Delay(900);
        Must(!window.IsFull && Nothing(), "and back. D has nothing to do, and isn't typed there either");
        await Strike(window, [Own(true), .. Tap('A', 0x1E), Own(false)]);
        Must(Heard() == "key E6 down held 4, key 04 down held 4, key 04 up held 4, key E6 up held 0", "with another letter it goes there, in the right order");
        await Strike(window, Own(true));
        Must(Shows() && Nothing(), "held for half a second it shows the list");
        Must(Find<ButtonBase>(Find<ShortcutRow>(window).Single()).Select(NameOf).SequenceEqual(["S, Send files", "G, Get files", "F, Full screen", "C, Controls", "L, Leave"]), "with one display there is nothing about displays in it");
        await Picture(window, "shortcuts-" + look);
        await Strike(window, [.. Tap('A', 0x1E), .. Tap('D', 0x20)]);
        Must(Shows() && Nothing(), "other keys do nothing, and it stays");
        await Strike(window, Tap('C', 0x2E));
        Must(!Shows() && IsOpen() && Nothing(), "C opens Controls instead");
        await Task.Delay(700);
        Must(!Shows(), "and the list doesn't come again while the key is held");
        await Strike(window, Own(false));
        Must(IsOpen() && Nothing(), "letting go changes nothing");
        await Strike(window, Own(true));
        Must(Shows() && !IsOpen(), "over Controls the list takes its place");
        await Strike(window, Own(false));
        Must(!Shows() && !IsOpen() && Nothing(), "letting go closes it");
        await Strike(window, Tap('A', 0x1E));
        Must(Heard() == "key 04 down held 0, key 04 up held 0", "and the keys go there again");

        await Strike(window, Own(true));
        await Click(window, 60, high / 2);
        Must(!Shows() && Nothing(), "a press beside it closes it, and doesn't go there");
        await Strike(window, Own(false));
        await Strike(window, Own(true));
        var line = Find<TextBlock>(window).Single(text => text.Text == "Full screen" && Ui.IsInside(text, Find<ShortcutRow>(window).Single()));
        var at = line.TransformToVisual(window.Content).TransformPoint(new(10, 5));
        await Click(window, at.X, at.Y);
        await Task.Delay(900);
        Must(window.IsFull && !Shows() && Nothing(), "a press on a tile does what it says");
        await Strike(window, [.. Tap('F', 0x21), Own(false)]);
        await Task.Delay(900);
        Must(!window.IsFull && Nothing(), "and its key works on while ours is held");

        // What was chosen still lights and fades. No key slips through before our key is up, and every key after that goes there at once.
        await Strike(window, Own(true));
        await Strike(window, [.. Tap('G', 0x22), .. Tap('A', 0x1E), Own(false)]);
        Must(!Shows() && Nothing(), "while it goes and our key is held, others do nothing");
        await Strike(window, Own(true));
        await Strike(window, [.. Tap('G', 0x22), Own(false), .. Tap('A', 0x1E)]);
        Must(!Shows() && Heard().Replace("release all, ", "").EndsWith("key 04 down held 0, key 04 up held 0"), "once it is up the next key goes there, also while the list still fades");
        await Strike(window, Own(true));
        await Mouse(window, wide / 2, high - 60, (0x8, 0), (0x10, 0));
        await Task.Delay(700);
        Must(Shows() && Nothing(), "another button of the mouse does nothing on it");
        await Strike(window, Own(false));

        // Quicker than `Strike`, or the list would be there.
        await Mouse(window, wide / 2, high - 40);
        Heard();
        keybd_event(0xA5, 0x38, 1, 0);
        await Mouse(window, wide / 2, high - 40, (0x2, 0), (0x4, 0));
        keybd_event(0xA5, 0x38, 3, 0);
        await Task.Delay(500);
        Must(Heard() == "key E6 down held 4, button 0 down x1 held 4, button 0 up x1 held 4, key E6 up held 0" && !Shows(), "a click with it is one with it");

        await Strike(window, Own(true));
        window.Confirm("One question", "", "Yes", () => { });
        await Task.Delay(700);
        Must(!Shows(), "a question comes in front of the list");
        await Strike(window, Own(false));
        await Strike(window, Own(true));
        Must(!Shows(), "and there it is a usual key");
        await Strike(window, Own(false));
        Press(window, "Cancel");
        await Task.Delay(900);
        Must(Nothing(), "nothing of that goes there");

        Must(LoadKeyboardLayout("00000401", 0x101) != 0, "an Arabic keyboard");
        await Task.Delay(500);
        Must(EngineTools.ShortcutKeyWithoutChoice(window.Handle) == OwnKey.RightAlt, "only writes a currency with the right Alt, so that stays ours");
        await Strike(window, [Own(true), .. Tap('C', 0x2E), Own(false)]);
        Must(IsOpen() && Nothing(), "and the C is where it is printed");
        await Strike(window, (0x1B, 0x01, true), (0x1B, 0x01, false));
        LoadKeyboardLayout("00000409", 0x101);
        await Task.Delay(500);
        await Strike(window, [Own(true), .. Tap('C', 0x2E), Own(false)]);
        Must(IsOpen() && Nothing(), "back on the English one it is the same key");
        await Strike(window, (0x1B, 0x01, true), (0x1B, 0x01, false));
        Must(LoadKeyboardLayout("00000407", 0x101) != 0, "a German keyboard");
        await Task.Delay(500);
        Must(EngineTools.ShortcutKeyWithoutChoice(window.Handle) == OwnKey.RightControl, "writes with the right Alt, so it is the right Ctrl");
        await Strike(window, [Own(true), .. Tap('C', 0x2E), Own(false)]);
        Must(!IsOpen() && Heard() == "key E6 down held 4, key 06 down held 4, key 06 up held 4, key E6 up held 0", "right Alt types there");
        await Strike(window, [(0xA3, 0x1D, true), .. Tap('C', 0x2E), (0xA3, 0x1D, false)]);
        Must(IsOpen() && Nothing(), "and right Ctrl is ours");
        await Strike(window, (0x1B, 0x01, true), (0x1B, 0x01, false));
        LoadKeyboardLayout("00000409", 0x101);
        await Task.Delay(500);
        await Strike(window, [Own(true), .. Tap('L', 0x26), Own(false)]);
        await Task.Delay(1500);
        Must(model.Viewer.Session == null, "L leaves");
    }

    /// In full screen there is no bar, also after the list, until the mouse pushes against the top edge.
    static async Task Pushes(MainWindow window)
    {
        var view = Find<SessionView>(window).Single();
        bool HasBar() => Find<ButtonBase>(window).Any(button => NameOf(button) == "Leave");
        await Mouse(window, view.ActualWidth / 2, view.ActualHeight / 2);
        await Task.Delay(300);
        Must(window.IsFull && !HasBar(), "in full screen there is no bar");
        await Mouse(window, view.ActualWidth / 2, 0);
        await Task.Delay(300);
        Must(HasBar(), "and the top edge brings it");
    }

    /// A tile that has nothing to do now: by key and by mouse. Our key is held, and a file is on its way there all the time.
    static async Task Dimmed(MainWindow window, AppModel model, string name)
    {
        void Moves(string when) => Must(model.Viewer.Session!.Files.IsSending, $"the file is still on its way {when}");
        var words = name.Replace('_', ' ');
        var row = Find<ShortcutRow>(window).Single();
        var tile = Find<ButtonBase>(row).Single(button => NameOf(button) == words);
        Must(!tile.IsEnabled, "it is off");
        Moves("before the key");
        await Strike(window, ((byte)name[0], 0x1F, true), ((byte)name[0], 0x1F, false));
        Moves("after the key");
        var at = tile.TransformToVisual(window.Content).TransformPoint(new(tile.ActualWidth / 2, 30));
        await Click(window, at.X, at.Y);
        Moves("after the press");
        Must(Find<ShortcutRow>(window).Contains(row) && !row.IsGoing, "its key and a press do nothing, and the list stays");
    }
    [LibraryImport("user32.dll", EntryPoint = "LoadKeyboardLayoutW", StringMarshalling = StringMarshalling.Utf16)] private static partial nint LoadKeyboardLayout(string name, uint flags);

    /// Ctrl+Alt+Shift+T.
    static Task Shortcut(MainWindow window) => Strike(window, (0x11, 0x1D, true), (0x12, 0x38, true), (0x10, 0x2A, true), (0x54, 0x14, true), (0x54, 0x14, false), (0x10, 0x2A, false), (0x12, 0x38, false), (0x11, 0x1D, false));

    static void Press(MainWindow window, string name)
    {
        var found = Find<ButtonBase>(window).Where(button => button.IsEnabled && NameOf(button) == name).ToArray();
        if (found.Length == 0) throw new KeyNotFoundException($"No button “{name}”. There are: {string.Join(", ", Find<ButtonBase>(window).Select(NameOf))}");
        Press(found[0]);
    }

    static void Press(ButtonBase button)
    {
        var peer = FrameworkElementAutomationPeer.CreatePeerForElement(button);
        if (peer.GetPattern(PatternInterface.Invoke) is Microsoft.UI.Xaml.Automation.Provider.IInvokeProvider invoke) invoke.Invoke();
        else if (peer.GetPattern(PatternInterface.SelectionItem) is Microsoft.UI.Xaml.Automation.Provider.ISelectionItemProvider choice) choice.Select();
        else ((Microsoft.UI.Xaml.Automation.Provider.IToggleProvider)peer.GetPattern(PatternInterface.Toggle)).Toggle();
    }

    /// Where one can read it, and not where it is still see-through.
    static bool Says(MainWindow window, string words) => Find<TextBlock>(window).Any(text => text.Text == words);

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
        // An open menu is in front of the window, not in it.
        return VisualTreeHelper.GetOpenPopupsForXamlRoot(window.Content.XamlRoot).SelectMany(popup => popup.Child is { } child ? Find<T>(child) : []).Concat(Find<T>(window.Content));
    }

    static IEnumerable<T> Find<T>(DependencyObject from) where T : DependencyObject
    {
        if (from is UIElement { Visibility: Visibility.Collapsed } or UIElement { IsHitTestVisible: false }) yield break;
        if (from is T one) yield return one;
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(from); i++) foreach (var found in Find<T>(VisualTreeHelper.GetChild(from, i))) yield return found;
    }

    static void Must(bool isTrue, string what) { if (!isTrue) throw new InvalidOperationException(what); Log("ok: " + what); }

    /// Real keys go to whatever window is in front, so they are only pressed while that is the demo's.
    static void MustBeInFront(bool isIt) { if (!isIt) throw new InvalidOperationException($"Stopped: the demo's window isn't in front, and the keys would go to another one: {Front()}"); }
    static void MustBeInFront(nint window) => MustBeInFront(Native.GetForegroundWindow() == window);

    /// Which window that is, by its title and its program.
    static string Front()
    {
        var window = Native.GetForegroundWindow();
        var title = new char[200];
        var length = GetWindowText(window, title, title.Length);
        GetWindowThreadProcessId(window, out var id);
        string program;
        try { using var process = Process.GetProcessById((int)id); program = process.ProcessName; } catch (ArgumentException) { program = "none"; }
        return $"“{new string(title, 0, length)}” of {program}";
    }
    [LibraryImport("user32.dll", EntryPoint = "GetWindowTextW", StringMarshalling = StringMarshalling.Utf16)] private static partial int GetWindowText(nint window, [Out] char[] title, int most);
    [LibraryImport("user32.dll")] private static partial uint GetWindowThreadProcessId(nint window, out uint process);

    /// Really presses keys on this PC while the other computer is in front, and looks at what arrived there.
    static async Task Keys(MainWindow window)
    {
        window.ComeForward();
        await Task.Delay(700);
        EngineTools.DemoHeard();
        var (place, size) = (window.AppWindow.Position, window.AppWindow.Size);
        var (x, y) = ((place.X + size.Width / 2.0) / Native.GetSystemMetrics(0), (place.Y + size.Height / 2.0) / Native.GetSystemMetrics(1));
        // It looks before each of them.
        MustBeInFront(await Task.Run(() => EngineTools.DemoPress(window.Handle, x, y)));
        await Task.Delay(800);
        var heard = string.Join(", ", EngineTools.DemoHeard());
        Log("heard: " + heard);
        Must(heard.StartsWith("key E2 down held 4, key 2B down held 4, key 2B up held 4, key E2 up held 0, key E3 down held 8, key E3 up held 0"), "Alt+Tab and the Windows key go to the other computer");
        Must(heard.Contains("key E0 down held 2, button 0 down x1 held 2, button 0 up x1 held 2, key E0 up held 0"), "a click there carries the key that is held here");
        Must(heard.EndsWith("scroll 0 -3 held 0"), "the wheel turns the same way there");
        Must(Native.GetForegroundWindow() == window.Handle, "and Windows itself did nothing with them");
    }

    /// Starts with something big, and comes back while it is under way.
    static async Task Moving(MainWindow window, AppModel model, bool isSending, bool isLong)
    {
        var files = model.Viewer.Session!.Files;
        var big = Sample("Long.mov", 0);
        using (var file = File.OpenWrite(big)) file.SetLength(isLong ? 4_000_000_000 : 600_000_000);
        if (isSending) files.Send([big]);
        else
        {
            EngineTools.DemoCopy([big]);
            await Until(model.Viewer, () => Find<ButtonBase>(window).Any(button => NameOf(button) == "Save “Long.mov”"), "It was never offered");
            Press(window, "Save “Long.mov”");
        }
        await Until(model.Viewer, () => files.Percent > 0, "It never moved");
        Must(files.IsBusy, isSending ? "a file is on its way there" : "a file is on its way here");
    }

    /// The only shortcut, and what closes Controls again. Real keys and a real mouse, and what the other computer heard of them: nothing that
    /// belongs to Tiptop, everything else, and nothing stays pressed there.
    static async Task Controls(MainWindow window, AppModel model)
    {
        const byte control = 0x11, alt = 0x12, letterT = 0x54, letterA = 0x41, escape = 0x1B, enter = 0x0D;
        Task Strike(params (byte Key, byte Code, bool Down)[] keys) => Demo.Strike(window, keys);
        Task Shortcut() => Demo.Shortcut(window);
        Button? Focused() => Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(window.Content.XamlRoot) as Button;
        Task Letter() => Strike((letterA, 0x1E, true), (letterA, 0x1E, false));
        bool IsOpen() => Find<SessionControls>(window).Any();
        Task Click(double x, double y) => Demo.Click(window, x, y);

        window.ComeForward();
        await Task.Delay(700);
        Heard();
        await Shortcut();
        var heard = Heard();
        Must(IsOpen() && !heard.Contains("key 17") && !heard.Contains(" up ") && heard.StartsWith("key E0 down") && heard.EndsWith("release all"), "Ctrl+Alt+Shift+T opens Controls, everything is released there, and the T never arrives");
        await Letter();
        Must(IsOpen() && Heard() == "", "while Controls is open, no key goes there");
        await Strike((escape, 0x01, true), (escape, 0x01, false));
        Must(!IsOpen() && Heard() == "", "Esc closes it and doesn't go there");
        await Letter();
        Must(Heard() == "key 04 down held 0, key 04 up held 0", "the next key does, without anything held");
        await Strike((control, 0x1D, true), (letterT, 0x14, true), (letterT, 0x14, false), (control, 0x1D, false));
        Must(!IsOpen() && Heard().Contains("key 17 down held 2"), "Ctrl+T is the other computer's");

        Press(window, "Controls");
        await Task.Delay(700);
        Heard();
        await Click(200, 400);
        Must(!IsOpen() && Heard() == "", "a click beside it closes it and doesn't go there");
        await Click(200, 400);
        Must(Heard() == "button 0 down x1 held 0, button 0 up x1 held 0", "the next click does");

        Press(window, "Controls");
        await Task.Delay(700);
        Press(window, "Alt works as Command");
        await Strike((escape, 0x01, true), (escape, 0x01, false));
        Heard();
        await Strike((alt, 0x38, true), (alt, 0x38, false));
        Must(Heard() == "key E3 down held 8, key E3 up held 0", "Alt works as Command at once");
        Press(window, "Controls");
        await Task.Delay(700);
        Press(window, "Alt works as Command");
        // A question takes its place, and the keys stay here.
        window.Confirm("One question", "", "Yes", () => { });
        await Task.Delay(700);
        Heard();
        await Letter();
        Must(!IsOpen() && Heard() == "", "a question closes Controls, and no key goes there");
        Press(window, "Cancel");
        await Task.Delay(700);
        Heard();
        await Strike((alt, 0x38, true), (alt, 0x38, false));
        Must(Heard() == "key E2 down held 4, key E2 up held 0" && model.Viewer.Session != null, "answered, they do again, and Alt is Alt");

        Press(window, "Controls");
        await Task.Delay(700);
        Must(Focused() == null, "opened with the mouse, no button has the keyboard");
        Heard();
        await Strike((enter, 0x1C, true), (enter, 0x1C, false));
        Must(IsOpen() && model.Viewer.Session != null && Heard() == "", "and Enter does nothing");
        // Tab goes to the panel's first button, not to what is behind it.
        await Strike((0x09, 0x0F, true), (0x09, 0x0F, false));
        Must(Focused() is { FocusState: FocusState.Keyboard } next && Ui.IsInside(next, Find<SessionControls>(window).Single()) && Heard() == "", "Tab then goes to a button of the panel, with the ring");
        await Strike((escape, 0x01, true), (escape, 0x01, false));

        await Strike((enter, 0x1C, true));
        await Shortcut();
        Must(IsOpen() && Focused() is { FocusState: FocusState.Keyboard } first && NameOf(first) == "Leave", "opened with the shortcut, “Leave” has the keyboard and its ring");
        (byte, byte, bool)[] held = [.. Enumerable.Repeat((enter, (byte)0x1C, true), 20)];
        await Strike([.. held, (enter, 0x1C, false)]);
        Must(IsOpen() && model.Viewer.Session != null, "an Enter that was down before doesn't leave");
        Heard();
        // Windows presses a button when Enter comes up again, however long it was held.
        await Strike([.. held, (enter, 0x1C, false)]);
        await Task.Delay(1500);
        Must(model.Viewer.Session == null, "a new one does");
        Must(model.Viewer.Opening == null && model.Viewer.Question == null && !Heard().Contains("key 28"), "it opens nothing again, and never arrived there");
    }

    /// The same with Space, which was already down when Controls opened.
    static async Task Leaves(MainWindow window, AppModel model, string name)
    {
        (byte, byte, bool)[] held = [.. Enumerable.Repeat(((byte)0x20, (byte)0x39, true), 20)];
        window.ComeForward();
        await Task.Delay(700);
        await Strike(window, held[0]);
        await Shortcut(window);
        Heard();
        await Strike(window, [.. held, (0x20, 0x39, false)]);
        Must(Find<SessionControls>(window).Any() && model.Viewer.Session != null && Heard() == "", $"a {name} that was down before doesn't leave");
        await Strike(window, [.. held, (0x20, 0x39, false)]);
        await Task.Delay(1500);
        Must(model.Viewer.Session == null && model.Viewer.Opening == null && Heard() is var heard && !heard.Contains("key 2C"), "a new one does, opens nothing again, and never arrived there");
    }

    /// Everything that zooms, and everything that looks like it but is the other computer's. With the real mouse and real keys.
    static async Task Closer(MainWindow window, AppModel model, string look)
    {
        const byte control = 0x11, alt = 0x12, windows = 0x5B;
        var session = model.Viewer.Session!;
        var view = Find<SessionView>(window).Single();
        var (wide, high) = (view.ActualWidth, view.ActualHeight);
        // From the top left of the picture's place, which begins below the bar.
        const double bar = 48;
        var middle = (X: wide / 2, Y: bar + (high - bar) / 2);
        (uint, int) Wheel(int notches) => (0x800, 120 * notches);
        bool Is(double zoom) => Math.Abs(session.Zoom - zoom) < 0.001;
        async Task Still() { for (var (i, was) = (0, session.Spot(0, 0)); i < 40; i++) { await Task.Delay(250); if (session.Spot(0, 0) == was) return; was = session.Spot(0, 0); } throw new TimeoutException("The picture never stands still"); }

        window.ComeForward();
        await Task.Delay(700);
        await Mouse(window, middle.X, middle.Y);
        Must(Is(1), "it opens with all of the picture");
        Press(window, "Controls");
        await Task.Delay(700);
        Must(Find<Button>(window).Single(button => AutomationProperties.GetName(button) == "Zoom out") is { IsEnabled: false }, "it can't get further");
        foreach (var _ in (int[])[1, 2, 3]) Press(window, "Zoom in");
        Must(Is(2) && Says(window, "200\u00A0%"), "three steps closer is 200 %");
        Press(window, "Zoom out");
        await Task.Delay(700);
        Must(Is(1.5) && Find<ButtonBase>(window).Any(button => NameOf(button) == "Zoom, 150 percent"), "one back is 150 %");
        await Picture(window, "controls-zoom-" + look);
        Press(window, "Zoom, 150 percent");
        Must(Is(1) && Says(window, "Fit"), "the number shows all of it again");
        Press(window, "Zoom in");
        Press(window, "Zoom in");
        await Strike(window, (0x1B, 0x01, true), (0x1B, 0x01, false));
        Heard();

        await Mouse(window, middle.X, middle.Y, Wheel(-1));
        Must(Heard() == "scroll 0 -3 held 0" && Is(1.5), "scrolling is the other computer's");
        await Strike(window, (control, 0x1D, true));
        await Mouse(window, middle.X, middle.Y, Wheel(-1));
        await Strike(window, (control, 0x1D, false));
        Must(Heard().Contains("scroll 0 -3 held 2") && Is(1.5), "with Ctrl too");
        await Strike(window, (alt, 0x38, true));
        await Mouse(window, middle.X, middle.Y, Wheel(-1));
        await Strike(window, (alt, 0x38, false));
        Must(Heard().Contains("scroll 0 -3 held 4") && Is(1.5), "and with Alt");
        await Strike(window, (control, 0x1D, true), (alt, 0x38, true));
        await Mouse(window, middle.X, middle.Y, Wheel(-1));
        await Strike(window, (alt, 0x38, false), (control, 0x1D, false));
        Must(Heard().Contains("scroll 0 -3 held 6") && Is(1.5), "and with both");
        var before = session.Spot(middle.X, middle.Y - bar);
        await Strike(window, (windows, 0x5B, true));
        await Mouse(window, middle.X, middle.Y, Wheel(1));
        await Strike(window, (windows, 0x5B, false));
        Must(Heard() == "" && Is(1.65), $"with the Windows key it is ours, 1.1 closer, and nobody hears of the key ({session.Zoom})");
        Must(Native.GetForegroundWindow() == window.Handle, "no Start menu here either");
        var after = session.Spot(middle.X, middle.Y - bar);
        Must(Math.Abs(before.X - after.X) < 0.002 && Math.Abs(before.Y - after.Y) < 0.002, "and what is under the mouse stays there");
        // A key that the hook doesn't know goes to Windows alone. So Windows says Ctrl and the hook holds none, as with a pinch.
        await Strike(window, (control, 0, true));
        await Mouse(window, middle.X, middle.Y, Wheel(1));
        Must(Is(1.815), $"a turn that says Ctrl while nobody holds one is a pinch ({session.Zoom})");
        await Mouse(window, middle.X, middle.Y, Wheel(-7));
        await Strike(window, (control, 0, false));
        Must(Is(1) && Heard() == "", "far enough the other way it shows all of it, and nothing of this goes there");

        Press(window, "Controls");
        await Task.Delay(700);
        for (var i = 0; i < 4; i++) Press(window, "Zoom in");
        await Strike(window, (0x1B, 0x01, true), (0x1B, 0x01, false));
        Must(Is(3), "300 %");
        await Mouse(window, middle.X, middle.Y);
        var start = session.Spot(0, 0);
        await Task.Delay(500);
        Must(session.Spot(0, 0) == start, "with the mouse in the middle the picture stays");
        await Mouse(window, 10, middle.Y);
        await Task.Delay(300);
        Must(session.Spot(0, 0).X < start.X && session.Spot(0, 0).Y == start.Y, "close to the left edge the picture comes from there");
        await Still();
        Must(session.Spot(0, 0).X < 0.002, "up to its end");
        Heard();
        // Also while it drags, and the other computer hears where the mouse is then.
        await Mouse(window, middle.X, middle.Y, (0x2, 0));
        await Mouse(window, wide - 10, middle.Y);
        await Still();
        await Mouse(window, wide - 10, middle.Y, (0x4, 0));
        Must(session.Spot(wide, 0).X > 0.998 && Heard() == "button 0 down x1 held 0, button 0 up x1 held 0", "also while it drags, and only the drag goes there");
        // The wheel pressed.
        await Mouse(window, middle.X, middle.Y);
        start = session.Spot(middle.X, middle.Y - bar);
        await Mouse(window, middle.X, middle.Y, (0x20, 0));
        await Mouse(window, middle.X + 60, middle.Y + 40);
        await Mouse(window, middle.X + 60, middle.Y + 40, (0x40, 0));
        var held = session.Spot(middle.X + 60, middle.Y + 40 - bar);
        Must(Heard() == "" && Math.Abs(held.X - start.X) < 0.002 && Math.Abs(held.Y - start.Y) < 0.002, "dragged with the wheel, the picture stays under the mouse, and none of it goes there");
        await Mouse(window, middle.X, middle.Y, (0x20, 0), (0x40, 0));
        Must(Heard() == "button 2 down x1 held 0, button 2 up x1 held 0", "a click with it does");
        // Dragged up onto the bar: it goes on while the button is held, and stands still once that is let go there.
        await Mouse(window, middle.X, middle.Y, (0x2, 0));
        await Mouse(window, middle.X, bar / 2);
        Must(session.Spot(0, 0).Y is > 0.002 and < 0.3, $"dragged out onto the bar, the picture still comes ({session.Spot(0, 0).Y:0.000})");
        await Mouse(window, middle.X, bar / 2, (0x4, 0));
        var let = session.Spot(0, 0);
        await Task.Delay(700);
        Must(session.Spot(0, 0) == let && let.Y > 0.002, $"let go there, it stands still at once ({let.Y:0.000})");
        Must(Heard() == "button 0 down x1 held 0, button 0 up x1 held 0", "and nothing stays pressed");
        await Mouse(window, middle.X, middle.Y);
        await Picture(window, "zoomed-" + look);
        // Down to its end. How far the drag before brought it goes by how fast this machine is.
        await Mouse(window, middle.X, high - 10);
        await Still();
        await Mouse(window, middle.X, middle.Y);

        Press(window, "Full screen");
        await Task.Delay(1500);
        var (tall, half) = (view.ActualHeight, view.ActualWidth / 2);
        bool HasBar() => Find<ButtonBase>(window).Any(button => NameOf(button) == "Leave");
        await Mouse(window, half, tall / 2);
        await Task.Delay(300);
        Must(!HasBar() && session.Zoom > 1 && session.Spot(0, 0).Y > 0.1, "in full screen there is no bar, and there is more above");
        await Mouse(window, half, 0);
        Must(!HasBar(), "at the top the picture comes first");
        await Still();
        await Mouse(window, half + 1, 0);
        await Task.Delay(300);
        Must(HasBar() && session.Spot(0, 0).Y < 0.002, $"then the bar ({session.Spot(0, 0).Y:0.000})");
        Press(window, "Exit full screen");
        await Task.Delay(1000);
    }

    /// The tips over the first picture: what closes them, and that nothing of it goes to the other computer. Started with `--tips`.
    static async Task Tips(MainWindow window, AppModel model)
    {
        bool Shows() => Find<SessionTips>(window).Any();
        const byte letter = 0x41, space = 0x20;
        window.ComeForward();
        await Task.Delay(700);
        Must(Shows() && !model.Viewer.Session!.SawTips(TipsKind.Zoom), "they come over the first picture");
        window.Confirm("One question", "", "Yes", () => { });
        await Task.Delay(700);
        Must(!Shows(), "never while Tiptop asks something");
        Press(window, "Cancel");
        await Task.Delay(700);
        Must(Shows(), "and after it they are back");
        Heard();
        await Strike(window, (0x11, 0x1D, true), (0x11, 0x1D, false));
        Must(Shows() && Heard() == "", "Ctrl alone doesn't close them");
        // Held a little longer than it needs.
        (byte, byte, bool)[] held = [.. Enumerable.Repeat((space, (byte)0x39, true), 5)];
        await Strike(window, [.. held, (space, 0x39, false)]);
        Must(!Shows() && !Find<SessionControls>(window).Any() && Heard() == "", "any key closes them, goes nowhere else and presses nothing in the bar");
        await Strike(window, (letter, 0x1E, true), (letter, 0x1E, false));
        Must(Heard() == "key 04 down held 0, key 04 up held 0", "the next one goes there");

        async Task Again() { Press(window, "Controls"); await Task.Delay(700); Press(window, "Tips"); await Task.Delay(700); Heard(); Must(Shows() && !Find<SessionControls>(window).Any(), "“Tips” in Controls shows them again"); }
        await Again();
        await Click(window, 60, 200);
        Must(!Shows() && Heard() == "", "a press beside the card closes them and doesn't go there");
        await Again();
        var card = Find<TextBlock>(window).Single(text => text.Text == "Hold and scroll");
        var at = card.TransformToVisual(window.Content).TransformPoint(new(10, 5));
        await Click(window, at.X, at.Y);
        Must(!Shows() && Heard() == "", "so does one on its words");
        await Again();
        Press(window, "Click anywhere to start");
        await Task.Delay(700);
        Must(!Shows() && Heard() == "", "and the button");
        await Again();
        const byte windows = 0x5B;
        var view = Find<SessionView>(window).Single();
        await Strike(window, (windows, 0x5B, true));
        await Mouse(window, view.ActualWidth / 2, view.ActualHeight / 2, (0x800, 120));
        await Mouse(window, view.ActualWidth / 2, view.ActualHeight / 2, (0x800, 120));
        await Task.Delay(700);
        await Strike(window, (windows, 0x5B, false));
        // It would have the front.
        Must(!Shows() && Heard() == "" && model.Viewer.Session!.Zoom == 1 && Native.GetForegroundWindow() == window.Handle, "the Windows key with the wheel closes them and does nothing else, not even the Start menu");
        await Again();
        Press(window, "Controls");
        await Task.Delay(700);
        Must(!Shows() && Find<SessionControls>(window).Any(), "the icon opens Controls instead");
        await Strike(window, (0x1B, 0x01, true), (0x1B, 0x01, false));
        await Click(window, 60, 200);
        Must(Heard().EndsWith("button 0 down x1 held 0, button 0 up x1 held 0"), "after all that a click goes there again");
        await Again();
        Press(window, "Leave");
        await Task.Delay(1500);
        Must(model.Viewer.Session == null, "“Leave” leaves");
    }

    /// The small controls: one round button instead of the bar. With the real mouse, and once with a finger.
    static async Task Round(MainWindow window, AppModel model, string look)
    {
        const string click = "button 0 down x1 held 0, button 0 up x1 held 0";
        var session = model.Viewer.Session!;
        var view = Find<SessionView>(window).Single();
        var (wide, high) = (view.ActualWidth, view.ActualHeight);
        SmallButton? Button() => Find<SmallButton>(window).SingleOrDefault();
        bool HasBar() => Find<ButtonBase>(window).Any(button => NameOf(button) == "Full screen" || NameOf(button) == "Exit full screen");
        bool IsOpen() => Find<SessionControls>(window).Any();
        bool Nothing() => Heard().Replace("release all", "").Trim(',', ' ') == "";
        double At() => Button()!.Middle;
        const double y = 24;
        async Task Drag(double from, double to) { await Mouse(window, from, y, (0x2, 0)); await Mouse(window, (from + to) / 2, y + 30); await Mouse(window, to, y, (0x4, 0)); await Task.Delay(500); }

        window.ComeForward();
        await Mouse(window, wide / 2, high / 2);
        await Task.Delay(700);
        Heard();
        Log($"Windows' own buttons: {window.AppWindow.TitleBar.RightInset}");
        Must(Button() != null && !HasBar() && Math.Abs(At() - wide / 2) < 1 && window.AppWindow.TitleBar.RightInset == 0, "one round button in the middle, and no bar, also none of Windows");
        await Picture(window, "small-" + look);
        await Click(window, 200, 400);
        Must(Heard().EndsWith(click), "a click in the picture");
        await Click(window, 200, 20);
        Must(Heard() == click && !IsOpen(), "the top of the picture is the other computer's now, and moves no window");
        await Click(window, wide - 30, 20);
        Must(Heard() == click && model.Viewer.Session != null, "also where Windows' buttons were");

        await Drag(At(), At() + 200);
        Must(Math.Abs(At() - wide / 2 - 200) < 2 && !IsOpen() && Heard() == "", $"it can be dragged, which opens nothing and doesn't go there ({At():0})");
        Must(Math.Abs(TopEdge.Middle(model.Settings.SmallControlsPlace, 32, wide) - At()) < 1, "and its place is kept");
        await Picture(window, "small-moved-" + look);
        await Click(window, At(), y);
        var panel = Find<SessionControls>(window).SingleOrDefault();
        Must(panel != null && HasBar() && Button() == null && Nothing(), "a click opens Controls, with the bar");
        await Picture(window, "small-controls-" + look);
        await Click(window, 60, high / 2);
        Must(!IsOpen() && !HasBar() && Button() != null && Heard() == "", "a click beside it closes both, and doesn't go there");
        await Drag(At(), 3);
        Must(Math.Abs(At() - 28) < 1, $"it stops before the corner ({At():0})");
        await Click(window, At(), y);
        Must(IsOpen(), "there it opens them too");
        await Picture(window, "small-corner-" + look);
        await Click(window, wide - 60, high / 2);
        await Drag(At(), wide / 2);

        // For whoever can't drag.
        async Task<string> Ways() { FrameworkElementAutomationPeer.CreatePeerForElement(Find<ButtonBase>(Button()!).Single(button => NameOf(button).StartsWith("Controls"))).ShowContextMenu(); await Task.Delay(700); return string.Join(", ", Find<ButtonBase>(window).Select(NameOf).Where(name => name.StartsWith("Move "))); }
        var ways = await Ways();
        await Strike(window, (0x41, 0x1E, true), (0x41, 0x1E, false));
        Must(ways == "Move left, Move right" && Nothing(), $"without a mouse it has a menu, and its keys stay here ({ways})");
        Press(window, "Move left");
        await Task.Delay(700);
        ways = await Ways();
        Must(Math.Abs(At() - 28) < 1 && ways == "Move right", $"to the start, and no further ({At():0}, {ways})");
        Press(window, "Move right");
        await Task.Delay(700);
        Must(Math.Abs(At() - wide / 2) < 2 && !IsOpen(), $"and back to the middle ({At():0})");
        await Strike(window, (0x41, 0x1E, true), (0x41, 0x1E, false));
        Must(Heard().EndsWith("key 04 down held 0, key 04 up held 0"), "after that the keys go there again");

        // Dragging something up there doesn't mean the bar.
        await Mouse(window, wide / 4, high / 2, (0x2, 0));
        await Mouse(window, wide / 4, 3);
        await Task.Delay(500);
        Must(!HasBar() && !Heard().Contains("up"), "no bar while a button is held");
        await Mouse(window, wide / 4, high / 2, (0x4, 0));
        Must(Heard() == "button 0 up x1 held 0", "which is let go there as ever");
        // As when Windows takes the mouse away.
        await Mouse(window, wide / 4, high / 2, (0x2, 0));
        Find<SwapChainPanel>(window).Single().ReleasePointerCaptures();
        await Task.Delay(300);
        Must(Heard().EndsWith("release all"), "a button that Windows takes away doesn't stay pressed there");
        await Mouse(window, wide / 4, high / 2, (0x4, 0));
        Heard();

        await Mouse(window, wide / 4, 3);
        await Task.Delay(700);
        Must(HasBar() && Button() == null && window.AppWindow.TitleBar.RightInset > 0, "pushing against the top edge brings the bar, with Windows' buttons");
        await Picture(window, "small-bar-" + look);
        await Mouse(window, wide / 4, 70);
        await Task.Delay(500);
        Must(HasBar(), "it stays close to it");
        await Mouse(window, wide / 4, 200);
        await Task.Delay(500);
        // The very edge is Windows' own, to make the window larger, and Windows takes the mouse away there.
        Must(!HasBar() && Button() != null && Nothing(), "and goes when the mouse leaves");

        // A zoomed picture comes down first.
        session.ZoomTo(4, wide / 2, high / 2);
        await Mouse(window, wide / 4 + 5, 2);
        Must(!HasBar() && session.Spot(0, 0).Y > 0.01, "zoomed in, the picture comes first");
        for (var i = 0; !HasBar() && i < 40; i++) await Task.Delay(100);
        Must(HasBar() && session.Spot(0, 0).Y < 0.002, $"then the bar ({session.Spot(0, 0).Y:0.000})");
        await Mouse(window, wide / 2, high / 2);
        session.ZoomTo(1, 0, 0);
        await Task.Delay(500);
        // Also when Windows says that the mouse left the picture just after the app looked where it is.
        session.ZoomTo(4, wide / 2, high / 2);
        var corner = new Corner();
        ClientToScreen(window.Handle, ref corner);
        SetCursorPos(corner.X + (int)(wide / 4 * window.Content.XamlRoot.RasterizationScale), corner.Y + 2);
        view.Look();
        for (var i = 0; !HasBar() && i < 40; i++) await Task.Delay(100);
        Must(HasBar() && session.Spot(0, 0).Y < 0.002, $"the bar comes also when the mouse leaves right after that ({session.Spot(0, 0).Y:0.000})");
        await Mouse(window, wide / 2, high / 2);
        session.ZoomTo(1, 0, 0);
        await Task.Delay(500);

        Heard();
        await Touch(window, [(0, At(), y), (0.1, At(), y), (0.5, At() - 150, y + 10), (0.6, At() - 150, y + 10)]);
        await Task.Delay(400);
        Must(Math.Abs(At() - wide / 2 + 150) < 12 && !IsOpen() && Heard() == "", $"a finger drags it too ({At():0})");
        // Its line is 1 outside of the buttons, and belongs to the picture.
        var under = view.TransformToVisual(null).TransformPoint(new(At(), SmallButton.Top + Button()!.Size + 0.5));
        Must(!VisualTreeHelper.FindElementsInHostCoordinates(under, view).Any(part => part is SmallButton), "the line around it takes no press");
        // 44 for a finger, 32 for the mouse.
        await Click(window, At() + 20, y);
        Must(!IsOpen() && Heard().EndsWith(click), "the mouse beside it is in the picture");
        await Touch(window, [(0, At() + 20, y), (0.1, At() + 20, y)]);
        await Task.Delay(700);
        Must(IsOpen() && Nothing(), "a finger there means the button, and doesn't go there");
        await Click(window, 60, high / 2);
        Must(!IsOpen() && Nothing(), "and Controls closes as ever");
        var before = At();
        await Touch(window, [(0, before - 20, y), (0.1, before - 20, y), (0.5, before + 60, y + 10), (0.6, before + 60, y + 10)]);
        await Task.Delay(400);
        Must(Math.Abs(At() - before - 80) < 12 && !IsOpen() && Nothing(), $"from there it can be dragged too ({At():0})");
        await Drag(At(), wide / 2);

        EngineTools.DemoCopy([Sample("Report.pdf", 3)]);
        await Task.Delay(900);
        await Picture(window, "small-files-" + look);
        Must(Find<ButtonBase>(Button()!).Any(button => NameOf(button) == "Controls, files to save"), "it says that files wait");
        await Click(window, At(), y);
        Press(window, "Tips");
        await Task.Delay(700);
        Must(Find<SessionTips>(window).Any() && Button() != null && !HasBar() && Nothing(), "the tips show the button, not the bar");
        await Picture(window, "small-tips-" + look);
        await Click(window, At(), y);
        Must(IsOpen() && !Find<SessionTips>(window).Any() && Nothing(), "and it opens Controls from there");

        window.Confirm("One question", "", "Yes", () => { });
        await Task.Delay(900);
        Must(!IsOpen() && window.AppWindow.TitleBar.RightInset > 0, "while Tiptop asks something, Windows' buttons are there");
        Press(window, "Cancel");
        await Task.Delay(900);
        Must(Button() != null && window.AppWindow.TitleBar.RightInset == 0, "and go again after it");

        await Click(window, At(), y);
        Press(window, "Full screen");
        await Task.Delay(1500);
        await Strike(window, (0x1B, 0x01, true), (0x1B, 0x01, false));
        await Mouse(window, 300, 500);
        Must(!IsOpen() && !HasBar() && Button() != null && Math.Abs(At() - view.ActualWidth / 2) < 2, "in full screen it stands in the middle too");
        await Picture(window, "small-full-" + look);
        await Mouse(window, 300, 0);
        await Task.Delay(400);
        Must(HasBar(), "and the top edge brings the bar");
        Press(window, "Exit full screen");
        await Task.Delay(1500);
        await Mouse(window, wide / 2, high / 2);
        await Task.Delay(500);
        Must(!HasBar() && Button() != null && window.AppWindow.TitleBar.RightInset == 0, "back in the window it is the same as before");
        await Click(window, At(), y);
        Press(window, "Leave");
        await Task.Delay(1800);
        Must(model.Viewer.Session == null && window.AppWindow.TitleBar.RightInset > 0, "“Leave” leaves, and Windows' buttons are back");
        await Picture(window, "small-left-" + look);
    }

    /// Tips that don't fit are scrolled by a finger, and that doesn't close them.
    static async Task Pan(MainWindow window)
    {
        var list = Find<ScrollViewer>(Find<SessionTips>(window).Single()).First();
        var at = list.TransformToVisual(window.Content).TransformPoint(new(list.ActualWidth / 2, list.ActualHeight - 40));
        Must(list.ScrollableHeight > 0 && list.VerticalOffset == 0, "there is more below");
        window.ComeForward();
        await Task.Delay(700);
        await Touch(window, [(0, at.X, at.Y), (0.05, at.X, at.Y), (0.5, at.X, at.Y - 160), (0.6, at.X, at.Y - 160)]);
        await Task.Delay(700);
        Must(Find<SessionTips>(window).Any() && list.VerticalOffset > 50, "a finger scrolls them, and they stay");
    }

    /// Fingers on the picture in both ways, with real touches. Started with `--touch --tips`.
    static async Task Hands(MainWindow window, AppModel model, string look)
    {
        const string click = "button 0 down x1 held 0, button 0 up x1 held 0", right = "button 1 down x1 held 0, button 1 up x1 held 0";
        var session = model.Viewer.Session!;
        var view = Find<SessionView>(window).Single();
        const double bar = 48;
        var (x, y) = (view.ActualWidth / 2, bar + (view.ActualHeight - bar) / 2);
        bool Shows(TipsKind kind) => Find<SessionTips>(window).Any(tips => tips.Kind == kind);
        bool Has() => Find<SessionTips>(window).Any();
        // Whatever comes over the picture lets go of everything there first.
        bool Nothing() => Heard().Replace("release all", "").Trim(',', ' ') == "";
        bool IsOpen() => Find<SessionControls>(window).Any();
        async Task Tap(double x, double y) { await Touch(window, [(0, x, y), (0.06, x, y)]); await Task.Delay(700); }
        async Task On(string name)
        {
            var button = Find<ButtonBase>(window).Single(one => NameOf(one) == name);
            var at = button.TransformToVisual(window.Content).TransformPoint(new(button.ActualWidth / 2, button.ActualHeight / 2));
            await Tap(at.X, at.Y);
        }
        async Task Pinch(double from, double to) { await Touch(window, [(0, x - from, y), (0.4, x - to, y), (0.6, x - to, y)], [(0, x + from, y), (0.4, x + to, y), (0.6, x + to, y)]); await Task.Delay(400); }
        (double X, double Y) Tip() { var at = session.Point(view.Arrow.There.X, view.Arrow.There.Y); return (at.X, at.Y); }

        window.ComeForward();
        await Task.Delay(700);
        Heard();
        Must(Shows(TipsKind.Zoom), "opened without a finger, the tips are about zoom");
        await Tap(60, 200);
        Must(!Has() && Heard() == "", "a tap closes them and doesn't go there");
        await Tap(x, y);
        Must(Shows(TipsKind.Touch) && Nothing(), "the first finger shows its own, and does nothing there");
        await Picture(window, "tips-touch-" + look);
        await Tap(60, 200);
        Must(!Has() && Heard() == "", "the next tap closes them");
        await Tap(x, y);
        Must(!Has() && Heard() == click, "then a tap is a click");
        await Touch(window, [(0, x, y), (0.05, x, y)]);
        await Touch(window, [(0, x, y), (0.05, x, y)]);
        await Task.Delay(700);
        Must(Heard() == click + ", button 0 down x2 held 0, button 0 up x2 held 0", "two are a double click");
        await Touch(window, [(0, x, y), (0.9, x, y)]);
        Must(Heard() == right, "holding is a right click, and nothing more when it goes up");
        // Busy from the moment the finger is down until long after it is up: Tiptop hears of that late, and it was a tap all the same. Worst is until
        // just after it would have been a hold.
        var busy = 0.0;
        var isBusy = new Microsoft.UI.Xaml.Input.PointerEventHandler((_, _) => { var clock = System.Diagnostics.Stopwatch.StartNew(); while (clock.Elapsed.TotalSeconds < busy) ; });
        window.Content.AddHandler(UIElement.PointerPressedEvent, isBusy, true);
        foreach (var time in new[] { 0.505, 0.51, 0.53, 0.9 })
        {
            busy = time;
            await Tap(x, y);
            Must(Heard() == click, $"a tap is a click, also when Tiptop is busy for {time}");
        }
        window.Content.RemoveHandler(UIElement.PointerPressedEvent, isBusy);
        await Touch(window, [(0, x, y), (0.1, x, y), (0.4, x + 100, y), (0.5, x + 100, y)]);
        Must(Heard() == click, "sliding drags");
        await Touch(window, [(0, x - 30, y), (0.4, x - 30, y + 100), (0.7, x - 30, y + 100)], [(0, x + 30, y), (0.4, x + 30, y + 100), (0.7, x + 30, y + 100)]);
        var rested = Heard();
        await Task.Delay(500);
        Must(rested.StartsWith("scroll 0 ") && !rested.Contains("button") && Heard() == "", "two fingers scroll, and after a rest nothing runs on");
        await Touch(window, [(0, x - 30, y), (0.2, x - 30, y + 150)], [(0, x + 30, y), (0.2, x + 30, y + 150)]);
        Heard();
        await Task.Delay(400);
        Must(Heard().StartsWith("scroll 0 "), "without one it does");
        await Task.Delay(2500);
        Heard();
        await Pinch(50, 125);
        Must(session.Zoom is > 1.5 and < 3 && Heard() == "", $"a pinch zooms, and none of it goes there ({session.Zoom:0.00})");
        await Pinch(200, 50);
        Must(session.Zoom == 1 && Heard() == "", "and back to all of it");

        await On("Controls");
        Must(IsOpen() && Nothing() && Says(window, "Tap where you want to click"), "a finger opens Controls");
        await Picture(window, "controls-touch-" + look);
        await On("Mouse");
        Must(session.TouchIsMouse && Says(window, "Your finger moves the pointer") && !view.Arrow.IsShown, "Mouse is chosen");
        await Picture(window, "controls-mouse-" + look);
        await Tap(60, 200);
        Must(!IsOpen() && Heard() == "", "a tap beside it closes it and doesn't go there");
        await Tap(x, y);
        Must(Shows(TipsKind.Mouse) && !view.Arrow.IsShown && Nothing(), "the first finger shows the tips for this way, without the pointer");
        await Picture(window, "tips-mouse-" + look);
        await Tap(60, 200);
        Must(!Has() && view.Arrow.IsShown && view.Arrow.There == new Place(0.5, 0.5) && Heard() == "", "then the pointer is in the middle");

        var before = Tip();
        await Touch(window, [(0, 100, y), (0.1, 100, y), (1.1, 200, y), (1.2, 200, y)]);
        Must(Tip().X - before.X is > 140 and < 165 && Tip().Y == before.Y && Heard() == "", $"it goes 1.5 times as far as a slow finger, wherever that is ({Tip().X - before.X:0.0})");
        before = Tip();
        await Tap(100, y + 60);
        Must(Heard() == click && Tip() == before, "a tap clicks where the pointer is");
        await Touch(window, [(0, 100, y), (0.1, 100, y)], [(0, 160, y), (0.1, 160, y)]);
        await Task.Delay(300);
        Must(Heard() == right, "with two it is the right button");
        await Touch(window, [(0, 100, y), (0.8, 100, y), (1.2, 160, y), (1.3, 160, y)]);
        Must(Heard() == click && Tip().X > before.X + 60, "held and then slid, it drags");
        await Touch(window, [(0, 100, y), (0.4, 100, y + 80), (0.7, 100, y + 80)], [(0, 160, y), (0.4, 160, y + 80), (0.7, 160, y + 80)]);
        Must(Heard() is var scrolled && scrolled.StartsWith("scroll 0 ") && !scrolled.Contains("button"), "two fingers scroll");
        await Picture(window, "pointer-" + look);

        await Pinch(50, 150);
        Must(session.Zoom > 2, "it zooms");
        await Picture(window, "pointer-zoomed-" + look);
        var start = session.Spot(0, 0);
        // To the right edge, and rest there.
        await Touch(window, [(0, 100, y), (0.5, 600, y), (1.0, 600, y)]);
        var pushed = session.Spot(0, 0);
        Must(pushed.X > start.X + 0.02 && Heard() == "", $"at the edge the picture comes, while the finger is down ({start.X:0.000}, {pushed.X:0.000})");
        await Task.Delay(500);
        Must(session.Spot(0, 0) == pushed && view.Arrow.IsShown, "and stands still without one");

        await Click(window, x, y);
        Must(!view.Arrow.IsShown && Heard() == click, "a real mouse works as ever, with its own pointer");
        await Touch(window, [(0, 100, y), (0.1, 100, y), (0.4, 140, y)]);
        Must(view.Arrow.IsShown && Heard() == "", "a finger brings ours back");
        // Something comes in between: what was held is let go, and the finger means nothing more.
        var drag = Touch(window, [(0, 100, y), (0.8, 100, y), (1.0, 140, y), (2.2, 140, y), (2.5, 200, y)]);
        await Task.Delay(1500);
        window.Confirm("One question", "", "Yes", () => { });
        await drag;
        Press(window, "Cancel");
        await Task.Delay(700);
        Must(Heard() is var let && let.StartsWith("button 0 down x1 held 0, release all") && !let.Contains("up") && !Has(), "a question lets go of what a finger held, once");
        await Tap(100, y);
        Must(Heard() == click, "and after it a tap clicks again");
    }

    /// A new device asks while the window is closed to the icon near the clock. Windows' own notification is on the real screen, and is really clicked.
    static async Task Notify(MainWindow window, AppModel model, string picture)
    {
        var own = SystemNotices.Last!;
        async Task Has(int wanted, string what)
        {
            var count = -1;
            for (var i = 0; i < 50 && (count = await own.Count()) != wanted; i++) await Task.Delay(100);
            Must(count == wanted, $"{what} ({count})");
        }
        Log($"notifications, says Windows: {own.Says}, locked: {Native.IsLocked()?.ToString() ?? "no answer"}");
        Must(own.IsAllowed, "Windows shows what this app notifies");
        window.ComeForward();
        window.Front.Touched();
        await Task.Delay(700);
        model.Account!.PretendTo(Account("request"));
        await Task.Delay(900);
        Must(window.Front.Is && Says(window, "Is this new Android device yours?") && await own.Count() == 0, "in front there is only the page");
        model.Account.PretendTo(Account("devices"));
        await Task.Delay(900);
        window.AppWindow.Hide();
        await Task.Delay(500);
        // Another request than the one before.
        var asks = Account("request");
        model.Account.PretendTo(asks with { Request = asks.Request! with { Id = "2" } });
        await Has(1, "with the window closed, there is one notification");
        Must(!Native.IsWindowVisible(window.Handle), "and the window stays closed");
        await Task.Delay(1000);
        // Windows' list of notifications, with the Windows key and N. On GitHub's machines "Do not disturb" is on, so nothing pops up.
        async Task Turn()
        {
            foreach (var (key, up) in ((byte, uint)[])[(0x5B, 0), (0x4E, 0), (0x4E, 2), (0x5B, 2)]) keybd_event(key, 0, up, 0);
            await Task.Delay(2500);
        }
        await Turn();
        var (width, height) = (Native.GetSystemMetrics(0), Native.GetSystemMetrics(1));
        await Save(picture, new(width, height), Copy(0, 0, width, height));
        await Turn();
        // The desktop of GitHub's machines runs as an administrator, and its clicks don't reach an app that doesn't. So another program does what Windows does after a click.
        using (var other = System.Diagnostics.Process.Start(Environment.ProcessPath!, ["--click"])) await other.WaitForExitAsync();
        for (var i = 0; !Native.IsWindowVisible(window.Handle) && i < 50; i++) await Task.Delay(100);
        await Task.Delay(1500);
        Log($"in front of everything: {Native.GetForegroundWindow() == window.Handle}");
        Must(Native.IsWindowVisible(window.Handle) && Says(window, "Is this new Android device yours?") && model.Notices!.Card == null, "a click brings the window up, with the request");
        await Has(0, "and the notification is gone");
        model.Account.PretendTo(Account("devices"));
        window.AppWindow.Hide();
        await Task.Delay(500);
        model.Account.PretendTo(asks with { Request = asks.Request! with { Id = "3" } });
        await Has(1, "the next request notifies too");
        // The menu near the clock, while it waits. Not on the window's own thread, which the menu keeps busy.
        mouse_event(0x8001, (width - 300) * 65535 / (width - 1), (height - 60) * 65535 / (height - 1), 0, 0);
        PostMessage(window.Handle, 0x8001, 0, 0x205);
        var menu = await Task.Run(async () =>
        {
            await Task.Delay(1500);
            var pixels = Copy(width - 700, height - 400, 700, 400);
            keybd_event(0x1B, 0, 0, 0);
            keybd_event(0x1B, 0, 2, 0);
            return pixels;
        });
        await Save(picture + "-menu", new(700, 400), menu);
        model.Account.PretendTo(Account("devices"));
        await Has(0, "and when it ends, so does the notification");
        window.ComeForward();
    }

    public static bool IsClick => Has("--click");
    [LibraryImport("ole32.dll")] private static partial int CoCreateInstance(in Guid what, nint outer, uint where, in Guid asWhat, out nint made);

    /// Calls the running app by the name that it left in the registry for Windows, as Windows does after a click on a notification.
    public static unsafe void Click()
    {
        const string apps = @"HKEY_CURRENT_USER\Software\Classes\AppUserModelId\";
        object? app;
        Guid name;
        if (Native.IsPackaged)
        {
            var package = Windows.ApplicationModel.Package.Current;
            var manifest = File.ReadAllText(Path.Combine(package.InstalledPath, "AppxManifest.xml"));
            (app, name) = (package.Id.FamilyName + "!App", Guid.Parse(System.Text.RegularExpressions.Regex.Match(manifest, "ToastActivatorCLSID=\"([^\"]+)\"").Groups[1].Value));
        }
        else
        {
            app = Microsoft.Win32.Registry.GetValue(apps + Environment.ProcessPath!.Replace('\\', '.'), "NotificationGUID", null);
            name = Guid.Parse((string)Microsoft.Win32.Registry.GetValue(apps + app, "CustomActivator", null)!);
        }
        // INotificationActivationCallback, in a program that runs already or is started.
        Marshal.ThrowExceptionForHR(CoCreateInstance(name, 0, 4, new Guid("53E31837-6600-4A81-9395-75CFFE746F94"), out var made));
        fixed (char* id = (string)app!, words = "") Marshal.ThrowExceptionForHR(((delegate* unmanaged[Stdcall]<nint, char*, char*, void*, uint, int>)(*(void***)made)[3])(made, id, words, null, 0));
        Marshal.Release(made);
    }

    [LibraryImport("user32.dll", EntryPoint = "PostMessageW")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool PostMessage(nint window, uint message, nint w, nint l);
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
        var room = 0.0;
        // News comes at any time, also when Windows has no good answer about its own buttons.
        void Draws(string how)
        {
            Log($"{how}, Windows says its buttons take {window.AppWindow.TitleBar.RightInset}");
            window.Layout();
            Must(window.CaptionWidth == room, $"{how}, the bar keeps its room for them");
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
        room = window.CaptionWidth;
        ((Microsoft.UI.Windowing.OverlappedPresenter)window.AppWindow.Presenter).Minimize();
        await Asks(false, "minimised, nobody is asked");
        Draws("minimised");
        window.ComeForward();
        await Asks(true, "and again when it is back");
        window.AppWindow.Hide();
        await Asks(false, "closed to the icon near the clock, nobody is asked");
        Draws("closed to the icon near the clock");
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

    static async Task Until(Viewer viewer, Func<bool> isSo, string what)
    {
        for (var i = 0; !isSo(); i++)
        {
            if (i > 200) throw new TimeoutException($"{what}. {viewer.Problem?.Spoken}");
            await Task.Delay(50);
        }
    }

    /// Gives the new computer another name on the network.
    static void Announce(Viewer viewer, string name) => ((NearbyEvents)viewer).Found([.. viewer.Devices.Where(device => device.Address != null)
        .Select(device => new Nearby(device.Id, device.IsPaired ? device.Name : name, device.Look.Hint, device.Address!, device.Port))]);

    static Nearby Near(Device device) => new(device.Id, device.Name, device.Look.Hint, device.Address!, device.Port);

    /// Nobody answers at these. The first two are the longest name there can be, and one from right to left.
    static void Crowd(Viewer viewer, int count)
    {
        string[] names = ["The quiet Windows PC on the desk in the big hall", "حاسوب غرفة المكتب الكبيرة", "Attic Mac", "Home server", "Kitchen laptop", "Music room", "Office PC", "Workshop PC", "Travel laptop", "Lab", "Old iMac", "Reception"];
        string[] looks = ["desktop-curved", "laptop-tent", "desktop-frame", "tower-mini", "laptop-classic", "desktop-round", "desktop-wide", "tower-showcase", "laptop-pro", "tower-rack", "desktop-upright", "desktop-desk"];
        ((NearbyEvents)viewer).Found([.. viewer.Devices.Where(device => device.Address != null).Select(Near),
            .. Enumerable.Range(0, count).Select(i => new Nearby($"pretend{i}", names[i], looks[i], "127.0.0.1", 9))]);
    }

    [LibraryImport("user32.dll")][return: MarshalAs(UnmanagedType.Bool)] private static partial bool SetCursorPos(int x, int y);
    [LibraryImport("user32.dll")] private static partial void mouse_event(uint what, int x, int y, uint data, nuint extra);

    /// The real mouse goes to the middle of the button with this name, or out of the way. In the list, the row under it has a ground, and no other.
    static async Task Over(MainWindow window, string name)
    {
        window.ComeForward();
        await Task.Delay(300);
        // As a mouse on the desk would. Only putting the pointer somewhere may tell the window nothing.
        static async Task Move(double x, double y)
        {
            foreach (var near in (int[])[3, 2, 1, 0])
            {
                mouse_event(0x8001, (int)((x + near) * 65535 / (Native.GetSystemMetrics(0) - 1)), (int)((y + near) * 65535 / (Native.GetSystemMetrics(1) - 1)), 0, 0);
                await Task.Delay(50);
            }
            await Task.Delay(500);
        }
        string Grounds() => string.Join(", ", Find<ListRow>(window).Where(row => row.HasGround).Select(row => NameOf(row.Main)));
        if (name == "")
        {
            await Move(0, 0);
            Must(Grounds() == "", "without the mouse no row has a ground");
            return;
        }
        var button = Find<ButtonBase>(window).First(one => NameOf(one) == name);
        var spot = button.TransformToVisual(window.Content).TransformPoint(new(button.ActualWidth / 2, button.ActualHeight / 2));
        var (scale, place, size) = (window.Content.XamlRoot.RasterizationScale, window.AppWindow.Position, window.AppWindow.Size);
        // The window's own edges are outside of what it shows.
        var edge = (size.Width - window.AppWindow.ClientSize.Width) / 2;
        MustBeInFront(window.Handle);
        // Tells whether the window heard of the mouse at all.
        var heard = "nothing";
        var hears = new Microsoft.UI.Xaml.Input.PointerEventHandler((_, e) => heard = $"{e.GetCurrentPoint(window.Content).Position}");
        window.Content.AddHandler(UIElement.PointerMovedEvent, hears, true);
        await Move(place.X + edge + spot.X * scale, place.Y + spot.Y * scale);
        window.Content.RemoveHandler(UIElement.PointerMovedEvent, hears);
        Log($"the mouse went to {spot} in the window, which heard {heard}");
        if (Find<ListRow>(window).FirstOrDefault(row => Find<ButtonBase>(row).Contains(button)) is { } under)
            Must(Grounds() == NameOf(under.Main), $"with the mouse over “{name}”, only its row has a ground. Those that have one: “{Grounds()}”");
    }

    /// In the list, what was pressed first is what is asked about, and the keyboard opens only a row that it went to. With `--pin`.
    static async Task Listed(MainWindow window, AppModel model)
    {
        var (home, viewer) = (Find<Home>(window).Single(), model.Viewer);
        ButtonBase RowOf(Device device) => Find<ButtonBase>(window).Single(button => NameOf(button) == device.Name);
        async Task Asked(Device device, string what)
        {
            await Until(viewer, () => viewer.Question != null && Find<TextBlock>(window).Any(text => text.Text == NameWords.Pin(device.Name)), $"No question for {device.Name}");
            Must(viewer.Opening == device.Id && viewer.Session == null, what);
            viewer.Cancel();
            await Until(viewer, () => !home.IsBusy, "Never cancelled");
            await Task.Delay(1500);
            Must(viewer.Session == null && viewer.Opening == null, "cancelled, nothing opens");
        }
        window.ComeForward();
        Press(window, "Show as list");
        await Task.Delay(1500);
        var (one, other) = (viewer.Devices[0], viewer.Devices[1]);
        // Both before anything on the screen could change.
        var (first, second) = (RowOf(other), RowOf(one));
        Press(first);
        Press(second);
        await Asked(other, "a row pressed right after another doesn't take its place, and the question names the first");
        RowOf(other).Focus(FocusState.Programmatic);
        await Key(window, Windows.System.VirtualKey.Enter);
        await Task.Delay(500);
        Must(viewer.Opening == null && home.IsList, "Enter opens no row that nobody went to with the keys");
        await Key(window, Windows.System.VirtualKey.Down);
        await Key(window, Windows.System.VirtualKey.Enter);
        await Asked(one, "the arrow goes to the first row, and Enter asks for that one");
    }

    /// A new computer is announced under one name and gives another one when it answers.
    static async Task Names(MainWindow window, AppModel model)
    {
        var (home, viewer) = (Find<Home>(window).Single(), model.Viewer);
        var fresh = viewer.Devices.First(device => !device.IsPaired);
        async Task Card(string picked, string called, string line, string what)
        {
            Announce(viewer, picked);
            await Until(viewer, () => viewer.Devices.Any(device => device.Id == fresh.Id && device.Name == picked), "Never announced");
            viewer.Open(viewer.Devices.First(device => device.Id == fresh.Id));
            bool Shows(string words) => Find<TextBlock>(window).Any(text => text.Text == words);
            await Until(viewer, () => viewer.CodeCheck != null && Shows(NameWords.Code(called)), "No code");
            Must(line == "" ? !Find<TextBlock>(window).Any(text => text.Text.StartsWith("You picked")) : Shows(line), what);
        }
        async Task No()
        {
            Press(window, "No");
            await Until(viewer, () => !home.IsBusy, "Never cancelled");
        }
        await Card(fresh.Name, fresh.Name, "", "the same name, nothing more to say");
        await No();
        viewer.Called = "Caf\u00E9";
        await Card("Cafe\u0301", "Caf\u00E9", "", "the same letters written in another way, nothing either");
        await No();
        viewer.Called = null;
        await Card("Office PC", fresh.Name, NameWords.Picked("Office PC", fresh.Name), "another name, and the card says both");
        Press(window, "Yes, pair");
        await Until(viewer, () => home.Device?.Name == fresh.Name, "Never the name it is saved under");
        await Until(viewer, () => viewer.Session != null, "Never open");
        Must(viewer.Session!.Name == fresh.Name, "once paired, it is open under the name it is saved under");
        viewer.Session!.Leave();
        await Until(viewer, () => !home.IsBusy, "Never closed");
        Must(viewer.Devices.Single(device => device.Id == fresh.Id) is { IsPaired: true } saved && saved.Name == fresh.Name, "and so it is on the list");
    }

    /// Cancel is pressed when a question is already on its way to the screen. With `--pin`.
    static async Task Cancelled(MainWindow window, AppModel model)
    {
        var (home, viewer) = (Find<Home>(window).Single(), model.Viewer);
        bool IsAsked() => viewer.Question != null || viewer.CodeCheck != null;
        foreach (var isPaired in (bool[])[false, true])
        {
            var (device, what) = (viewer.Devices.First(one => one.IsPaired == isPaired), isPaired ? "PIN" : "code");
            var (stepped, looked, appeared) = (0, false, false);
            viewer.Asking = () =>
            {
                stepped++;
                // Its turn comes right after the question's, before anything else that Cancel leads to.
                window.DispatcherQueue.TryEnqueue(() => (looked, appeared) = (true, IsAsked()));
                viewer.Cancel();
            };
            viewer.Open(device);
            await Until(viewer, () => looked && !home.IsBusy, $"Never cancelled before the {what}");
            await Task.Delay(500);
            Must(stepped == 1 && !appeared && !IsAsked(), $"cancelled just before the {what} is asked for, no question appears");
            Must(viewer.Session == null && viewer.Opening == null && viewer.Pressed == null && viewer.Problem == null, "nothing opens, and nothing is said");
            Must(viewer.Devices.Single(one => one.Id == device.Id).IsPaired == isPaired, "and nothing is paired by it");
            viewer.Asking = null;
            viewer.Open(viewer.Devices.Single(one => one.Id == device.Id));
            await Until(viewer, () => isPaired ? viewer.Question != null && Find<PinField>(window).Any() : viewer.CodeCheck != null && Find<TextBlock>(window).Any(text => text.Text == NameWords.Code(device.Name)), $"The {what} isn't asked for");
            Must(viewer.Opening == device.Id && viewer.Session == null, $"the next time it asks for the {what} as always");
            viewer.Cancel();
            await Until(viewer, () => !home.IsBusy, "Never cancelled");
        }
    }

    [LibraryImport("user32.dll")] private static partial void keybd_event(byte key, byte code, uint flags, nuint extra);

    static async Task Key(MainWindow window, Windows.System.VirtualKey key)
    {
        MustBeInFront(window.Handle);
        keybd_event((byte)key, 0, 0, 0);
        keybd_event((byte)key, 0, 2, 0);
        await Task.Delay(300);
    }

    /// What the page Help leads to, and nothing is added to it.
    static void Helps(MainWindow window)
    {
        foreach (var (name, page) in ((string, string)[])[("Contact support", Web.Support), ("Privacy", Web.Privacy), ("Developer", Web.Developer)])
        {
            Web.Asked = null;
            Press(window, name);
            Must(Web.Asked == page, $"“{name}” opens {page} in the browser");
            var row = Find<Button>(window).Single(button => NameOf(button) == name);
            Must(Microsoft.UI.Xaml.Automation.AutomationProperties.GetHelpText(row).EndsWith("Opens in your browser"), "a screen reader says so");
        }
        var version = Find<TextBlock>(window).Single(text => text.Text.StartsWith("Version "));
        var rows = (FrameworkElement)Find<Button>(window).Single(button => NameOf(button) == "Privacy");
        var middle = rows.TransformToVisual(window.Content).TransformPoint(new(rows.ActualWidth / 2, 0)).X;
        Must(Math.Abs(middle - ((FrameworkElement)window.Content).ActualWidth / 2) < 1, "the page is in the middle of the window");
        version.SelectAll();
        Must(version.SelectedText == version.Text && System.Text.RegularExpressions.Regex.IsMatch(version.Text, @"^Version \d+\.\d\d\.\d{4}$"), $"“{version.Text}” can be selected, and month and day have four digits");
        version.Select(version.ContentStart, version.ContentStart);
        Must(Says(window, "biskremer") && Says(window, "WhatsApp"), "the developer's name is there");
    }

    /// Narrower and narrower, until the first button leaves the bar.
    static async Task Narrow(MainWindow window, string name)
    {
        var scale = Native.GetDpiForWindow(window.Handle) / 96.0;
        ButtonBase? Bar(string part) => Find<ButtonBase>(window).SingleOrDefault(button => NameOf(button).StartsWith(part));
        async Task Resize(int width) { window.AppWindow.Resize(new((int)(width * scale), (int)(600 * scale))); await Task.Delay(200); }
        var presenter = (Microsoft.UI.Windowing.OverlappedPresenter)window.AppWindow.Presenter;
        presenter.PreferredMinimumWidth = null;
        var width = 820;
        await Resize(width);
        Must(Bar("Switch to") != null, "light or dark is in the bar");
        while (Bar("Switch to") != null)
        {
            if ((width -= 20) < 300) throw new InvalidOperationException("Light or dark never leaves the bar");
            await Resize(width);
        }
        Log($"light or dark leaves at {width}");
        foreach (var part in (string[])["Change look", "Help", "Settings"])
            Must(Bar(part) is { } button && button.TransformToVisual(window.Content).TransformPoint(new(0, 0)).X >= 0, $"“{part}” still has its place");
        await Picture(window, name);
        await Resize(820);
        Must(Bar("Switch to") != null, "with room it comes back");
    }

    /// The card with the code in the smallest window with text at 200 %: from the top, and then to the end with the keyboard.
    static async Task Large(MainWindow window, string name)
    {
        if (Theme.TextScale > 1.9) Log($"large text: from Windows, {Theme.TextScale:P0}");
        else
        {
            Log($"large text: set by the demo as Windows would at 200 %, because Windows says {Theme.TextScale:P0}");
            // Windows makes big letters grow less than small ones.
            foreach (var text in Find<TextBlock>(window).ToArray()) text.FontSize += Math.Max(18 - Math.E * Math.Log(text.FontSize), 0);
            await Task.Delay(700);
        }
        var root = (FrameworkElement)window.Content;
        var scroll = Find<ScrollViewer>(window).FirstOrDefault(one => one.ScrollableHeight > 1) ?? throw new InvalidOperationException("nothing to scroll");
        var refuse = Find<ButtonBase>(window).Single(button => NameOf(button) == "No");
        var end = refuse.TransformToVisual(root).TransformPoint(new(0, refuse.ActualHeight)).Y;
        Must(scroll.VerticalOffset == 0, "the card begins at the top");
        Must(end < root.ActualHeight, "both buttons are in the window");
        Must(scroll.Margin.Bottom >= 20 && Math.Abs(Ui.LastLine((Panel)scroll.Content, scroll.ViewportHeight + 1) - scroll.ViewportHeight) < 1.5, "the arrow has a place of its own, below a whole line");
        await Picture(window, name);
        await Key(window, Windows.System.VirtualKey.Tab);
        Must(ReferenceEquals(Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(root.XamlRoot), scroll), "the first Tab goes to the words");
        for (var i = 0; i < 6; i++) await Key(window, Windows.System.VirtualKey.PageDown);
        await Until(() => scroll.VerticalOffset >= scroll.ScrollableHeight - 1);
        await Picture(window, name + "-end");

        static async Task Until(Func<bool> isSo)
        {
            for (var i = 0; !isSo(); i++)
            {
                if (i > 60) throw new TimeoutException("The keyboard never reached the end of the words");
                await Task.Delay(50);
            }
            Log("ok: the keyboard reaches the end of the words");
        }
    }

    /// Whatever else happens after a computer was pressed, that one stays in front, and no other opens. With `--pin`, whose question waits.
    /// `isRemoved`: only that it is removed while the question is open, and is still nearby.
    static async Task Pressed(MainWindow window, AppModel model, bool isRemoved)
    {
        var (home, viewer) = (Find<Home>(window).Single(), model.Viewer);
        Task Until(Func<bool> isSo, string what) => Demo.Until(viewer, isSo, what);
        async Task Asked(Device device, string what)
        {
            await Until(() => viewer.Question != null && Find<PinField>(window).Any(), "No question");
            Must(viewer.Opening == device.Id && home.Device?.Id == device.Id && viewer.Session == null, what);
            // The page follows a moment after the list.
            await Until(() => Find<TextBlock>(window).Any(text => text.Text == NameWords.Pin(device.Name)), "The question names another computer");
            Log("ok: and the question names it");
        }
        // Until the page is the one of this computer again, with its button.
        async Task Ready(Device device, string name, string button = "Open") => await Until(() => !home.IsBusy && home.Device?.Id == device.Id && home.Device.Name == name
            && Find<TextBlock>(window).Any(text => text.Text == name) && Find<ButtonBase>(window).Any(part => part.IsEnabled && NameOf(part) == button), $"The page of {name} never came");
        async Task Type() { foreach (var digit in "246810") { Find<PinField>(window).Single().Press(digit); await Task.Delay(40); } }

        var (one, other) = (home.Device!, viewer.Devices.First(device => device.IsPaired && device.Id != home.Device!.Id));
        if (isRemoved)
        {
            Press(window, "Open");
            await Asked(one, "it asks");
            viewer.Remove(one);
            await Until(() => home.Device is { IsPaired: false }, "Never removed");
            await Asked(one, "removed and still nearby, it is still the one in front");
            await Type();
            await Ready(one, one.Name, "Pair");
            Must(viewer.Session == null && viewer.Problem?.Words == NameWords.Gone(one.Name), "it doesn't open, and is back as a new one");
            Press(window, "Pair");
            await Until(() => viewer.CodeCheck != null, "No code");
            Must(viewer.Opening == one.Id && viewer.Session == null, "from there it is only paired by comparing the code");
            viewer.Cancel();
            await Ready(one, one.Name, "Pair");
            Must(viewer.Session == null && viewer.Devices.Any(device => device.Id == one.Id && !device.IsPaired), "and cancelled, it stays new");
            return;
        }
        var beside = Find<Prop>(window).Single(prop => NameOf(prop) == other.Name);
        // Both before anything on the screen could change.
        Press(window, "Open");
        Press(beside);
        await Asked(one, "a computer pressed right after another doesn't take its place");
        Press(beside);
        await Task.Delay(300);
        await Asked(one, "nor one that is pressed while the question is open");
        var field = Find<PinField>(window).Single();
        ((HelloEvents)viewer).Asking(false);
        await Task.Delay(300);
        Must(viewer.Stage == OpeningStep.Pin && ReferenceEquals(Find<PinField>(window).SingleOrDefault(), field), "late news about Windows Hello doesn't take the question for the PIN away");
        viewer.Rename(one, "Zebra");
        await Task.Delay(300);
        Must(home.Device?.Name == one.Name, "renamed meanwhile, it keeps the name it was pressed under");
        await Asked(one, "and is still the one that is asked about");
        string? answered = null;
        viewer.Finished = host => answered = host.Id();
        await Type();
        await Until(() => viewer.Session != null, "Never open");
        Must(answered == one.Id && viewer.Session!.Name == one.Name && home.Device?.Id == one.Id, "and that one opens");
        viewer.Session!.Leave();
        await Ready(one, "Zebra");
        Log("ok: closed again, it has its new name");
        viewer.Rename(one, one.Name);
        await Ready(one, one.Name);

        var finished = false;
        viewer.Finished = _ => { finished = true; viewer.Cancel(); };
        Press(window, "Open");
        await Asked(one, "after that it asks again");
        await Type();
        await Until(() => finished && !home.IsBusy, "Never finished");
        viewer.Finished = null;
        await Ready(one, one.Name);
        Must(viewer.Session == null && viewer.Pressed == null && viewer.Problem == null, "cancelled when the engine was already done, nothing is shown");

        Nearby[] around = [.. viewer.Devices.Where(device => device.Address != null).Select(device => new Nearby(device.Id, device.Name, device.Look.Hint, device.Address!, device.Port))];
        var fresh = viewer.Devices.First(device => !device.IsPaired);
        viewer.Open(fresh);
        await Until(() => viewer.CodeCheck != null, "No code");
        ((NearbyEvents)viewer).Found([.. around.Select(computer => computer.Id == fresh.Id ? computer with { Name = "Zebra" } : computer)]);
        await Task.Delay(500);
        Must(home.Device is { } shown && shown.Id == fresh.Id && shown.Name == fresh.Name, "a new computer keeps the name it was pressed under");
        viewer.Cancel();
        await Ready(fresh, "Zebra", "Pair");
        ((NearbyEvents)viewer).Found(around);
        await Ready(fresh, fresh.Name, "Pair");

        Press(beside);
        await Ready(other, other.Name);
        Press(window, "Open");
        await Asked(other, "the other way round it is the other one");
        viewer.Cancel();
        await Ready(other, other.Name);
        Must(viewer.Session == null && viewer.Pressed == null, "cancelled, nothing opens");
        Press(window, "Open");
        await Asked(other, "and the next time it asks again");
        var paired = home.Device!;
        ((NearbyEvents)viewer).Found([]);
        viewer.Remove(other);
        await Task.Delay(500);
        await Asked(other, "gone from the list, it is still the one in front");
        await Type();
        await Until(() => !home.IsBusy && home.Device?.Id == one.Id, "Never given up");
        Must(viewer.Session == null && viewer.Problem?.Words == NameWords.Gone(paired.Name), "and as it was removed, it doesn't open");
        Must(viewer.Devices.All(device => device.Id != other.Id) && home.Device?.Id == one.Id, "then it is gone");
        viewer.Open(paired);
        Must(viewer.Opening == null && viewer.Problem?.Words == NameWords.Gone(paired.Name), "a computer that isn't paired any more doesn't open");

        ((NearbyEvents)viewer).Found([.. around.Where(computer => computer.Id == one.Id)]);
        await Until(() => home.Device is { IsReachable: true }, "Never there again");
        var prepared = false;
        viewer.Preparing = () => { prepared = true; viewer.Remove(one); };
        viewer.Open(home.Device!);
        await Until(() => prepared && !home.IsBusy, "Never given up");
        viewer.Preparing = null;
        Must(viewer.Session == null && viewer.Question == null && viewer.Problem?.Words == NameWords.Gone(one.Name), "removed while the key is being made, it doesn't open either, and the page says why");
    }

    /// On the page that asks for a yes to a new device: no key answers, and nothing reaches what is behind.
    static async Task Covered(MainWindow window, AppModel model)
    {
        var (home, behind) = (Find<Home>(window).Single(), Find<Cover>(window).Single());
        bool IsOnPage() => Ui.InFront is { } front && Ui.IsInside(Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(window.Content.XamlRoot) as DependencyObject, front);
        int Read() => FrameworkElementAutomationPeer.CreatePeerForElement(behind).GetChildren()?.Count ?? 0;
        window.ComeForward();
        await Task.Delay(700);
        var before = (model.Account!.State, window.Page, home.Device?.Id, Theme.IsDark);
        Must(IsOnPage(), "the keyboard is on the page");
        foreach (var key in (Windows.System.VirtualKey[])[Windows.System.VirtualKey.Enter, Windows.System.VirtualKey.Escape, Windows.System.VirtualKey.Left, Windows.System.VirtualKey.Right, Windows.System.VirtualKey.Up, Windows.System.VirtualKey.Down])
        {
            await Key(window, key);
            Must(IsOnPage() && before == (model.Account.State, window.Page, home.Device?.Id, Theme.IsDark) && model.Viewer.Opening == null, $"{key} changes nothing (on the page: {IsOnPage()}, {window.Page}, {home.Device?.Id}, opening: {model.Viewer.Opening})");
        }
        for (var i = 0; i < 8; i++)
        {
            await Key(window, Windows.System.VirtualKey.Tab);
            Must(IsOnPage(), "Tab stays on the page");
        }
        Must(behind.IsCovered && Read() == 0, "a screen reader finds nothing behind it");
        Press(window, "No");
        await Task.Delay(900);
        Must(!behind.IsCovered && Read() > 0 && Ui.InFront == null, "and everything again after the answer");
    }

    /// The same for a card: only Esc means its "Cancel".
    static async Task CoveredByCard(MainWindow window, AppModel model)
    {
        var (home, behind, isDone) = (Find<Home>(window).Single(), Find<Cover>(window).Single(), false);
        bool IsOnCard() => Ui.InFront is { } front && Ui.IsInside(Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(window.Content.XamlRoot) as DependencyObject, front);
        int Read() => FrameworkElementAutomationPeer.CreatePeerForElement(behind).GetChildren()?.Count ?? 0;
        window.ComeForward();
        await Task.Delay(700);
        // The keyboard is on a button that would open a computer.
        window.UsesKeyboard = true;
        Find<Button>(window).First(button => NameOf(button) == "Open").Focus(FocusState.Keyboard);
        window.Confirm("Remove Studio PC?", "To open it again, pair with it again.", "Remove", () => isDone = true);
        await Task.Delay(700);
        var before = (window.Page, home.Device?.Id, Theme.IsDark);
        bool IsAsBefore() => IsOnCard() && !isDone && before == (window.Page, home.Device?.Id, Theme.IsDark) && model.Viewer.Opening == null;
        Must(IsOnCard(), "the keyboard is on the card");
        foreach (var key in (Windows.System.VirtualKey[])[Windows.System.VirtualKey.Enter, Windows.System.VirtualKey.Space, Windows.System.VirtualKey.Left, Windows.System.VirtualKey.Right, Windows.System.VirtualKey.Up, Windows.System.VirtualKey.Down])
        {
            await Key(window, key);
            Must(IsAsBefore(), $"{key} changes nothing (on the card: {IsOnCard()}, done: {isDone}, {window.Page}, {home.Device?.Id}, opening: {model.Viewer.Opening})");
        }
        for (var i = 0; i < 5; i++)
        {
            await Key(window, Windows.System.VirtualKey.Tab);
            Must(IsAsBefore(), "Tab stays on the card");
        }
        Must(behind.IsCovered && Read() == 0, "a screen reader finds nothing behind it");
        await Key(window, Windows.System.VirtualKey.Escape);
        await Task.Delay(600);
        Must(!isDone && Ui.InFront == null && !behind.IsCovered && Read() > 0 && model.Viewer.Opening == null, "Esc cancels, and everything is there again");
    }

    /// A page comes while a computer is open and a key is held there.
    static async Task OverOpen(MainWindow window, AppModel model)
    {
        // With their scan codes, or they mean nothing to the other computer.
        void Send(byte key, byte code, bool down)
        {
            MustBeInFront(window.Handle);
            keybd_event(key, code, down ? 0u : 2u, 0);
        }
        async Task Tap(byte key, byte code) { Send(key, code, true); Send(key, code, false); await Task.Delay(300); }
        string Heard() => string.Join(", ", EngineTools.DemoHeard());
        window.ComeForward();
        await Task.Delay(700);
        Heard();
        Send(0x11, 0x1D, true);
        await Task.Delay(500);
        var heard = Heard();
        Must(heard.Contains("key E0 down"), $"Control goes to the open computer: {heard}");
        model.Account!.PretendTo(Account("approve"));
        await Task.Delay(1000);
        heard = Heard();
        Must(heard.Contains("release all"), $"when a page asks, nothing stays pressed there: {heard}");
        Send(0x11, 0x1D, false);
        await Tap(0x41, 0x1E);
        await Tap(0x0D, 0x1C);
        heard = Heard();
        Must(heard == "" && model.Account.State.Request != null && model.Viewer.Session != null, $"no key goes there, and none answers by itself: {heard}");
        bool IsOnNo() => Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(window.Content.XamlRoot) is Button button && NameOf(button) == "No";
        for (var i = 0; i < 4 && !IsOnNo(); i++) await Tap(0x09, 0x0F);
        Must(IsOnNo(), "Tab reaches the answers");
        await Tap(0x20, 0x39);
        await Task.Delay(900);
        Must(model.Account.State.Request == null && Ui.InFront == null && Heard() == "", "and the space bar gives one");
        await Tap(0x41, 0x1E);
        heard = Heard();
        Must(heard.Contains("key 04 down") && heard.Contains("key 04 up"), $"after that the keys go to the open computer again: {heard}");
    }

    static async Task Held(MainWindow window, AppModel model)
    {
        var host = model.Host;
        Must(host.IsChosen && !host.IsOn && host.Trouble == HostWords.SignIn, "without the account this PC can't be opened, and says why");
        // Windows Hello would wait for an answer now.
        Owner = new TaskCompletionSource<string?>().Task;
        await host.SetOn(false);
        Must(!host.IsChosen && host.Trouble == null, "it can be turned off");
        await host.SetOn(true);
        Must(!host.IsAsking && !host.IsChosen && !host.IsOn && host.Note == HostWords.SignIn, "but not on: it says the same, and Windows Hello doesn't ask");
        await Task.Delay(500);
        Must(Says(window, HostWords.SignIn), "that is on the screen");
        // As it was, and then the account is there.
        model.Settings.HostEnabled = true;
        host.StartIfEnabled();
        Must(!host.IsOn && host.Trouble == HostWords.SignIn, "a start changes nothing");
        model.Account!.PretendTo(Account("devices"));
        await Task.Delay(700);
        Must(host.IsChosen && host.IsOn && host.Trouble == null && host.Note == null, "signed in, it can be opened again");
        Owner = null;
    }

    /// "Turn on" of the first start: while Windows Hello asks, and after a no, nothing is on and nothing is kept.
    static async Task TurnOn(MainWindow window, AppModel model, string look)
    {
        var (host, settings) = (model.Host, model.Settings);
        bool IsOff() => !host.IsChosen && !host.IsOn && !settings.HostEnabled && !settings.WasAsked && model.First == FirstPage.Question;
        bool CanPress(string name) => Find<ButtonBase>(window).Any(button => button.IsEnabled && NameOf(button) == name);
        Must(IsOff() && CanPress("Turn on") && CanPress("Not now"), "it asks, and this PC can't be opened");
        var answer = new TaskCompletionSource<string?>();
        Owner = answer.Task;
        Press(window, "Turn on");
        await Task.Delay(700);
        Must(host.IsAsking && IsOff(), "while Windows Hello asks, nothing is on and nothing is saved");
        Must(Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(window.Content.XamlRoot) is OpenThisPcWords, "the keyboard stays on the page");
        Must(!CanPress("Turn on") && !CanPress("Not now"), "and neither button can be pressed");
        await Picture(window, $"first-asking-{look}");
        answer.SetResult("");
        await Task.Delay(700);
        Must(!host.IsAsking && IsOff() && CanPress("Turn on") && CanPress("Not now"), "after a no everything is as before");
        Owner = Task.FromResult<string?>(AppModel.SetUpHello);
        Press(window, "Turn on");
        await Task.Delay(700);
        Must(IsOff() && Says(window, AppModel.SetUpHello) && CanPress("Not now"), "without Windows Hello it says what to do, and one can still go on");
        await Picture(window, $"first-no-hello-{look}");
        Owner = null;
        Press(window, "Turn on");
        await Task.Delay(1000);
        Must(host.IsChosen && host.IsOn && settings.WasAsked && model.First == null && Says(window, "This PC is ready"), "after the yes this PC is ready, and it never asks again");
    }

    /// The parts without a screen of their own.
    /// Windows Hello's answer, when it should take a while, and why this PC can't be opened.
    public static Task<string?>? Owner { get; private set; }
    public static string? HostProblem { get; private set; }

    static async Task Check(AppModel model)
    {
        Must(ClipboardText.Write("one\ntwo", isSecret: false) && ClipboardText.TryRead(out var text) && text == "one\ntwo", "copied text comes back with the same lines");
        Must(ClipboardText.Write("secret", isSecret: true) && ClipboardText.TryRead(out text) && text == null, "text marked as secret is never read");
        var (isLocked, sent) = ((bool?)false, new List<string>());
        var sync = new ClipboardSync(Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread(), sendsCurrent: false, () => true, sent.Add, files => sent.Add($"{files.Length} files"), () => isLocked);
        isLocked = true;
        Must(ClipboardText.Write("while locked", isSecret: false), "something is copied while this PC is locked");
        await Task.Delay(1000);
        isLocked = null;
        Must(ClipboardText.Write("no answer", isSecret: false), "and once more while Windows doesn't say");
        await Task.Delay(1000);
        isLocked = false;
        await Task.Delay(1000);
        Must(sent is ["0 files", "0 files"], $"it isn't sent, also not after unlocking ({string.Join(", ", sent)})");
        Must(ClipboardText.Write("unlocked", isSecret: false), "something is copied after that");
        await Task.Delay(1000);
        sync.Stop();
        Must(sent is ["0 files", "0 files", "0 files", "unlocked"], $"and that is sent ({string.Join(", ", sent)})");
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
            Must(Settings.Read(file) is { IdleMinutes: 0, HostEnabled: false }, $"a broken settings file starts over, and this PC can't be opened: {broken}");
        }
        foreach (var (before, now) in ((int, int)[])[(15, 0), (0, 0), (5, 5), (60, 60)])
        {
            File.WriteAllText(file, $"{{\"IdleMinutes\":{before},\"HostEnabled\":true}}");
            Must(Settings.Read(file) is { HostEnabled: true } earlier && earlier.IdleMinutes == now, $"the old default is never now, and a choice stays: {before}");
        }
        Must(Settings.Read(file) is var chosen && chosen.TryIdleMinutes(15) && Settings.Read(file).IdleMinutes == 15, "who chooses 15 minutes now keeps them");
        File.WriteAllText(file, """{"HostEnabled":true}""");
        Must(Settings.Read(file).IdleMinutes == 0, "without a choice it is never");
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

    /// The computer that faces you stands above the question, and doesn't touch it.
    static void Apart(MainWindow window)
    {
        var home = Find<Home>(window).Single();
        var computer = ((Canvas)home.Children[0]).Children.OfType<Prop>().Single(prop => Canvas.GetZIndex(prop) == 1);
        var title = Find<TextBlock>(window).Single(text => text.Text == NameWords.Pin(home.Device!.Name));
        // Where every one of them stands once it has turned.
        var foot = computer.TransformToVisual(home).TransformPoint(new(0, computer.ActualHeight * 0.88)).Y;
        var top = title.TransformToVisual(home).TransformPoint(new(0, 0)).Y;
        Log($"in {home.ActualWidth:0} x {home.ActualHeight:0} the computer stands at {foot:0}, and the question begins at {top:0}");
        Must(foot + 8 <= top, "the computer stands above the question");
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

    struct Corner { public int X, Y; }
    [LibraryImport("dwmapi.dll")] private static partial int DwmSetWindowAttribute(nint window, int what, ref int value, int size);
    [LibraryImport("user32.dll")] private static partial int ClientToScreen(nint window, ref Corner corner);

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
