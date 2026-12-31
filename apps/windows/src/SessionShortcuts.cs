using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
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
    ShortcutList? list;

    string? OwnKeyName => ShortcutKey.Name(session.ShortcutKeyNow(handle));

    void ShowList(bool shows)
    {
        if (!shows) { HideList(); return; }
        if (list != null) return;
        if (!IsHitTestVisible || Ui.InFront != null || session.IsOver) { session.CloseList(); return; }
        // First, so that no key gets there in between.
        session.HasList = true;
        CloseControls();
        CloseTips(seen: true);
        ForgetButtons();
        ForgetFingers();
        list = new(Lines(), session.Displays, session.Pictures, window.UsesFingers, HideList, ByKey) { Margin = new Thickness(0, HasAll ? 0 : BarHeight, 0, 0) };
        Children.Add(list);
        ShowPictures();
        Motion.To(list, "Opacity", 1, Motion.Quick, start: 0);
        PlaceArrow();
    }

    void HideList()
    {
        if (list == null) return;
        Children.Remove(list);
        list = null;
        ShowPictures();
        session.CloseList();
        session.HasList = false;
        PlaceArrow();
        ShowBar();
        Arrive();
    }

    /// Only what works here and now.
    IEnumerable<(char Key, string Words)> Lines()
    {
        (char Key, string Words)[] all =
        [
            ('D', "Next display"), ('S', "Send files"), ('G', "Get files"), ('F', window.IsFull ? "Exit full screen" : "Full screen"), ('M', "Touch or mouse"), ('C', "Controls"), ('L', "Leave"),
        ];
        return all.Where(line => Can(line.Key));
    }

    bool Can(char key) => key switch { >= '1' and <= '9' => HasDisplay(key - '0'), 'D' => HasDisplays, 'S' => !session.Files.IsSending, 'G' => !session.Files.IsGetting, 'M' => HasTouch, 'F' or 'C' or 'L' => true, _ => false };

    /// Each does what its button does. One that has nothing to do now leaves everything as it is.
    void ByKey(char key)
    {
        if (!IsHitTestVisible || Ui.InFront != null || session.IsOver || !Can(key)) return;
        // It closes the list and the tips itself, and no key gets there in between.
        if (key == 'C') { OpenControls(byKeyboard: true); return; }
        HideList();
        CloseTips(seen: true);
        switch (key)
        {
            case >= '1' and <= '9': ShowDisplay(key - '0'); break;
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

/// The list in the middle of the picture. It lies over all of it: a press beside the card only closes it.
sealed partial class ShortcutList : Grid
{
    const double Around = 16;

    /// Above the lines are the displays, as in Controls: their numbers are keys too.
    public ShortcutList(IEnumerable<(char Key, string Words)> lines, SeenDisplays displays, SmallPictures pictures, bool byFinger, Action close, Action<char> pressed)
    {
        var all = lines.ToArray();
        var wide = byFinger ? 320.0 : 300.0;
        var rows = new StackPanel();
        foreach (var (key, words) in all)
        {
            if (rows.Children.Count > 0) rows.Children.Add(Ui.Rule());
            var cap = new Border
            {
                MinWidth = 30, MinHeight = 30, CornerRadius = new CornerRadius(Theme.Corner.Inner), Background = Theme.Fill, VerticalAlignment = VerticalAlignment.Center,
                Child = Ui.Text(key.ToString(), Theme.Small, null, FontWeights.SemiBold).With(down: VerticalAlignment.Center),
            };
            var text = Ui.Text(words, Theme.Body);
            (text.TextAlignment, text.HorizontalAlignment, text.VerticalAlignment) = (TextAlignment.Left, HorizontalAlignment.Left, VerticalAlignment.Center);
            SetColumn(text, 1);
            var line = new Grid { ColumnSpacing = 14, Children = { cap, text } };
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var row = Ui.Bare(line, () => pressed(key)).Named($"{key}, {words}");
            (row.MinHeight, row.IsTabStop) = (byFinger ? 52 : 44, false);
            (row.HorizontalAlignment, row.HorizontalContentAlignment) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch);
            Ui.Sinks(row);
            rows.Children.Add(row);
        }
        var picker = new DisplayPicker(displays, pictures, wide - 2 * Around - 2, byFinger, number => pressed((char)('0' + number))).With(new Thickness(0, 0, 0, 16));
        var scroll = new ScrollViewer { Content = Ui.Column(0, picker, rows), VerticalScrollBarVisibility = ScrollBarVisibility.Auto, IsTabStop = false };
        var card = new Border
        {
            Background = Theme.Panel, BorderBrush = Theme.Line, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(Theme.Corner.Card),
            Padding = new Thickness(Around), Child = Ui.Fades(scroll),
        };
        var place = Ui.Lift(card).With(across: HorizontalAlignment.Center, down: VerticalAlignment.Center);
        place.Width = wide;
        SizeChanged += (_, e) => card.MaxHeight = Math.Max(e.NewSize.Height - 2 * Around, 160);

        var beside = new Border { Background = Theme.Clear };
        // Not before the button is up again, or its release would be the other computer's.
        beside.PointerPressed += (_, e) => { beside.CapturePointer(e.Pointer); e.Handled = true; };
        beside.PointerReleased += (_, e) => { e.Handled = true; close(); };
        PointerWheelChanged += (_, e) => e.Handled = true;
        Children.Add(beside);
        Children.Add(place);

        AutomationProperties.SetName(this, "Shortcuts");
        Loaded += (_, _) => Ui.Say(card, $"Shortcuts. {string.Join(" ", all.Select(line => $"{line.Key}, {line.Words}."))}");
    }
}
