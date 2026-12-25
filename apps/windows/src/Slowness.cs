namespace Tiptop;

/// Whether the connection to an open computer is slow. The same as `Slowness` in RemoteKit. Few pictures don't count, because a still screen sends none.
sealed class Slowness
{
    /// From `Slow` on, one feels it while typing. `Silent` without an answer is as bad.
    static readonly TimeSpan Slow = TimeSpan.FromMilliseconds(200), Silent = TimeSpan.FromSeconds(2);
    /// It comes and goes only after as many looks in a row, or it would flicker.
    const int Looks = 3;

    bool isSlow;
    int others;

    /// Call it every second. `roundTrip`: of the newest answer. `silence`: how long ago that came, or since the beginning.
    public bool Look(TimeSpan? roundTrip, TimeSpan silence)
    {
        var isBad = silence > Silent || roundTrip >= Slow;
        others = isBad == isSlow ? 0 : others + 1;
        if (others == Looks) (isSlow, others) = (isBad, 0);
        return isSlow;
    }
}
