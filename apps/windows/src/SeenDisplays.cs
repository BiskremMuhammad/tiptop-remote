namespace Tiptop;

/// The displays of the open computer, as the person sees them. What may be clicked and typed meanwhile only the engine decides. On the window's
/// thread. `letGo`: nothing may stay held over there. `show`: asks for a display, false if it is gone. `after`: does something later, and gives
/// back how to stop that. `quiet`: how many seconds ago the last piece of a picture arrived.
sealed class SeenDisplays(Action letGo, Func<uint, bool> show, Func<double, Action, Action> after, Func<double>? quiet = null)
{
    public abstract record Note
    {
        public sealed record CannotShow(int Number) : Note;
        public sealed record Gone(int Number) : Note;
        /// Something was typed before the first click on this display.
        public sealed record ClickFirst : Note;

        public string Words(bool byFinger) => this switch
        {
            CannotShow { Number: var number } => $"Can’t show {DisplayShapes.Name(number)}",
            Gone { Number: var number } => $"{DisplayShapes.Name(number)} was disconnected",
            _ => byFinger ? "Tap where you want to type" : "Click where you want to type",
        };
    }

    /// `Longest`: the old picture may move, and its pieces count too.
    const double Slow = 1, Patience = 5, Longest = 20;
    IReadOnlyList<Desk> all = [];
    /// Chosen, and not there yet.
    uint? wanted;
    /// Of the one that was shown and is unplugged. It is said once another one is there.
    int? gone;
    Action? waiting, leaving;

    /// What one can choose from: two or more, or none.
    public IReadOnlyList<Desk> List => all.Count > 1 ? all : [];
    /// In the picture on the screen.
    public uint? Shown { get; private set; }
    /// The one that was chosen last, also before its picture is there.
    public uint? Aim => wanted ?? Shown;
    /// The number of the one that is waited for, once that takes longer.
    public int? SlowNumber { get; private set; }
    public Note? What { get; private set; }

    public event Action? Changed;
    /// Another one is on the screen, with its number.
    public event Action<int?>? Switched;
    /// The person chose one.
    public event Action? Chose;

    int? Number(uint? id)
    {
        for (var i = 0; i < all.Count; i++) if (all[i].Id == id) return i + 1;
        return null;
    }

    public void Choose(uint id)
    {
        if (Number(id) is not { } number || id == (wanted ?? Shown)) return;
        letGo();
        if (!show(id)) return;
        Chose?.Invoke();
        Stop();
        // Back to the one that is there: that ends it.
        wanted = id == Shown ? null : id;
        if (What is not Note.Gone) Say(null);
        if (wanted != null) waiting = after(Slow, () => { SlowNumber = number; waiting = after(Patience - Slow, () => GiveUp(number, Patience)); Changed?.Invoke(); });
        Changed?.Invoke();
    }

    /// 1 is the first. Nothing happens if there is none.
    public void ChooseNumber(int number) { if (number > 0 && number <= List.Count) Choose(List[number - 1].Id); }
    /// Pressed again while it still changes, it goes one further.
    public void Next() { if (DisplayShapes.Next(List, wanted ?? Shown) is { } next) Choose(next.Id); }

    void GiveUp(int number, double waited)
    {
        // On a slow line it may be on its way.
        if (quiet?.Invoke() is { } now && now < Patience && waited < Longest)
        {
            var more = Math.Min(Patience - now, Longest - waited);
            waiting = after(more, () => GiveUp(number, waited + more));
            return;
        }
        // So that it can't come late, by surprise.
        if (Shown is { } old) show(old);
        Fail(number);
        Changed?.Invoke();
    }

    void Fail(int number)
    {
        Stop();
        wanted = null;
        Say(new Note.CannotShow(number), 10);
    }

    public void Listed(IReadOnlyList<Desk> now)
    {
        // The list also comes when that one can't be shown.
        var failed = Number(wanted);
        if (now.Any(one => one.Id == Shown)) gone = null; else gone = Number(Shown) ?? gone;
        all = now;
        // Everything is on the one that is left.
        if (now.Count == 1 && What is Note.ClickFirst) Say(null);
        // Without the one that is shown the other computer chooses, and that is what there is to say.
        if (gone != null) { Stop(); wanted = null; }
        else if (failed is { } number)
        {
            if (Shown is { } old) show(old);
            Fail(number);
        }
        Changed?.Invoke();
    }

    /// Whether a picture of this one would be another one than before.
    public bool IsOther(uint? id) => id != null && Shown != null && Shown != id;

    /// Its first picture is on the screen. Null: the other computer knows only its main one.
    public void Sees(uint? id)
    {
        if (id == null || id == Shown) return;
        var isOther = IsOther(id);
        Shown = id;
        // It may be one on the way to the one that was asked for last. Then the waiting goes on.
        if (id == wanted) { Stop(); wanted = null; }
        if (isOther)
        {
            if (gone is { } number) Say(new Note.Gone(number), 4); else Say(null);
            gone = null;
            Switched?.Invoke(Number(id));
        }
        Changed?.Invoke();
    }

    /// With one display left typing goes on without a click.
    public void TypedInVain() { if (List.Count == 0 || What is Note.ClickFirst) return; Say(new Note.ClickFirst()); Changed?.Invoke(); }
    /// On the picture, left or right. From then on typing goes there.
    public void Clicked() { if (What is Note.ClickFirst) Close(); }
    public void Close() { if (What == null) return; Say(null); Changed?.Invoke(); }
    public void End() { Stop(); leaving?.Invoke(); }

    void Stop() { waiting?.Invoke(); (waiting, SlowNumber) = (null, null); }

    /// `time`: how long it stays. Without one until it is closed.
    void Say(Note? what, double? time = null)
    {
        leaving?.Invoke();
        (leaving, What) = (null, what);
        if (time is { } seconds) leaving = after(seconds, Close);
    }
}
