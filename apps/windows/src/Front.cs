namespace Tiptop;

/// Whether somebody has the app in front of them: its window is the active one and can be seen, and this PC isn't locked,
/// asleep or showing another person's desktop. Only then other computers are asked for their wallpapers.
/// Everything here is on the window's thread.
sealed class Front
{
    [Flags]
    enum Away { Nowhere = 0, Locked = 1, Elsewhere = 2, Asleep = 4 }

    bool isActive, isShown;
    Away away;

    public bool Is { get; private set; }
    /// Told only when `Is` became another.
    public event Action? Changed;

    public void Activated(bool now) { isActive = now; Look(); }
    /// Not minimised, and not closed to the icon near the clock.
    public void Shown(bool now) { isShown = now; Look(); }

    /// What Windows tells every window. A window may stay the active one behind the lock screen, so that alone isn't enough.
    public void Hear(uint message, nint what)
    {
        const uint sessionChanged = 0x2B1, power = 0x218;
        away = (message, (long)what) switch
        {
            (sessionChanged, 7) => away | Away.Locked,
            // Whoever unlocks it is here, whatever was missed before.
            (sessionChanged, 8) => Away.Nowhere,
            // To another person, or a remote desktop that was closed. Coming back can end at the lock screen.
            (sessionChanged, 2 or 4) => away | Away.Elsewhere,
            (sessionChanged, 1 or 3) => away & ~Away.Elsewhere,
            (power, 4) => away | Away.Asleep,
            (power, 7 or 18) => away & ~Away.Asleep,
            _ => away,
        };
        Look();
    }

    void Look()
    {
        var now = isActive && isShown && away == Away.Nowhere;
        if (now == Is) return;
        Is = now;
        Changed?.Invoke();
    }
}
