using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace Tiptop;

/// The other computer's displays: the button to the next one, what shows while it changes, and what is said about it.
sealed partial class SessionView
{
    /// It takes longer than usual.
    readonly Border wait = new() { CornerRadius = new CornerRadius(18), Padding = new Thickness(16, 6, 16, 6), MinHeight = 36, IsHitTestVisible = false, Background = Theme.Panel, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed };
    readonly TextBlock waitWords = Ui.Line("", Theme.Small);
    /// Nothing to see: a screen reader hears here which one it is.
    readonly TextBlock voice = new() { IsHitTestVisible = false };
    /// The new picture comes out of the dark.
    readonly Rectangle dark = new() { Fill = Theme.Black, Opacity = 0, IsHitTestVisible = false };

    /// The pointer of the other computer isn't on this display yet.
    bool isElsewhere;

    // MARK: For shortcuts

    /// D does something.
    internal bool HasDisplays => session.Displays.List.Count > 0;
    /// So does this one of the keys 1 to 9.
    internal bool HasDisplay(int number) => number > 0 && number <= session.Displays.List.Count;
    internal void ShowDisplay(int number) { if (HasDisplay(number) && Bares()) session.Displays.ChooseNumber(number); }
    internal void NextDisplay() { if (HasDisplays && Bares()) session.Displays.Next(); }

    /// Nothing is in front of the picture any more. False while Tiptop asks something.
    bool Bares()
    {
        if (!IsHitTestVisible || Ui.InFront != null) return false;
        CloseTips(seen: true);
        CloseControls();
        return true;
    }

    void MakeDisplays()
    {
        var ring = Ui.Busy();
        (ring.Width, ring.Height) = (14, 14);
        wait.Child = Ui.Across(8, ring.With(down: VerticalAlignment.Center), waitWords);
        Children.Add(voice);
        Children.Add(dark);
        Children.Add(wait);
        Loaded += (_, _) => { session.Displays.Changed += ShowDisplays; session.Displays.Switched += Switched; session.LetsGo += LetGo; ShowDisplays(); };
        Unloaded += (_, _) => { session.Displays.Changed -= ShowDisplays; session.Displays.Switched -= Switched; session.LetsGo -= LetGo; };
    }

    void LetGo() { pressed.Clear(); ForgetFingers(); }

    void ShowDisplays()
    {
        next.Visibility = HasDisplays ? Visibility.Visible : Visibility.Collapsed;
        // Before the first picture nobody has seen where it stands.
        round?.Offer(HasDisplays, stays: session.HasPicture);
        var number = session.Displays.SlowNumber;
        var isNew = number != null && wait.Visibility == Visibility.Collapsed;
        wait.Visibility = number != null ? Visibility.Visible : Visibility.Collapsed;
        if (number is { } slow) waitWords.Text = $"{DisplayShapes.Name(slow)}…";
        if (isNew)
        {
            Motion.To(wait, "Opacity", 1, Motion.Soon, start: 0);
            Ui.Say(waitWords, waitWords.Text);
        }
        ShowFiles();
        FitBar();
    }

    /// The first picture of another display is there.
    void Switched(int? number)
    {
        // The picture is there a moment before this. What was pressed in between is held on the new one, and its release wouldn't go there.
        var isHeld = pressed.Count > 0 || reads.IsDragging;
        LetGo();
        if (isHeld) session.LetGoThere();
        StopGliding();
        last = default;
        hasPlace = false;
        PlaceArrow();
        Motion.To(dark, "Opacity", 0, Motion.Quick, start: 1);
        isElsewhere = true;
        Arrive();
        if (number is { } now) Ui.Say(voice, DisplayShapes.Name(now));
    }

    /// Over there the pointer is still on the old display, and scrolling would go there. With something in front of the picture this waits.
    void Arrive()
    {
        if (!isElsewhere || controls != null || tips != null || list != null) return;
        isElsewhere = false;
        if (session.TouchIsMouse && !hasOwnPointer) session.Pointer(pointer.There.X, pointer.There.Y);
        else if (hasOwnPointer && Cursor() is { } at) PointThere(at);
        else session.Pointer(0.5, 0.5);
    }

    /// Where the mouse is, seen from the picture.
    Windows.Foundation.Point? Cursor()
    {
        if (!Native.GetCursorPos(out var now)) return null;
        var corner = new Native.Place();
        Native.ClientToScreen(window.Handle, ref corner);
        var scale = XamlRoot.RasterizationScale;
        return new((now.X - corner.X) / scale, (now.Y - corner.Y) / scale - panel.Margin.Top);
    }

    /// Like what is said about files, and at the same place.
    StackPanel About(SeenDisplays.Note note)
    {
        var words = Ui.Line(note.Words(window.UsesFingers), Theme.Small, note is SeenDisplays.Note.CannotShow ? Theme.Accent : null);
        ToolTipService.SetToolTip(words, words.Text);
        if (note is not SeenDisplays.Note.ClickFirst) return Ui.Across(0, words);
        var close = Ui.Quiet("", session.Displays.Close).Named("Close");
        (close.Content, close.Width, close.Padding) = (Ui.Glyph("\uE711", 11), 30, new Thickness(0));
        return Ui.Across(4, words, close);
    }
}
