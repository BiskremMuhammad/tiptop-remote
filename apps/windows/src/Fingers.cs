namespace Tiptop;

/// What fingers on the picture mean, without knowing the window or the other computer. The same numbers as on iPhone and Android.
enum Does
{
    /// Of the pointer: this far, as the finger went.
    Move,
    /// The pointer goes back to where it was when the finger came down: what the finger did since was no sliding.
    Back,
    /// A click with the first button, or with the right one.
    Click, RightClick,
    /// The first button goes down, and up again.
    Hold, LetGo,
    /// The pointer goes to this place.
    Point,
    /// Two fingers begin to scroll, scroll this far, and left the glass while they did.
    StartScroll, Scroll, EndScroll,
    /// By `Factor`, around `At`, which moved this far.
    Pinch,
}

readonly record struct Place(double X, double Y)
{
    public double To(Place other) => Math.Sqrt((X - other.X) * (X - other.X) + (Y - other.Y) * (Y - other.Y));
    public static Place Between(Place a, Place b) => new((a.X + b.X) / 2, (a.Y + b.Y) / 2);
}

/// `At`: where, in the window. Nothing: where the pointer is.
readonly record struct Act(Does Does, double X = 0, double Y = 0, int Count = 1, double Factor = 1, Place? At = null);

abstract class Fingers
{
    /// A finger never stands quite still. Less than this isn't sliding, for one that taps.
    protected const double Tap = 10;
    /// Two taps this close together are a double click.
    protected const double Twice = 0.35;
    protected enum State { None, Touching, Moving, Dragging, Pair, Scrolling, Pinching, Finished, Closed }

    protected State state;
    /// Of the first finger, or of the two before anybody knows what they do.
    protected Place start, last;
    protected double began, apart, lastApart;
    protected int count;

    /// Held this long without sliding it does something else.
    public abstract double HoldTime { get; }
    public bool MayHold => state == State.Touching;
    /// Whether the first button is down over there.
    public bool IsDragging => state == State.Dragging;

    /// A finger came down. `fingers`: all that are down now, the oldest first. `isOnPicture`: the black around it isn't the other screen.
    public abstract List<Act> Began(IReadOnlyList<Place> fingers, double time, bool isOnPicture = true);
    public abstract List<Act> Moved(IReadOnlyList<Place> fingers, double time);
    /// `HoldTime` after the finger came down.
    public abstract List<Act> Held();
    /// One finger went up. `first`: it was the oldest. `left`: how many are still down. Cancelled: Windows took it away. That clicks nothing, but
    /// lets go of what was held.
    public abstract List<Act> Ended(bool first, int left, double time, bool isCancelled = false);
    /// Something came over the picture, and the other computer was told to let go of everything. Nothing more until every finger is up.
    public virtual void Forget() => state = State.Closed;

    protected void Pair(IReadOnlyList<Place> fingers)
    {
        (state, start, apart) = (State.Pair, Place.Between(fingers[0], fingers[1]), fingers[0].To(fingers[1]));
    }

    /// Two fingers, the same in both ways to use them. `at`: scrolling is where they are. Otherwise it is where the pointer is.
    protected List<Act> Two(IReadOnlyList<Place> fingers, bool at)
    {
        if (fingers.Count < 2) return [];
        var (middle, now, was) = (Place.Between(fingers[0], fingers[1]), fingers[0].To(fingers[1]), last);
        switch (state)
        {
            case State.Pair:
                (last, lastApart) = (middle, now);
                if (Math.Abs(now - apart) > 14) state = State.Pinching;
                else if (start.To(middle) > 8) { state = State.Scrolling; return [new(Does.StartScroll, At: at ? start : null)]; }
                return [];
            case State.Scrolling:
                last = middle;
                return middle == was ? [] : [new(Does.Scroll, middle.X - was.X, middle.Y - was.Y)];
            case State.Pinching:
                var factor = lastApart > 1 ? now / lastApart : 1;
                (last, lastApart) = (middle, now);
                return [new(Does.Pinch, middle.X - was.X, middle.Y - was.Y, Factor: factor, At: middle)];
            default: return [];
        }
    }
}

/// A finger is on what it means: tap to click, hold for the right button, slide to drag.
sealed class TouchPad : Fingers
{
    /// As far as two taps of the same finger usually are from each other.
    const double Near = 30;
    (double At, Place Place, int Count)? tapped;

    public override double HoldTime => 0.5;

    public override List<Act> Began(IReadOnlyList<Place> fingers, double time, bool isOnPicture = true)
    {
        if (fingers.Count == 1)
        {
            count = tapped is var (at, place, taps) && time - at <= Twice && place.To(fingers[0]) <= Near ? taps + 1 : 1;
            tapped = null;
            start = last = fingers[0];
            state = isOnPicture ? State.Touching : State.Finished;
        }
        else if (fingers.Count == 2 && state is State.Touching or State.Finished) Pair(fingers);
        return [];
    }

    public override List<Act> Moved(IReadOnlyList<Place> fingers, double time)
    {
        switch (state)
        {
            case State.Touching:
                if (start.To(fingers[0]) <= Tap) return [];
                (state, last) = (State.Dragging, fingers[0]);
                return [new(Does.Hold, Count: count, At: start), new(Does.Point, At: last)];
            case State.Dragging:
                if (last == fingers[0]) return [];
                last = fingers[0];
                return [new(Does.Point, At: last)];
            default: return Two(fingers, at: true);
        }
    }

    public override List<Act> Held()
    {
        if (state != State.Touching) return [];
        state = State.Finished;
        return [new(Does.RightClick, At: start)];
    }

    public override List<Act> Ended(bool first, int left, double time, bool isCancelled = false)
    {
        List<Act> acts = [];
        switch (state)
        {
            case State.Touching:
                if (!isCancelled) { acts = [new(Does.Click, Count: count, At: start)]; tapped = (time, start, count); }
                state = State.Finished;
                break;
            case State.Dragging when first: acts = [new(Does.LetGo, At: last)]; state = State.Finished; break;
            case State.Scrolling: acts = isCancelled ? [] : [new(Does.EndScroll)]; state = State.Finished; break;
            case State.Pair or State.Pinching: state = State.Finished; break;
        }
        if (left == 0) state = State.None;
        return acts;
    }

    public override void Forget() { base.Forget(); tapped = null; }
}

/// The whole glass as a touchpad: a finger moves a pointer, wherever it is itself.
sealed class MousePad : Fingers
{
    /// Less than this isn't sliding when a finger holds, and two fingers this quickly up again are a right click.
    const double Still = 6, PairTime = 0.5;
    double furthest, lastTime, speed;
    bool isTap;
    (double At, int Count)? tapped;

    public override double HoldTime => 0.4;
    /// One finger slides, and is no tap any more. Only then the pointer pushes the picture at the edges, or a tap would click what came under it.
    public bool IsPointing => state is State.Moving or State.Dragging;

    /// How much further than the finger the pointer goes: 1.5 up to 300 points a second, 3 from 1500, evenly in between.
    public static double Gain(double speed) => double.IsFinite(speed) ? 1.5 + 1.5 * Math.Clamp((speed - 300) / 1200, 0, 1) : 1.5;

    List<Act> Back() => furthest > 0 ? [new(Does.Back)] : [];

    public override List<Act> Began(IReadOnlyList<Place> fingers, double time, bool isOnPicture = true)
    {
        switch (fingers.Count, state)
        {
            case (1, _):
                count = tapped is var (at, taps) && time - at <= Twice ? taps + 1 : 1;
                tapped = null;
                start = last = fingers[0];
                (began, lastTime, speed, furthest, state) = (time, time, 0, 0, State.Touching);
                break;
            case (2, State.Touching):
                Pair(fingers);
                isTap = furthest <= Tap;
                // Two fingers never land together. What the first did meanwhile was nothing.
                if (isTap) return Back();
                break;
            case (2, State.Moving or State.Finished):
                Pair(fingers);
                isTap = false;
                break;
            case (> 2, State.Pair): state = State.Finished; break;
        }
        return [];
    }

    public override List<Act> Moved(IReadOnlyList<Place> fingers, double time)
    {
        if (state is not (State.Touching or State.Moving or State.Dragging)) return Two(fingers, at: false);
        var (now, was) = (fingers[0], last);
        if (now == was) return [];
        speed = 0.6 * speed + 0.4 * now.To(was) / Math.Max(0.004, time - lastTime);
        (last, lastTime) = (now, time);
        if (state == State.Touching && (furthest = Math.Max(furthest, start.To(now))) > Tap) state = State.Moving;
        var gain = Gain(speed);
        return [new(Does.Move, (now.X - was.X) * gain, (now.Y - was.Y) * gain)];
    }

    public override List<Act> Held()
    {
        if (state != State.Touching || furthest > Still) return [];
        state = State.Dragging;
        // It takes hold of what the pointer was on.
        return [.. Back(), new(Does.Hold)];
    }

    public override List<Act> Ended(bool first, int left, double time, bool isCancelled = false)
    {
        List<Act> acts = [];
        switch (state)
        {
            case State.Touching:
                if (!isCancelled && time - began <= HoldTime) { acts = [.. Back(), new(Does.Click, Count: count)]; tapped = (time, count); }
                state = State.Finished;
                break;
            case State.Dragging when first: acts = [new(Does.LetGo)]; state = State.Finished; break;
            case State.Moving when first: state = State.Finished; break;
            case State.Pair:
                if (isTap && !isCancelled && time - began <= PairTime) acts = [new(Does.RightClick)];
                state = State.Finished;
                break;
            case State.Scrolling: acts = isCancelled ? [] : [new(Does.EndScroll)]; state = State.Finished; break;
            case State.Pinching: state = State.Finished; break;
        }
        if (left == 0) state = State.None;
        return acts;
    }

    public override void Forget() { base.Forget(); tapped = null; }
}

/// The room for the picture, from 0, 0 on, and where the picture lies now, which may be larger. The engine says that.
readonly record struct Glass(double Width, double Height, double Left, double Top, double Right, double Bottom)
{
    public bool IsEmpty => Width <= 0 || Height <= 0 || Right <= Left || Bottom <= Top;

    /// How far the tip of the pointer gets along one side. The whole arrow, which lies to the right of its tip and below it, stays visible as long
    /// as there is more picture there. Sizes are rounded, so less than a point too much is none.
    public static (double Start, double End) Along(double room, double start, double end, double arrow)
    {
        var from = Math.Max(0, start);
        return (from, Math.Max(from, end > room + 0.5 ? room - arrow : Math.Min(room, end)));
    }
    public (double Start, double End) Across => Along(Width, Left, Right, 16);
    public (double Start, double End) Down => Along(Height, Top, Bottom, 24);

    /// A place on the other screen, from 0 to 1, in the window, and back.
    public Place Tip(Place there) => new(Left + there.X * (Right - Left), Top + there.Y * (Bottom - Top));
    public Place There(Place tip) => new(Math.Clamp((tip.X - Left) / (Right - Left), 0, 1), Math.Clamp((tip.Y - Top) / (Bottom - Top), 0, 1));
    public Place Nearest(Place tip) => new(Math.Clamp(tip.X, Across.Start, Across.End), Math.Clamp(tip.Y, Down.Start, Down.End));

    /// How fast a pointer here pushes the picture, in a second. From where its tip can get, so that all four sides are equally fast.
    public (double X, double Y) Push(Place tip) => (Zooming.Push(tip.X - Across.Start, Across.End - Across.Start), Zooming.Push(tip.Y - Down.Start, Down.End - Down.Start));
}

/// The pointer that fingers move, as a place on the other screen from 0 to 1.
sealed class GlassPointer
{
    Place start = new(0.5, 0.5);
    public Place There { get; private set; } = new(0.5, 0.5);

    public void ToMiddle(Glass glass)
    {
        if (!glass.IsEmpty) There = glass.There(new((Math.Max(0, glass.Left) + Math.Min(glass.Width, glass.Right)) / 2, (Math.Max(0, glass.Top) + Math.Min(glass.Height, glass.Bottom)) / 2));
    }
    public void Put(Place tip, Glass glass) { if (glass.IsEmpty) return; There = glass.There(tip); Stay(glass); }
    /// A finger came down.
    public void Began() => start = There;
    public void Back(Glass glass) { There = start; Stay(glass); }
    public void Move(double x, double y, Glass glass) { var tip = glass.Tip(There); Put(new(tip.X + x, tip.Y + y), glass); }
    /// The picture was moved or zoomed, or the room changed. Never out of sight, and not a hair away while it is in sight.
    public void Stay(Glass glass)
    {
        if (glass.IsEmpty) return;
        var tip = glass.Tip(There);
        var near = glass.Nearest(tip);
        if (near.To(tip) > 0.01) There = glass.There(near);
    }
}
