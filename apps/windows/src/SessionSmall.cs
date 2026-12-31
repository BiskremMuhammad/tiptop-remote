using Microsoft.UI.Dispatching;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Tiptop;

/// When the bar is there, and the one round button that stands for it with "Small controls".
sealed partial class SessionView
{
    /// Below this the bar goes again.
    const double Away = 80;
    SmallButton? round;
    readonly Border capsule = new() { CornerRadius = new CornerRadius(16), Padding = new Thickness(14, 4, 14, 4), IsHitTestVisible = false, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top, Visibility = Visibility.Collapsed };
    readonly Border slow = new() { CornerRadius = new CornerRadius(18), Padding = new Thickness(16, 6, 16, 6), MinHeight = 36, IsHitTestVisible = false, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top, Visibility = Visibility.Collapsed };
    readonly DispatcherQueueTimer looking = DispatcherQueue.GetForCurrentThread().CreateTimer(), saying = DispatcherQueue.GetForCurrentThread().CreateTimer();
    /// The mouse pushed against the top edge.
    bool isPushed;
    Native.Place lastLook;
    /// It moved to the very top, and is still there.
    bool isAtTop;

    bool IsSmall => round != null;
    /// The picture has all the room, and the bar lies over it when it is there.
    bool HasAll => window.IsFull || IsSmall;
    /// This close to the top is pushing. Windows holds the mouse right at the edge in full screen, not in a window.
    double Edge => window.IsFull ? 2 : 6;
    /// Whoever drags something to the top of a window doesn't want the bar.
    bool MayPush => window.IsFull || pressed.Count == 0;
    bool HasBar => !HasAll || isPushed || controls != null || tips != null && !IsSmall;

    void MakeSmall()
    {
        if (!session.IsSmall) return;
        round = new(session.SmallPlace, () => OpenControls(byKeyboard: false), NextDisplay, place => session.SmallPlace = place, isOpen => session.HasMenu = isOpen);
        capsule.Child = Ui.Line("Controls and Leave", Theme.Body, null, FontWeights.SemiBold);
        AutomationHide(capsule);
        capsule.Background = Theme.Panel;
        slow.Child = Ui.Line("Slow connection", 13, Theme.Soft).With(down: VerticalAlignment.Center);
        slow.Background = Theme.Panel;
        foreach (var part in (UIElement[])[slow, capsule, round]) { Canvas.SetZIndex(part, 1); Children.Add(part); }
        round.Stands += Hang;
        SizeChanged += (_, e) => round.Fit(e.NewSize.Width);
        foreach (var part in (FrameworkElement[])[files, slow, capsule]) part.SizeChanged += (_, _) => Hang();
        (looking.Interval, saying.Interval, saying.IsRepeating) = (TimeSpan.FromSeconds(0.2), TimeSpan.FromSeconds(4), false);
        looking.Tick += (_, _) => Look();
        saying.Tick += (_, _) => { slow.Visibility = Visibility.Collapsed; Hang(); };
        Loaded += (_, _) => looking.Start();
        Unloaded += (_, _) => { looking.Stop(); saying.Stop(); window.ShowCaptions(true); };
    }

    static void AutomationHide(UIElement part) => Microsoft.UI.Xaml.Automation.AutomationProperties.SetAccessibilityView(part, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);

    void Push(bool on) { if (isPushed == on) return; isPushed = on; ShowBar(); }

    void ShowBar()
    {
        bar.Visibility = HasBar ? Visibility.Visible : Visibility.Collapsed;
        ShowFiles();
        ShowRound();
    }

    void ShowRound()
    {
        if (round == null) return;
        var isThere = !HasBar;
        round.Visibility = isThere ? Visibility.Visible : Visibility.Collapsed;
        round.Look(window.UsesFingers, onTips: tips != null, hasFiles: session.Files.HasNews);
        capsule.Visibility = isThere && tips != null ? Visibility.Visible : Visibility.Collapsed;
        if (!isThere || shownFiles != null) slow.Visibility = Visibility.Collapsed;
        Hang();
        ShowCaptions();
    }

    /// Windows' own buttons come and go with the bar. Not before the picture is there, and never while Tiptop asks something.
    void ShowCaptions()
    {
        if (!IsSmall) return;
        var hides = !HasBar && !window.IsFull && IsHitTestVisible && Ui.InFront == null;
        window.ShowCaptions(!hides);
        window.DragBy(hides ? window.Nowhere : drag);
    }

    /// 8 below the button, the words about it 6, and the tips stay 12 away from those.
    void Hang()
    {
        if (round == null || ActualWidth <= 0) return;
        void Put(FrameworkElement part, double gap) => part.Margin = new Thickness(TopEdge.Below(round.Middle, part.ActualWidth, ActualWidth), SmallButton.Top + round.Size + gap, 0, 0);
        Put(slow, 8);
        Put(capsule, 6);
        if (filesPlace == this) Put(files, 8);
        var hangs = slow.Visibility == Visibility.Visible || filesPlace == this && files.Visibility == Visibility.Visible;
        if (hangs != isHanging) { isHanging = hangs; ShowHints(); }
        tips?.Below(capsule.Visibility == Visibility.Visible ? SmallButton.Top + round.Size + 6 + capsule.ActualHeight + 12 : 0);
    }

    /// What the bar would say all the time floats for a moment.
    void SaySlow(bool on)
    {
        if (round == null) return;
        slow.Visibility = on && !HasBar && shownFiles == null ? Visibility.Visible : Visibility.Collapsed;
        saying.Stop();
        if (on) saying.Start();
        Hang();
    }

    /// Where the mouse is, asked again and again. At the very top of a window it belongs to Windows, which makes the window larger there, and
    /// nobody says when it goes from the bar over the edge.
    internal void Look()
    {
        if (!IsHitTestVisible || Ui.InFront != null || controls != null || tips != null || list != null || !Native.GetCursorPos(out var now)) return;
        var corner = new Native.Place();
        Native.ClientToScreen(window.Handle, ref corner);
        var scale = XamlRoot.RasterizationScale;
        var (x, y) = ((now.X - corner.X) / scale, (now.Y - corner.Y) / scale);
        var isInside = Native.GetForegroundWindow() == window.Handle && x >= 0 && y >= 0 && x <= ActualWidth && y <= ActualHeight;
        // A finger leaves the mouse where it is, and that means nothing.
        var isNew = now.X != lastLook.X || now.Y != lastLook.Y;
        lastLook = now;
        if (isPushed) { isAtTop = false; if (!isInside || y > Away) Push(false); return; }
        isAtTop = isInside && y < Edge && pressed.Count == 0 && fingers.Count == 0 && (isAtTop || isNew);
        if (!isAtTop) return;
        // First the picture, then the bar. Asked each time: that the mouse left the picture may be heard only after this began, and it stops.
        if (session.Zoom <= 1) Push(true); else { mouse = new(x, 0); Glide(); }
    }
}
