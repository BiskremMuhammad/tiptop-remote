using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage.Pickers;
using WinRT;

namespace Tiptop;

/// Inside another computer: its screen, and a bar to leave it.
sealed partial class SessionView : Grid
{
    const double BarHeight = 48;
    /// The mouse's third button.
    const byte Wheel = 2;
    readonly RemoteSession session;
    readonly MainWindow window;
    readonly nint handle;
    readonly SwapChainPanel panel = new();
    readonly Grid bar = new() { Height = BarHeight, VerticalAlignment = VerticalAlignment.Top, Background = Theme.Base };
    /// Nothing while all is well.
    readonly TextBlock status = Ui.Line("", 13, Theme.Soft);
    readonly Button full, tune, next, leave;
    /// On the icon of Controls: files wait there. In the design it is 8 wide, with a ring of 2 around it.
    readonly Ellipse dot = new() { Width = 12, Height = 12, Fill = Theme.Accent, Stroke = Theme.Base, StrokeThickness = 2, Margin = new Thickness(0, 1, 3, 0), Opacity = 0, IsHitTestVisible = false };
    bool hasDot;
    SessionControls? controls;
    SessionTips? tips;
    readonly ColumnDefinition captions = new();
    readonly TextBlock name;
    readonly StackPanel right;
    /// What moves the window.
    readonly Border drag = new() { Background = Theme.Clear };
    /// About files: in the bar, or over the picture while there is no bar.
    readonly Border files = new() { VerticalAlignment = VerticalAlignment.Center };
    /// The bar or this. Kept here, because `Parent` is empty once the page is gone, while they are still in there.
    Panel? filesPlace;
    object? shownFiles;
    ProgressRing? moving;
    /// Counts clicks: which button, when, where, and how many so far.
    (byte Button, ulong Time, Windows.Foundation.Point At, uint Count) last;
    /// The buttons that are down there. Only those are released there: not the one that closed something in front of the picture.
    readonly HashSet<byte> pressed = [];
    /// The buttons that a finger on the mouse still holds, whether they are down there or were let go for them.
    readonly HashSet<byte> inHand = [];
    readonly Zooming zooming = new();
    readonly WheelDrag wheelDrag = new();
    /// It closed the tips, with the Windows key held.
    bool hasIdleWheel;
    /// Where the mouse is over the picture. Close to an edge it pushes a zoomed picture that way.
    Windows.Foundation.Point? mouse;
    bool isGliding;
    long glided;

    public SessionView(RemoteSession session, MainWindow window, nint handle)
    {
        (this.session, this.window, this.handle) = (session, window, handle);
        Background = Theme.Black;
        // Whatever in the bar is pressed also closes the tips.
        full = Ui.Quiet("Full screen", () => { CloseTips(seen: true); window.ToggleFullScreen(); });
        tune = Ui.Quiet("", () => OpenControls(byKeyboard: false)).Named("Controls");
        (tune.Content, tune.Width, tune.Padding) = (new FontIcon { Glyph = "\uE9E9", FontSize = 18 }, 38, new Thickness(0));
        next = Ui.Quiet("", NextDisplay).Named("Next display");
        (next.Content, next.Width, next.Padding, next.Visibility) = (new FontIcon { Glyph = SmallButton.NextSign, FontSize = 18 }, 38, new Thickness(0), Visibility.Collapsed);
        // Like something pressed, as long as its panel is open.
        tune.PointerExited += (_, _) => ShowIcon();
        dot.With(across: HorizontalAlignment.Right, down: VerticalAlignment.Top);
        name = Ui.Line(session.Name, 13, null, FontWeights.SemiBold).With(across: HorizontalAlignment.Center);
        right = Ui.Across(4, status.With(new Thickness(0, 0, 6, 0)), next, new Grid { Children = { tune, dot } }, full, leave = Ui.Quiet("Leave", () => { CloseTips(seen: true); session.Leave(); })).With(down: VerticalAlignment.Center);
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bar.ColumnDefinitions.Add(captions);
        SetColumnSpan(name, 4);
        name.IsHitTestVisible = false;
        // Not over the files: what drags the window can't be clicked.
        SetColumn(drag, 1);
        SetColumn(right, 2);
        foreach (var part in (UIElement[])[drag, name, right]) bar.Children.Add(part);
        Children.Add(panel);
        MakeFingers();
        MakeDisplays();
        Children.Add(bar);
        MakeSmall();
        foreach (var part in (FrameworkElement[])[bar, right, files]) part.SizeChanged += (_, _) => FitBar();

        Loaded += (_, _) =>
        {
            window.DragBy(drag);
            window.AppWindow.Changed += WindowChanged;
            window.Activated += Activated;
            window.Front.Changed += ShowPictures;
            window.FingersChanged += ShowRound;
            session.Changed += ShowStatus;
            session.Files.Changed += ShowFiles;
            session.ControlsAsked += ByShortcut;
            session.ShortcutPressed += ByKey;
            session.ListAsked += ShowList;
            ShowHints();
            panel.CompositionScaleChanged += (_, _) => Fit();
            Place();
            Fit();
            // It may have been slow already before there was a picture.
            ShowStatus();
        };
        Unloaded += (_, _) =>
        {
            window.AppWindow.Changed -= WindowChanged;
            window.Activated -= Activated;
            window.Front.Changed -= ShowPictures;
            window.FingersChanged -= ShowRound;
            // What is said about files goes away by itself, also after they left.
            session.Changed -= ShowStatus;
            session.Files.Changed -= ShowFiles;
            session.ControlsAsked -= ByShortcut;
            session.ShortcutPressed -= ByKey;
            session.ListAsked -= ShowList;
            session.Pictures.Show(false);
            StopGliding();
            ForgetFingers();
            window.DragBy(null);
        };
        panel.SizeChanged += (_, _) => Fit();
        // Every key: the hook gives them all to this window while the tips show.
        PreviewKeyDown += (_, e) =>
        {
            // The one that closed them may still be held. It presses nothing in the bar.
            if (tips == null) { if (controls == null && e.KeyStatus.WasKeyDown) e.Handled = true; return; }
            e.Handled = true;
            // Ctrl alone doesn't close them, or the letter after it would do something over there.
            if (e.Key is Windows.System.VirtualKey.Control or Windows.System.VirtualKey.Shift or Windows.System.VirtualKey.Menu or Windows.System.VirtualKey.LeftWindows or Windows.System.VirtualKey.RightWindows) return;
            CloseTips(seen: true);
        };
        Listen();
        TakeFiles();
    }

    void ShowStatus()
    {
        var words = session.IsSlow ? "Slow connection" : "";
        if (status.Text == words) return;
        status.Text = words;
        SaySlow(session.IsSlow);
        if (words == "") return;
        Motion.To(status, "Opacity", 1, Motion.Quick, start: 0);
        Ui.Say(status, words);
    }

    // MARK: Controls

    void ByShortcut() => OpenControls(byKeyboard: true);

    void OpenControls(bool byKeyboard)
    {
        // Before the picture is there, nobody sees what it belongs to. A question goes first.
        if (controls != null || !IsHitTestVisible || Ui.InFront != null) return;
        // First, so that no key gets there in between.
        session.HasControls = true;
        HideList(fades: true);
        CloseTips(seen: true);
        ForgetButtons();
        ForgetFingers();
        // The window hasn't heard of the shortcut's keys, and shows no ring before somebody uses the keyboard.
        if (byKeyboard) window.UsesKeyboard = true;
        // Of the round button, unless the bar was there already.
        double? middle = HasBar ? null : round?.Middle;
        controls = new(session, window, byKeyboard, window.UsesFingers && !byKeyboard, OwnKeyName, CloseControls, Choose, ZoomTo, () => ShowTips(Kind), ShowDisplay) { Below = middle };
        controls.Place(captions.Width.Value);
        ShowBar();
        Children.Add(controls);
        ShowPictures();
        Motion.To(controls, "Opacity", 1, Motion.Soon, start: 0);
        ShowIcon();
    }

    /// The small ones of the displays are there only while somebody may look at them.
    void ShowPictures() => session.Pictures.Show(window.Front.Is && (controls != null || list != null || fading != null));

    void CloseControls()
    {
        if (controls == null) return;
        controls.IsOpen = false;
        Children.Remove(controls);
        controls = null;
        ShowPictures();
        ShowIcon();
        isPushed = false;
        // Back to where it came from, for a screen reader. Without the ring: the keys are the other computer's again.
        Return();
        session.HasControls = false;
        // It may have been chosen just now what fingers do.
        PlaceArrow();
        Arrive();
    }

    void Return()
    {
        var isFree = Ui.InFront == null && controls == null;
        if (isFree && !IsSmall) tune.Focus(FocusState.Pointer);
        ShowBar();
        if (isFree) round?.TakeFocus();
    }

    // MARK: Tips

    /// Those about what the person uses. Over the first picture there ever was on this PC, with the first finger, and again after a question that came in between.
    public void OfferTips() { ShowCaptions(); Offer(Kind); }

    void Offer(TipsKind kind)
    {
#if DEMO
        if (Demo.IsOn && !Demo.Has("--tips")) return;
#endif
        // Not in the middle of a drag. The next time is soon enough.
        if (!session.IsOver && !session.SawTips(kind) && controls == null && pressed.Count == 0 && !wheelDrag.IsDown && fingers.Count == 0) ShowTips(kind);
    }

    void ShowTips(TipsKind kind)
    {
        if (tips != null || list != null || !IsHitTestVisible || Ui.InFront != null) return;
        // First, so that no key gets there in between.
        session.HasTips = true;
        CloseControls();
        ForgetButtons();
        ForgetFingers();
        tips = new(kind, ActualWidth > 600 && Theme.TextScale <= 1.3, OwnKeyName, () => CloseTips(seen: true)) { Margin = new Thickness(0, IsSmall ? 0 : BarHeight, 0, 0) };
        // As the card says. The wheel closes it, and until the key is up no turn does anything.
        tips.AddHandler(PointerWheelChangedEvent, new PointerEventHandler((_, e) =>
        {
            e.Handled = true;
            if (tips == null || !session.TurnedOverTips()) return;
            hasIdleWheel = true;
            CloseTips(seen: true);
        }), true);
        isPushed = false;
        Children.Add(tips);
        ShowBar();
        Motion.To(tips, "Opacity", 1, Motion.Soon, start: 0);
        PlaceArrow();
    }

    /// `seen`: the person closed them, so they don't come by themselves again.
    void CloseTips(bool seen)
    {
        if (tips == null) return;
        var kind = tips.Kind;
        Children.Remove(tips);
        tips = null;
        if (seen) session.TipsSeen(kind);
        PlaceArrow();
        Return();
        session.HasTips = false;
        Arrive();
    }

    /// Something else comes in front of the picture.
    public void Uncover() { wheelDrag.Forget(); ForgetFingers(); HideList(); CloseControls(); CloseTips(seen: false); ShowCaptions(); }

    void ShowIcon() => (tune.Foreground, tune.Background) = controls != null ? (Theme.Text, Theme.Fill) : (Theme.Soft, Theme.Clear);

    void ShowDot()
    {
        if (hasDot == session.Files.HasNews) return;
        hasDot = session.Files.HasNews;
        tune.Named(hasDot ? "Controls, files to save" : "Controls");
        Motion.To(dot, "Opacity", hasDot ? 1 : 0, Motion.Soon);
        ShowRound();
    }

    // MARK: Files

    async void Choose()
    {
        CloseControls();
        try
        {
            var picker = new FileOpenPicker { ViewMode = PickerViewMode.List, SuggestedStartLocation = PickerLocationId.DocumentsLibrary };
            picker.FileTypeFilter.Add("*");
            WinRT.Interop.InitializeWithWindow.Initialize(picker, handle);
            Send(await picker.PickMultipleFilesAsync());
        }
        catch (Exception) { session.Files.Say("That can’t be sent."); }
    }

    void Send(IEnumerable<Windows.Storage.IStorageItem> items)
    {
        var paths = items.Select(item => item.Path).ToArray();
        // Such as an attachment that is dragged right out of a mail.
        if (paths.Any(string.IsNullOrEmpty)) session.Files.Say("Save it on this PC first, then drag it here.");
        else session.Files.Send(paths);
    }

    void TakeFiles()
    {
        AllowDrop = true;
        DragOver += (_, e) =>
        {
            if (!e.DataView.Contains(StandardDataFormats.StorageItems)) return;
            e.AcceptedOperation = DataPackageOperation.Copy;
            e.DragUIOverride.Caption = $"Send to {session.Name}";
        };
        Drop += async (_, e) =>
        {
            var wait = e.GetDeferral();
            try { Send(await e.DataView.GetStorageItemsAsync()); }
            catch (Exception) { session.Files.Say("That can’t be sent."); }
            finally { wait.Complete(); }
        };
    }

    /// Only made again when it says something else, so that a click on Stop doesn't miss.
    void ShowFiles()
    {
        ShowDot();
        // What they should do now goes first.
        var note = session.Displays.What;
        var what = note ?? session.Files.What;
        var isNew = !Equals(shownFiles, what);
        if (isNew)
        {
            shownFiles = what;
            files.Child = note != null ? About(note) : session.Files.Line();
            moving = (files.Child as Panel)?.Children.OfType<ProgressRing>().FirstOrDefault();
        }
        if (moving != null) moving.Value = session.Files.Percent;
        var isInBar = bar.Visibility == Visibility.Visible;
        var place = isInBar ? bar : (Panel)this;
        if (filesPlace != place)
        {
            filesPlace?.Children.Remove(files);
            (filesPlace = place).Children.Add(files);
        }
        // The tips have words of their own below the round button.
        files.Visibility = shownFiles == null || IsSmall && !isInBar && tips != null ? Visibility.Collapsed : Visibility.Visible;
        files.MaxWidth = isInBar && note == null ? 320 : 480;
        files.Margin = isInBar ? new Thickness(14, 0, 0, 0) : new Thickness(0, 12, 0, 0);
        files.Padding = isInBar ? default : new Thickness(14, 6, 14, 6);
        files.CornerRadius = new CornerRadius(isInBar ? 0 : 18);
        files.Background = isInBar ? null : Theme.Panel;
        (files.HorizontalAlignment, files.VerticalAlignment) = isInBar ? (HorizontalAlignment.Left, VerticalAlignment.Center) : (HorizontalAlignment.Center, VerticalAlignment.Top);
        if (!isInBar && round != null) { (files.HorizontalAlignment, files.MinHeight) = (HorizontalAlignment.Left, 36); slow.Visibility = Visibility.Collapsed; Hang(); }
        else files.MinHeight = 0;
        if (isNew && (note?.Words(window.UsesFingers) ?? session.Files.Spoken) is { } words) Ui.Say(files, words);
    }

    void WindowChanged(AppWindow sender, AppWindowChangedEventArgs change) { if (change.DidPresenterChange) Place(); }
    /// Nothing may stay pressed there when this PC's keyboard goes elsewhere.
    void Activated(object sender, WindowActivatedEventArgs e) { if (e.WindowActivationState == WindowActivationState.Deactivated) { ForgetButtons(); ForgetFingers(); session.ReleaseAll(); HideList(); } else ShowHints(); }

    void Place()
    {
        var isFull = window.IsFull;
        wait.Margin = arrow.Margin = panel.Margin = new Thickness(0, HasAll ? 0 : BarHeight, 0, 0);
        full.Content = isFull ? "Exit full screen" : "Full screen";
        PlaceList();
        ShowHints();
        captions.Width = new GridLength(isFull ? 10 : window.CaptionWidth);
        controls?.Place(captions.Width.Value);
        isPushed = false;
        ShowBar();
        // The room beside Windows' own buttons is new, and no size tells about that.
        FitBar();
    }

    /// Without room for all of it, "Full screen" leaves the bar first, because Controls has it too. Then the name gets shorter, and never lies over
    /// anything else. Beside the button to the next display it may stand in the middle of what is left before it gets shorter.
    void FitBar()
    {
        if (bar.ActualWidth < 1) return;
        const double air = 8;
        var rest = right.ActualWidth - (full.Visibility == Visibility.Visible ? full.ActualWidth + right.Spacing : 0) + captions.Width.Value;
        var start = filesPlace == bar && files.Visibility == Visibility.Visible ? files.ActualWidth + files.Margin.Left : 0;
        // The name stands in the middle, so both sides count as much as the wider one.
        double Room(double end) => Math.Max(bar.ActualWidth - 2 * (Math.Max(start, end) + air), 0);
        // Its words, and as much around them as `Ui.Quiet` has. A bold name is a little wider than a usual one.
        var wide = Ui.Width(session.Name, Theme.Small) * 1.1;
        var hasRoom = Room(rest + Ui.Width((string)full.Content, Theme.Small) + 26 + right.Spacing) >= wide;
        full.Visibility = hasRoom ? Visibility.Visible : Visibility.Collapsed;
        var isAside = !hasRoom && HasDisplays && Room(rest) < wide;
        name.Margin = isAside ? new Thickness(start + air, 0, rest + air, 0) : default;
        name.MaxWidth = hasRoom || isAside ? double.PositiveInfinity : Room(rest);
    }

    unsafe void Fit()
    {
        if (!panel.IsLoaded || panel.ActualWidth < 1 || panel.ActualHeight < 1) return;
        var scale = panel.CompositionScaleX;
        var native = MarshalInspectable<SwapChainPanel>.FromManaged(panel);
        try { session.Show(native, handle, (uint)Math.Round(panel.ActualWidth * scale), (uint)Math.Round(panel.ActualHeight * panel.CompositionScaleY), scale); }
        finally { Marshal.Release(native); }
        PlaceArrow();
    }

    // MARK: Mouse

    void Listen()
    {
        panel.PointerMoved += (_, e) =>
        {
            var point = e.GetCurrentPoint(panel);
            e.Handled = true;
            if (IsFinger(point)) { FingerMoved(point); return; }
            MouseAt(point.Position);
            // Pushing against the top edge shows the bar. A zoomed picture comes down first.
            if (HasAll && MayPush && point.Position.Y < Edge && (window.IsFull || point.Position.Y >= 0) && session.Zoom <= 1) Push(true);
            else if (point.Position.Y > Away) Push(false);
            // With one button held, the others are told here.
            if (!Press(point, isMove: true) && !Drag(point.Position)) PointThere(point.Position);
            mouse = point.Position;
            Glide();
        };
        // While a button is held, the mouse still counts out there.
        panel.PointerExited += (_, _) => { if (pressed.Count == 0) mouse = null; };
        panel.PointerPressed += (_, e) =>
        {
            var point = e.GetCurrentPoint(panel);
            e.Handled = true;
            if (IsFinger(point) && round?.Takes(e) == true) return;
            panel.CapturePointer(e.Pointer);
            if (IsFinger(point)) { FingerDown(point); return; }
            MouseAt(point.Position);
            Press(point);
        };
        panel.PointerReleased += (_, e) =>
        {
            var point = e.GetCurrentPoint(panel);
            if (IsFinger(point)) { FingerUp(point); panel.ReleasePointerCapture(e.Pointer); e.Handled = true; return; }
            Press(point);
            // Let go out there, where nothing else tells that the mouse is gone.
            if (pressed.Count == 0 && !IsOver(point.Position)) mouse = null;
            panel.ReleasePointerCapture(e.Pointer);
            e.Handled = true;
        };
        // After a release this comes too, and then it says nothing new. Otherwise Windows took the mouse away, and nobody tells when the button is let go.
        panel.PointerCaptureLost += (_, e) => { if (IsFinger(e.GetCurrentPoint(panel))) FingerUp(e.GetCurrentPoint(panel), isCancelled: true); else if (pressed.Count > 0 || wheelDrag.IsDown) LoseMouse(); };
        panel.PointerCanceled += (_, e) => { if (IsFinger(e.GetCurrentPoint(panel))) { FingerUp(e.GetCurrentPoint(panel), isCancelled: true); return; } LoseMouse(); };
        panel.PointerWheelChanged += (_, e) =>
        {
            if (hasIdleWheel &= session.HasIdleWindowsKey) { e.Handled = true; return; }
            var point = e.GetCurrentPoint(panel);
            var wheel = point.Properties;
            // A wheel turns in whole notches of three lines; a touchpad moves by pixels.
            var (delta, isPrecise) = (wheel.MouseWheelDelta / 120.0, wheel.MouseWheelDelta % 120 != 0);
            var holdsKey = session.TakeZoomKey();
            // A touchpad also goes a little sideways, and that would send the key there.
            if (holdsKey && wheel.IsHorizontalMouseWheel) { e.Handled = true; return; }
            if (!wheel.IsHorizontalMouseWheel && Zooming.IsMeant(holdsKey, e.KeyModifiers.HasFlag(Windows.System.VirtualKeyModifiers.Control), session.HoldsControl))
            {
                session.ZoomTo(zooming.Turn(delta, session.Zoom, TimeSpan.FromMilliseconds(Environment.TickCount64)), point.Position.X, point.Position.Y);
                // The pointer that a finger left goes along with the picture. The mouse hasn't moved.
                if (arrow.Visibility == Visibility.Visible) ShowPointer(); else PointThere(point.Position);
                Glide();
                e.Handled = true;
                return;
            }
            var amount = delta * (isPrecise ? 50 : 3);
            if (wheel.IsHorizontalMouseWheel) session.Scroll(-amount, 0, isPrecise); else session.Scroll(0, amount, isPrecise);
            e.Handled = true;
        };
    }

    void ForgetButtons() { pressed.Clear(); wheelDrag.Forget(); }
    void LoseMouse() { mouse = null; ForgetButtons(); inHand.Clear(); session.ReleaseAll(); }

    /// `isMove`: Windows says it with a movement. That may be a second button, or the same press once more, because something in the window changed.
    /// Told again, it must not press on a display that came meanwhile.
    bool Press(PointerPoint point, bool isMove = false)
    {
        var (button, down) = point.Properties.PointerUpdateKind switch
        {
            PointerUpdateKind.LeftButtonPressed => (0, true),
            PointerUpdateKind.LeftButtonReleased => (0, false),
            PointerUpdateKind.RightButtonPressed => (1, true),
            PointerUpdateKind.RightButtonReleased => (1, false),
            PointerUpdateKind.MiddleButtonPressed => (2, true),
            PointerUpdateKind.MiddleButtonReleased => (2, false),
            PointerUpdateKind.XButton1Pressed => (3, true),
            PointerUpdateKind.XButton1Released => (3, false),
            PointerUpdateKind.XButton2Pressed => (4, true),
            PointerUpdateKind.XButton2Released => (4, false),
            _ => (-1, false),
        };
        if (button < 0 || isMove && down && inHand.Contains((byte)button)) return false;
        // The first one of a new press. If the end of the last one was never told, it is over now.
        if (!isMove && down) { inHand.Clear(); wheelDrag.Forget(); }
        if (down) inHand.Add((byte)button); else inHand.Remove((byte)button);
        if (button == Wheel && !down && wheelDrag.IsDown)
        {
            var isClick = wheelDrag.LetGo();
            if (isClick) { WheelThere(true); WheelThere(false); }
            PointThere(point.Position);
            return true;
        }
        // While the picture is moved, the other computer hears of nothing.
        if (down && wheelDrag.Moves) return true;
        // Two buttons at once are the other computer's, in the order they were pressed.
        if (down && wheelDrag.LetGo()) { pressed.Add(Wheel); WheelThere(true); }
        var waits = down && button == Wheel && session.Zoom > 1 && pressed.Count == 0;
        if (!down && !pressed.Remove((byte)button)) return true;
        if (down && !waits) pressed.Add((byte)button);
        if (down)
        {
            var (time, at) = (point.Timestamp, point.Position);
            var again = last.Button == button && time - last.Time < Native.GetDoubleClickTime() * 1000 && Math.Abs(at.X - last.At.X) < 4 && Math.Abs(at.Y - last.At.Y) < 4;
            last = ((byte)button, time, at, again ? last.Count + 1 : 1);
        }
        var (x, y) = session.Spot(point.Position.X, point.Position.Y);
        if (waits) wheelDrag.Press(point.Position.X, point.Position.Y, (x, y));
        else session.Button(x, y, (byte)button, down, Math.Max(last.Count, 1));
        return true;
    }

    /// What waited, at the place where it was pressed.
    void WheelThere(bool down) => session.Button(wheelDrag.Spot.X, wheelDrag.Spot.Y, Wheel, down, Math.Max(last.Count, 1));

    /// Whether the wheel is pressed for us. The picture goes along with the mouse then.
    bool Drag(Windows.Foundation.Point at)
    {
        if (!wheelDrag.IsDown) return false;
        var (dx, dy) = wheelDrag.To(at.X, at.Y);
        if (!wheelDrag.Moves) return true;
        // Also with the Windows key still held from the zoom before.
        session.TakeZoomKey();
        last = default;
        session.Move(dx, dy);
        return true;
    }

    bool IsOver(Windows.Foundation.Point at) => at.X >= 0 && at.Y >= 0 && at.X < panel.ActualWidth && at.Y < panel.ActualHeight;
    void PointThere(Windows.Foundation.Point at) { var (x, y) = session.Spot(at.X, at.Y); session.Pointer(x, y); }

    // MARK: Zoom

    /// From Controls. The mouse is there, so it is the middle that stays.
    void ZoomTo(double to) { session.ZoomTo(to, panel.ActualWidth / 2, panel.ActualHeight / 2); PlaceArrow(); }

    void Glide()
    {
        if (isGliding || wheelDrag.IsDown || session.Zoom <= 1 || mouse is not { } at) return;
        if (Zooming.Push(at.X, panel.ActualWidth) == 0 && Zooming.Push(at.Y, panel.ActualHeight) == 0) return;
        (isGliding, glided) = (true, Stopwatch.GetTimestamp());
        CompositionTarget.Rendering += Glided;
    }

    void StopGliding()
    {
        if (!isGliding) return;
        isGliding = false;
        CompositionTarget.Rendering -= Glided;
    }

    /// Before each new frame.
    void Glided(object? sender, object e)
    {
        var seconds = Stopwatch.GetElapsedTime(glided).TotalSeconds;
        if (seconds < 0.001) return;
        glided = Stopwatch.GetTimestamp();
        if (mouse is not { } at || wheelDrag.IsDown || session.Zoom <= 1 || controls != null || tips != null || list != null || Ui.InFront != null) { StopGliding(); return; }
        // After a pause it goes on where it was, without a jump.
        seconds = Math.Min(seconds, 0.05);
        var moved = session.Move(Zooming.Push(at.X, panel.ActualWidth) * seconds, Zooming.Push(at.Y, panel.ActualHeight) * seconds);
        if (HasAll && MayPush && at.Y < Edge && moved.Y == 0) Push(true);
        // At its end, or no longer close to an edge. The next movement of the mouse asks again.
        if (moved == (0, 0)) { StopGliding(); return; }
        // Something else is under the mouse now, also while it drags.
        PointThere(at);
    }
}
