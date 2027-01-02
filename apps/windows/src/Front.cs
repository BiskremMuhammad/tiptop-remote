namespace Tiptop;

/// Whether somebody has the app in front of them: its window is the active one and can be seen, and this PC isn't locked,
/// asleep or showing another person's desktop. Only then other computers are asked for their wallpapers.
/// Everything here is on the window's thread.
sealed class Front
{
    [Flags]
    enum Away { Nowhere = 0, Locked = 1, Elsewhere = 2, Asleep = 4, Unknown = 8 }

    bool isActive, isShown;
    /// Nobody has said yet whether this PC is locked, so it counts as locked.
    Away away = Away.Unknown;

    public bool Is { get; private set; }
    /// Told only when `Is` became another.
    public event Action? Changed;
    /// The window can be seen and somebody can be here, also while another one is the active one. Otherwise the app is in the background: minimised, closed
    /// to the icon near the clock, or this PC is locked, asleep or showing another person's desktop.
    public bool IsOpen { get; private set; }
    public event Action? Opened;

    public void Activated(bool now) { isActive = now; Look(); }
    /// Not minimised, and not closed to the icon near the clock.
    public void Shown(bool now) { isShown = now; Look(); }

    /// What Windows answered when the app started, which it may also do by itself behind the lock screen. Ask only after
    /// listening for `Hear`, so that nothing gets lost in between. Null: no answer.
    public void Started(bool? isLocked)
    {
        if (isLocked == true) away |= Away.Locked;
        if (isLocked != null) away &= ~Away.Unknown;
        Look();
    }

    /// Somebody clicked or typed in the window, which nobody can behind the lock screen. This only stands in for a missing
    /// answer. It never overrules Windows. That the window became the active one says nothing: it does that behind the lock screen too.
    public void Touched() { away &= ~Away.Unknown; Look(); }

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
        var isOpen = isShown && away == Away.Nowhere;
        if (isOpen != IsOpen) { IsOpen = isOpen; Opened?.Invoke(); }
        var now = isActive && isShown && away == Away.Nowhere;
        if (now == Is) return;
        Is = now;
        Changed?.Invoke();
    }
}
