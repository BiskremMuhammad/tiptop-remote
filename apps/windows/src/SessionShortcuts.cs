using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Tiptop.Engine;

namespace Tiptop;

/// The one key that is Tiptop's own in an open computer. The engine holds it back and says what was pressed with it.
static class ShortcutKey
{
    /// What counts now: what the person chose, or what the keyboard in use needs.
    public static OwnKey Now(Settings settings, nint window) => settings.ShortcutKey ?? EngineTools.ShortcutKeyWithoutChoice(window);
    /// As it is printed, in the middle of a line. Nothing: there is none.
    public static string? Name(OwnKey key) => key switch { OwnKey.RightAlt => "right Alt", OwnKey.RightControl => "right Ctrl", _ => null };
}

/// Shortcuts: that key with a letter, or the list of them while it is held alone.
sealed partial class SessionView
{
    ShortcutRow? list;
    /// The one that was let go of, for as long as one still sees it.
    ShortcutRow? fading;

    string? OwnKeyName => ShortcutKey.Name(session.ShortcutKeyNow(handle));

    /// The engine says when it comes, and that the key was let go. Then it only fades.
    void ShowList(bool shows)
    {
        if (!shows) { HideList(fades: true); return; }
        if (list != null) return;
        if (!TakesShortcuts) { session.CloseList(); return; }
        // First, so that no click gets there in between.
        session.HasList = true;
        // One may have come in between.
        session.LetGoThere();
        CloseControls();
        CloseTips(seen: true);
        ForgetButtons();
        ForgetFingers();
        DropFading();
        var row = list = new(session, window.IsFull, Can, () => list?.Fade(), ByKey, ByNumber);
        row.Gone += () => { if (row == list) HideList(); else if (row == fading) DropFading(); };
        PlaceList();
        Children.Add(row);
        ShowPictures();
        PlaceArrow();
    }

    /// Below the bar, if there is one.
    void PlaceList() { foreach (var row in (ShortcutRow?[])[list, fading]) if (row != null) row.Margin = new Thickness(0, HasAll ? 0 : BarHeight, 0, 0); }

    /// The keys and the mouse are the other computer's again at once, also while one still sees it fade.
    void HideList(bool fades = false)
    {
        if (!fades) DropFading();
        if (list is not { } row) return;
        DropFading();
        list = null;
        session.CloseList();
        session.HasList = false;
        if (fades) { fading = row; row.LetThrough(); row.Fade(); } else Children.Remove(row);
        ShowPictures();
        PlaceArrow();
        ShowBar();
        Arrive();
    }

    void DropFading()
    {
        if (fading == null) return;
        Children.Remove(fading);
        fading = null;
        ShowPictures();
    }

    bool TakesShortcuts => IsHitTestVisible && Ui.InFront == null && !session.IsOver;

    bool Can(char key) => key switch { 'D' => HasDisplays, 'S' => !session.Files.IsSending, 'G' => !session.Files.IsGetting, 'M' => HasTouch, 'F' or 'C' or 'L' => true, _ => false };

    /// Each does what its button does, and at once. One that has nothing to do now leaves everything as it is. The list stays until it has faded, and
    /// keeps what isn't ours away as long as the key is held.
    void ByKey(char key)
    {
        if (key is >= '1' and <= '9') { ByNumber(key - '0'); return; }
        if (!TakesShortcuts || !Can(key)) return;
        list?.Choose(key);
        // It closes the list and the tips itself, and no key gets there in between.
        if (key == 'C') { OpenControls(byKeyboard: true); return; }
        CloseTips(seen: true);
        switch (key)
        {
            case 'D': NextDisplay(); break;
            case 'S': Choose(); break;
            case 'G': CloseControls(); session.Files.Get(); break;
            case 'F': window.ToggleFullScreen(); break;
            case 'M':
                CloseControls();
                ForgetFingers();
                session.TouchIsMouse = !session.TouchIsMouse;
                PlaceArrow();
                break;
            case 'L': session.Leave(); break;
        }
    }

    /// The keys end at 9. The pictures don't.
    void ByNumber(int display)
    {
        if (!TakesShortcuts || !HasDisplay(display)) return;
        list?.ChooseDisplay(display);
        CloseTips(seen: true);
        ShowDisplay(display);
    }

    /// Words hang below the round button.
    bool isHanging;

    /// The mouse resting on a button says its shortcut too.
    void ShowHints()
    {
        var own = OwnKeyName;
        string Hint(string words, char key) => own == null ? words : $"{words}, {own} + {key}";
        ToolTipService.SetToolTip(next, Hint("Next display", 'D'));
        ToolTipService.SetToolTip(tune, Hint("Controls", 'C'));
        ToolTipService.SetToolTip(full, own == null ? null : Hint((string)full.Content, 'F'));
        ToolTipService.SetToolTip(leave, own == null ? null : Hint("Leave", 'L'));
        // They would cover what hangs below it.
        if (isHanging) round?.Hint(null, null); else round?.Hint(Hint("Controls", 'C'), Hint("Next display", 'D'));
    }
}
