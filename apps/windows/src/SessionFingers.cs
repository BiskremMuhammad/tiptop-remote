using System.Diagnostics;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace Tiptop;

/// Fingers on the picture. What they mean says `Fingers`; here that becomes messages, and the pointer they move is drawn. A mouse and a pen are
/// `SessionView`'s, as ever.
sealed partial class SessionView
{
    readonly List<(uint Id, Place At)> fingers = [];
    readonly TouchPad touch = new();
    readonly MousePad pad = new();
    readonly GlassPointer pointer = new();
    /// Never larger with zoom, and never from right to left.
    readonly Canvas arrow = new() { IsHitTestVisible = false, Visibility = Visibility.Collapsed, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top, FlowDirection = FlowDirection.LeftToRight };
    readonly TranslateTransform tip = new();
    readonly DispatcherQueueTimer holding = DispatcherQueue.GetForCurrentThread().CreateTimer();
    /// When `holding` is due, and whether it was put off already.
    double due;
    bool isPutOff;
    /// How these fingers are read. It stays the same until all are up.
    Fingers reads = new TouchPad();
    /// The pointer began in the middle once it was chosen.
    bool hasPlace;
    /// A mouse was used last, and Windows draws its pointer.
    bool hasOwnPointer = true;
    /// How fast two fingers scroll, for when they let go.
    (double X, double Y) hurry;
    double hurried;
    bool isCoasting, isPushing, hasFrames;
    long drawn;

#if DEMO
    internal static bool HasTouch => Demo.IsOn ? Demo.Has("--touch") : Native.HasTouch;
    internal (bool IsShown, Place There) Arrow => (arrow.Visibility == Visibility.Visible, pointer.There);
#else
    internal static bool HasTouch => Native.HasTouch;
#endif
    TipsKind Kind => !window.UsesFingers ? TipsKind.Zoom : session.TouchIsMouse ? TipsKind.Mouse : TipsKind.Touch;

    void MakeFingers()
    {
        arrow.RenderTransform = tip;
        arrow.Children.Add(TipSigns.Arrow(3));
        Children.Add(arrow);
        holding.IsRepeating = false;
        holding.Tick += (_, _) => Held();
        // Windows would show its own signs for holding, and wait for more.
        (panel.IsHoldingEnabled, panel.IsRightTapEnabled, panel.IsDoubleTapEnabled, panel.IsTapEnabled) = (false, false, false, false);
        panel.ManipulationMode = Microsoft.UI.Xaml.Input.ManipulationModes.None;
    }

    static bool IsFinger(PointerPoint point) => point.PointerDeviceType == PointerDeviceType.Touch;
    static double Seconds(PointerPoint point) => point.Timestamp / 1e6;
    List<Place> Places => fingers.ConvertAll(finger => finger.At);

    Glass Glass
    {
        get
        {
            var (start, end) = (session.Point(0, 0), session.Point(1, 1));
            return new(panel.ActualWidth, panel.ActualHeight, start.X, start.Y, end.X, end.Y);
        }
    }

    void FingerDown(PointerPoint point)
    {
        StopCoasting();
        var at = new Place(point.Position.X, point.Position.Y);
        if (fingers.Count == 0)
        {
            hasOwnPointer = false;
            // The first time, before it does anything over there.
            Offer(session.TouchIsMouse ? TipsKind.Mouse : TipsKind.Touch);
            if (tips != null) return;
            reads = session.TouchIsMouse ? pad : touch;
            PlaceArrow();
            pointer.Began();
        }
        fingers.Add((point.PointerId, at));
        var glass = Glass;
        // A little beyond the edge of the picture still counts as the edge.
        Do(reads.Began(Places, Seconds(point), at.X > glass.Left - 20 && at.X < glass.Right + 20 && at.Y > glass.Top - 20 && at.Y < glass.Bottom + 20));
        holding.Stop();
        if (!reads.MayHold) return;
        isPutOff = false;
        HoldFor(reads.HoldTime);
    }

    void HoldFor(double seconds)
    {
        due = Now + seconds;
        holding.Interval = TimeSpan.FromSeconds(seconds);
        holding.Start();
    }

    void Held()
    {
        // Late means that Tiptop was busy. The finger may be up long ago, with that still waiting behind this, and a tap must not become a right
        // click. So once, what waits comes first.
        if (!isPutOff && Now - due > Late) { isPutOff = true; HoldFor(Late); return; }
        Do(reads.Held());
    }

    void FingerMoved(PointerPoint point)
    {
        var i = fingers.FindIndex(finger => finger.Id == point.PointerId);
        if (i < 0) return;
        var at = new Place(point.Position.X, point.Position.Y);
        // The way to the bar in full screen, also with a zoomed picture: a finger doesn't push that one.
        if (window.IsFull && !IsSmall && at.Y < Edge) Push(true); else if (at.Y > Away) Push(false);
        fingers[i] = (point.PointerId, at);
        Do(reads.Moved(Places, Seconds(point)));
    }

    void FingerUp(PointerPoint point, bool isCancelled = false)
    {
        var i = fingers.FindIndex(finger => finger.Id == point.PointerId);
        if (i < 0) return;
        holding.Stop();
        fingers.RemoveAt(i);
        Do(reads.Ended(i == 0, fingers.Count, Seconds(point), isCancelled));
        if (!pad.IsPointing) isPushing = false;
    }

    /// Something came over the picture, or the window went away, and everything over there was released.
    void ForgetFingers()
    {
        holding.Stop();
        (isCoasting, isPushing) = (false, false);
        Frames();
        touch.Forget();
        pad.Forget();
        // They are still on the glass, and mean nothing until all are up. The first one after that begins anew.
    }

    void Do(List<Act> acts)
    {
        foreach (var act in acts)
        {
            // In the window. Without a place it is where the pointer is.
            (double X, double Y) There() { if (act.At is { } at) return session.Spot(at.X, at.Y); var there = pointer.There; return (there.X, there.Y); }
            switch (act.Does)
            {
                case Does.Move:
                    pointer.Move(act.X, act.Y, Glass);
                    ShowPointer();
                    Push();
                    break;
                case Does.Back:
                    pointer.Back(Glass);
                    ShowPointer();
                    break;
                case Does.Point or Does.StartScroll:
                    var to = There();
                    session.Pointer(to.X, to.Y);
                    (hurry, hurried) = ((0, 0), Now);
                    break;
                case Does.Click: Click(There(), 0, act.Count); break;
                case Does.RightClick: Click(There(), 1, 1); break;
                case Does.Hold or Does.LetGo:
                    var on = There();
                    if (act.Does == Does.Hold) session.Pointer(on.X, on.Y);
                    session.Button(on.X, on.Y, 0, act.Does == Does.Hold, (uint)act.Count);
                    break;
                case Does.Scroll:
                    ScrollBy(act.X, act.Y);
                    var passed = Math.Max(0.004, Now - hurried);
                    (hurry, hurried) = ((0.6 * hurry.X + 0.4 * act.X / passed, 0.6 * hurry.Y + 0.4 * act.Y / passed), Now);
                    break;
                case Does.EndScroll:
                    // Fingers that rested before lifting meant to stop.
                    if (Now - hurried < 0.05 && Math.Sqrt(hurry.X * hurry.X + hurry.Y * hurry.Y) > 60) { isCoasting = true; Frames(); }
                    break;
                case Does.Pinch:
                    session.Move(act.X, act.Y);
                    session.ZoomTo(session.Zoom * act.Factor, act.At!.Value.X, act.At.Value.Y);
                    PlaceArrow();
                    break;
            }
        }
        // Close to the whole picture it is the whole one.
        if (fingers.Count < 2 && session.Zoom is > 1 and < 1.05) { ZoomTo(1); PlaceArrow(); }
    }

    /// Seconds. A timer on a PC with nothing else to do is less late than this.
    const double Late = 0.05;
    static double Now => Stopwatch.GetTimestamp() / (double)Stopwatch.Frequency;

    void Click((double X, double Y) at, byte button, int count)
    {
        // Moving there first, as a mouse would, wakes up things that react to the pointer.
        session.Pointer(at.X, at.Y);
        session.Button(at.X, at.Y, button, true, (uint)count);
        session.Button(at.X, at.Y, button, false, (uint)count);
    }

    /// Points of this screen. What is over there moves along with the fingers: it is usually drawn at two pixels to a point.
    void ScrollBy(double x, double y)
    {
        var glass = Glass;
        if (glass.IsEmpty || x == 0 && y == 0) return;
        var scale = Math.Max(1, session.Size.Width / 2 / (glass.Right - glass.Left));
        session.Scroll(x * scale, y * scale, true);
    }

    // MARK: The pointer

    /// Never out of sight. Hidden while the tips show, which are see-through, or the list, and while a mouse has its own.
    void PlaceArrow()
    {
        var glass = Glass;
        if (!session.TouchIsMouse) hasPlace = false;
        else if (!hasPlace && !glass.IsEmpty) { pointer.ToMiddle(glass); hasPlace = true; }
        var shows = hasPlace && !hasOwnPointer && tips == null && list == null;
        arrow.Visibility = shows ? Visibility.Visible : Visibility.Collapsed;
        if (!shows) return;
        pointer.Stay(glass);
        var at = glass.Tip(pointer.There);
        (tip.X, tip.Y) = (at.X, at.Y);
    }

    void ShowPointer()
    {
        PlaceArrow();
        session.Pointer(pointer.There.X, pointer.There.Y);
    }

    /// A mouse or a pen. Ours goes along unseen until a finger comes back.
    void MouseAt(Windows.Foundation.Point at)
    {
        hasOwnPointer = true;
        if (!session.TouchIsMouse) return;
        PlaceArrow();
        pointer.Put(new(at.X, at.Y), Glass);
    }

    /// Near an edge it pushes a picture that goes on there, for as long as the finger is down.
    void Push()
    {
        if (isPushing || !pad.IsPointing) return;
        var glass = Glass;
        if (glass.Push(glass.Tip(pointer.There)) == (0, 0)) return;
        isPushing = true;
        Frames();
    }

    // MARK: What goes on by itself

    void StopCoasting() { isCoasting = false; Frames(); }

    void Frames()
    {
        var wants = isCoasting || isPushing;
        if (wants == hasFrames) return;
        hasFrames = wants;
        drawn = Stopwatch.GetTimestamp();
        if (wants) CompositionTarget.Rendering += Frame; else CompositionTarget.Rendering -= Frame;
    }

    void Frame(object? sender, object e)
    {
        var seconds = Math.Min(Stopwatch.GetElapsedTime(drawn).TotalSeconds, 0.05);
        if (seconds < 0.001) return;
        drawn = Stopwatch.GetTimestamp();
        if (isPushing) isPushing = PushOn(seconds);
        if (isCoasting)
        {
            // Scrolling runs on a little, as everywhere with fingers.
            ScrollBy(hurry.X * seconds, hurry.Y * seconds);
            var slower = Math.Pow(0.135, seconds / 0.5);
            hurry = (hurry.X * slower, hurry.Y * slower);
            if (Math.Sqrt(hurry.X * hurry.X + hurry.Y * hurry.Y) < 20) isCoasting = false;
        }
        Frames();
    }

    /// The pointer stays where it is here, so something else comes under it. False at the picture's end.
    bool PushOn(double seconds)
    {
        if (!pad.IsPointing) return false;
        var glass = Glass;
        var here = glass.Tip(pointer.There);
        var (x, y) = glass.Push(here);
        if (session.Move(x * seconds, y * seconds) == (0, 0)) return false;
        pointer.Put(here, Glass);
        // What is dragged comes along.
        ShowPointer();
        return true;
    }
}
