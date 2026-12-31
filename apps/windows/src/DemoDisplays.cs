#if DEMO
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls.Primitives;
using Tiptop.Engine;

namespace Tiptop;

/// Several displays, with the real mouse and real keys.
static partial class Demo
{
    /// Which displays the pretend computers have from now on, the main one first: "1,2,3". After a stroke those without a picture: "1,2/2".
    static void Desk(string value)
    {
        static uint[] Numbers(string all) => [.. all.Split(',', StringSplitOptions.RemoveEmptyEntries).Select(uint.Parse)];
        var parts = value.Split('/');
        EngineTools.DemoDisplays(Numbers(parts[0]), parts.Length > 1 ? Numbers(parts[1]) : []);
    }

    /// Presses the picture of this one in the list of shortcuts, which shows.
    static async Task Picks(MainWindow window, AppModel model, int number)
    {
        var displays = model.Viewer.Session!.Displays;
        var picture = Find<ButtonBase>(Find<ShortcutRow>(window).Single()).Single(button => NameOf(button) == DisplayShapes.Spoken(number));
        var at = picture.TransformToVisual(window.Content).TransformPoint(new(picture.ActualWidth / 2, picture.ActualHeight / 2));
        await Click(window, at.X, at.Y);
        await Until(model.Viewer, () => displays.Shown == displays.List[number - 1].Id, "A press on its picture never brought it");
    }

    /// In the bar and in Controls. Starts with all three, on the first, and ends with one.
    static async Task Displays(MainWindow window, AppModel model, string look)
    {
        const string click = "button 0 down x1 held 0, button 0 up x1 held 0", hint = "Click where you want to type";
        const byte letterA = 0x41, three = 0x33;
        var session = model.Viewer.Session!;
        var view = Find<SessionView>(window).Single();
        var (wide, high) = (view.ActualWidth, view.ActualHeight);
        bool IsOpen() => Find<SessionControls>(window).Any();
        bool HasNext() => Find<ButtonBase>(window).Any(button => NameOf(button) == "Next display" && button.ActualWidth > 0 && button.Visibility == Visibility.Visible);
        int Shapes() => Find<DisplayPicker>(window).SingleOrDefault() is { Visibility: Visibility.Visible } picker ? Find<ButtonBase>(picker).Count() : 0;
        Task Wide(double width, string what) => Until(model.Viewer, () => session.Size.Width == width, what);
        Task Letter() => Strike(window, (letterA, 0x1E, true), (letterA, 0x1E, false));
        // Clicks go out until it isn't the old one any more.
        bool Presses() => Heard().Contains(" down ");

        window.ComeForward();
        await Mouse(window, wide / 2, high / 2);
        await Task.Delay(700);
        Heard();
        Must(HasNext() && session.Size.Width == 1600, "with three displays there is a button to the next one, and it begins with the main one");
        await Picture(window, "displays-bar-" + look);
        await Letter();
        Must(Heard().Contains("key 04 down"), "typing goes there at once");

        Press(window, "Controls");
        await Task.Delay(700);
        Must(Shapes() == 3, "Controls shows a shape for each");
        bool Has(params uint[] displays) => ((uint[])[1, 2, 3]).All(one => displays.Contains(one) == (session.Displays.List.Count >= one && session.Pictures.Of(session.Displays.List[(int)one - 1].Id) != null));
        await Until(model.Viewer, () => Has(1, 2, 3), "The small pictures never came");
        await Task.Delay(500);
        await Picture(window, "displays-controls-" + look);
        session.ZoomTo(2, 0, 0);
        await Strike(window, (three, 0x04, true), (three, 0x04, false));
        await Wide(720, "The third one never came");
        await Task.Delay(700);
        Must(!IsOpen() && session.Zoom == 1, "the key 3 closes Controls and shows the third one, all of it");
        Must(!Presses(), "and the 3 doesn't go there");
        await Letter();
        Must(!Presses() && Says(window, hint), "typing waits for a click, and says so");
        await Picture(window, "displays-type-" + look);
        await Click(window, wide / 2, high / 2);
        Must(Heard().EndsWith(click) && !Says(window, hint), "a click there goes through, and the words are gone");
        await Letter();
        Must(Heard().Contains("key 04 down"), "from then on typing goes there");

        // Everything held is let go, also what the hand still holds.
        await Mouse(window, wide / 2, high / 2, (0x2, 0));
        await Strike(window, (letterA, 0x1E, true));
        Must(Heard() is var held && held.Contains("button 0 down") && held.Contains("key 04 down"), "a button and a key are held there");
        view.NextDisplay();
        await Wide(1600, "After the last one the first never came");
        await Task.Delay(500);
        await Mouse(window, wide / 2 + 20, high / 2, (0x4, 0));
        await Strike(window, (letterA, 0x1E, false));
        Must(Heard() is var after && after.StartsWith("release all") && !after.Contains(" down "), "after the last one comes the first, and everything is let go before");

        Desk("1,2,3/2");
        view.NextDisplay();
        await Click(window, wide / 2, high / 2);
        Must(!Presses(), "while it changes, a click goes nowhere");
        await Until(model.Viewer, () => session.Displays.SlowNumber == 2, "It never said for which one it waits");
        await Picture(window, "displays-wait-" + look);
        await Until(model.Viewer, () => Says(window, "Can’t show Display 2"), "It never gave up");
        await Task.Delay(500);
        Must(session.Displays.SlowNumber == null && session.Size.Width == 1600 && !Presses(), "it stays on the old one, and the click doesn't come late");
        await Picture(window, "displays-failed-" + look);
        await Click(window, wide / 2, high / 2);
        Must(Heard().EndsWith(click), "there clicks go through again");
        // Pressed twice it goes one further, past the one without a picture.
        view.NextDisplay();
        view.NextDisplay();
        await Wide(720, "Pressed twice, it never went one further");
        view.ShowDisplay(1);
        await Wide(1600, "1 never came");
        Must(Has(), "with Controls closed, no small picture is kept");
        Press(window, "Controls");
        await Until(model.Viewer, () => Has(1, 3), "The small pictures never came again");
        await Task.Delay(3000);
        Must(Shapes() == 3 && Has(1, 3), "a display without a picture has only its number");
        await Picture(window, "displays-one-dark-" + look);
        var other = new Window { Content = new Microsoft.UI.Xaml.Controls.Grid() };
        other.Activate();
        Native.SetForegroundWindow(WinRT.Interop.WindowNative.GetWindowHandle(other));
        await Until(model.Viewer, () => Has(), "With another window in front, small pictures are still there");
        other.Close();
        window.ComeForward();
        await Until(model.Viewer, () => Has(1, 3), "Back in front, the small pictures never came");
        Must(IsOpen(), "Controls is still open meanwhile");
        await Click(window, 60, high / 2);
        Must(!IsOpen() && Has(), "closed again, they are gone");
        await Task.Delay(300);
        Heard();
        await Letter();
        Must(Heard().Contains("key 04 down"), "back where the last click was, typing needs none");

        Desk("1,2,3");
        await Strike(window, Own(true), (0x44, 0x20, true), (0x44, 0x20, false), Own(false));
        await Wide(1280, "The shortcut D never brought the next one");
        await Strike(window, Own(true));
        Must(Find<ShortcutRow>(window).SingleOrDefault() is { } row && Find<ButtonBase>(row).Count(button => NameOf(button).StartsWith("Display ")) == 3, "the list of shortcuts has their pictures too");
        await Until(model.Viewer, () => Has(1, 2, 3), "The list never got its small pictures");
        await Task.Delay(500);
        await Picture(window, "displays-shortcuts-" + look);
        await Strike(window, (three, 0x04, true), (three, 0x04, false));
        await Wide(720, "The 3 in the list never brought the third one");
        await Strike(window, Own(false));
        Must(!Find<ShortcutRow>(window).Any() && !Heard().Contains("key "), "then the list is gone, and none of these keys went there");
        view.ShowDisplay(1);
        await Wide(1600, "1 never came");
        await Click(window, wide / 2, high / 2);
        Heard();
        // Held all the time, first quicker than the pictures come.
        await Strike(window, Own(true), (0x44, 0x20, true), (0x44, 0x20, false), (0x44, 0x20, true), (0x44, 0x20, false));
        await Wide(720, "D twice never went two further");
        await Strike(window, (0x44, 0x20, true), (0x44, 0x20, false));
        await Wide(1600, "D once more never went back to the first");
        await Strike(window, (0x32, 0x03, true), (0x32, 0x03, false));
        await Wide(1280, "The 2 never brought the second one");
        await Strike(window, Own(false));
        Must(!Heard().Contains("key "), "with our key held each one changes the display, and nothing is typed there");
        view.ShowDisplay(1);
        await Wide(1600, "1 never came back");
        await Shortcut(window);
        Must(IsOpen(), "Controls opens from the keyboard");
        await Strike(window, (0x09, 0x0F, true), (0x09, 0x0F, false));
        await Picture(window, "displays-ring-" + look);
        await Strike(window, (0x25, 0x4B, true), (0x25, 0x4B, false));
        await Picture(window, "displays-ring-beside-" + look);
        await Strike(window, (0x0D, 0x1C, true), (0x0D, 0x1C, false));
        await Wide(1280, "Tab, the left arrow and Enter never chose the one on the left");
        Must(!IsOpen() && Heard() is var there && !there.Contains("key 2") && !there.Contains("key 5"), "and those keys stay here");
        Press(window, "Controls");
        await Task.Delay(700);
        Desk("1,3");
        await Until(model.Viewer, () => Shapes() == 2, "The shape of the unplugged one never went");
        await Until(model.Viewer, () => session.Size.Width == 1600 && Says(window, "Display 2 was disconnected"), "The main one never came by itself");
        await Task.Delay(500);
        Must(IsOpen(), "the panel stays open meanwhile");
        await Picture(window, "displays-gone-" + look);
        await Task.Delay(4500);
        Must(!Says(window, "Display 2 was disconnected"), "it is said for four seconds");
        Press(window, "Controls");
        Desk("1");
        await Until(model.Viewer, () => !HasNext() && Shapes() == 0, "With one display something about displays is still there");
        if (IsOpen()) await Click(window, 60, high / 2);
        Heard();
        await Letter();
        Must(Heard().Contains("key 04 down"), "with one left, typing goes on without a click");
    }

    /// The small controls with several displays. Starts with two.
    static async Task Pill(MainWindow window, AppModel model, string look)
    {
        var session = model.Viewer.Session!;
        var view = Find<SessionView>(window).Single();
        var (wide, high) = (view.ActualWidth, view.ActualHeight);
        SmallButton Pill() => Find<SmallButton>(window).Single();
        const double y = 24;
        async Task Drag(double from, double to) { await Mouse(window, from, y, (0x2, 0)); await Mouse(window, (from + to) / 2, y + 30); await Mouse(window, to, y, (0x4, 0)); await Task.Delay(500); }

        window.ComeForward();
        await Mouse(window, wide / 2, high / 2);
        await Task.Delay(700);
        Must(Pill().ActualWidth == 72 && Math.Abs(Pill().Middle - wide / 2) < 1, "with two displays it is a pill in the middle");
        await Picture(window, "small-displays-" + look);
        // From the left sign, and nothing is pressed by that.
        await Drag(wide / 2 - 18, wide / 2 - 218);
        Must(Math.Abs(Pill().Middle - wide / 2 + 200) < 2 && session.Size.Width == 1600 && !Find<SessionControls>(window).Any(), "it is dragged as one, also by its left sign");
        var at = Pill().Middle;
        await Click(window, at - 18, y);
        await Until(model.Viewer, () => session.Size.Width == 1280, "The left sign never brought the next one");
        await Letter();
        Must(Find<ButtonBase>(Pill()).All(button => Microsoft.UI.Xaml.Controls.ToolTipService.GetToolTip(button) == null), "nothing covers the words below it");
        await Picture(window, "small-displays-type-" + look);
        await Click(window, at + 18, y);
        Must(Find<SessionControls>(window).Any(), "the right sign opens Controls");
        await Picture(window, "small-displays-controls-" + look);
        await Click(window, 60, high / 2);
        Desk("1");
        await Until(model.Viewer, () => Pill().ActualWidth == 32, "With one display it never became round again");
        Must(Math.Abs(Pill().Middle - at) < 1, "and its middle stays where it is");
        // The other computer waits a moment, in case it comes again.
        await Until(model.Viewer, () => session.Size.Width == 1600, "The main one never came by itself");
        Desk("1,2");
        await Until(model.Viewer, () => Pill().ActualWidth == 72, "It never became a pill again");
        Must(Math.Abs(Pill().Middle - at) < 1, "also the other way round");
        // 44 for a finger, and the pill is 32 high.
        await Touch(window, [(0, at - 20, 44), (0.06, at - 20, 44)]);
        await Until(model.Viewer, () => session.Size.Width == 1280, "A finger a little below the left sign never brought the next one");
        Must(!Heard().Contains(" down ") && !Find<SessionControls>(window).Any(), "and it is no click there");
        await Task.Delay(500);
        Must(Pill().ActualWidth == 88, "for a finger it is larger");
        await Picture(window, "small-displays-touch-" + look);
        await Touch(window, [(0, at + 20, 46), (0.06, at + 20, 46)]);
        await Task.Delay(700);
        Must(Find<SessionControls>(window).Any() && !Heard().Contains(" down "), "and beside the right sign it opens Controls");
        Press(window, "Tips");
        await Task.Delay(700);
        await Picture(window, "small-displays-tips-" + look);
        await Click(window, 60, high / 2);
        Desk("1,2/1");
        view.NextDisplay();
        await Until(model.Viewer, () => Says(window, "Can’t show Display 1"), "It never gave up");
        await Task.Delay(300);
        await Picture(window, "small-displays-failed-" + look);
        Desk("1,3");
        await Until(model.Viewer, () => Says(window, "Display 2 was disconnected"), "It never said that it is gone");
        await Task.Delay(300);
        await Picture(window, "small-displays-gone-" + look);

        Task Letter() => Strike(window, (0x41, 0x1E, true), (0x41, 0x1E, false));
    }
}
#endif
