using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.System;

namespace Tiptop;

/// A name that turns into a text field when you click it.
sealed partial class NameField : Grid
{
    /// Someone is typing a name. Until they are done, the screens leave it alone and no key presses a button.
    public static bool IsOpen { get; private set; }

    readonly string name, placeholder;
    readonly double size;
    /// In the list it is only there while somebody types, and as wide as its row.
    readonly bool isInRow;
    readonly Action<string> save;
    readonly Action closed;
    readonly TextBlock line;
    readonly Button shown;
    TextBox? box;

    /// `label` says what a click does. `closed`: the screen may change again.
    public NameField(string name, string label, double size, Action<string> save, Action closed, string placeholder = "Name", bool isInRow = false)
    {
        (this.name, this.size, this.save, this.closed, this.placeholder, this.isInRow) = (name, size, save, closed, placeholder, isInRow);
        line = Ui.Line(name == "" ? placeholder : name, size, name == "" ? Theme.Soft : null, IsBig ? FontWeights.SemiBold : FontWeights.Medium);
        line.MaxWidth = IsBig ? 420 : 300;
        var pencil = Ui.Glyph("\uE70F", IsBig ? 15 : 11).With(down: VerticalAlignment.Center);
        shown = Ui.Bare(Ui.Across(IsBig ? 10 : 7, line, pencil), Edit, 8).Named(label);
        // So that the name itself is in the middle, not the name with its pencil.
        shown.Padding = new Thickness(IsBig ? 25 : 0, 0, 0, 0);
        shown.HorizontalAlignment = HorizontalAlignment = IsBig ? HorizontalAlignment.Center : HorizontalAlignment.Left;
        if (isInRow) HorizontalAlignment = HorizontalAlignment.Stretch;
        else Children.Add(shown);
        Unloaded += (_, _) => Finish(true);
    }

    bool IsBig => size > 15;

    public void Edit()
    {
        if (box != null) return;
        IsOpen = true;
        var own = box = Ui.Field(placeholder, placeholder, size, IsBig || isInRow ? 44 : 32);
        (own.Text, own.MaxLength, own.Width, own.FontWeight) = (name, 100, IsBig ? 360 : 260, IsBig ? FontWeights.SemiBold : FontWeights.Medium);
        own.TextAlignment = IsBig ? TextAlignment.Center : TextAlignment.Left;
        if (isInRow)
        {
            (own.Width, own.FontWeight) = (double.NaN, FontWeights.SemiBold);
            own.Resources["TextControlBorderThemeThicknessFocused"] = new Thickness(1.5);
            own.Resources["TextControlBorderBrushFocused"] = Theme.Accent;
        }
        // A little higher than the name, and nothing around it moves. In a list the letters stay where they are, too.
        var extra = (own.Height - size * 1.33) / 2;
        own.Margin = new Thickness(IsBig || isInRow ? 0 : -own.Padding.Left, -extra, 0, -extra);
        // Its menus would take the focus, which ends the typing.
        (own.ContextFlyout, own.SelectionFlyout) = (null, null);
        own.Loaded += (_, _) => { own.Focus(FocusState.Programmatic); own.SelectAll(); };
        own.KeyDown += (_, e) =>
        {
            if (e.Key is not (VirtualKey.Enter or VirtualKey.Escape)) return;
            e.Handled = true;
            Finish(e.Key == VirtualKey.Enter);
        };
        own.LostFocus += (_, _) => Finish(true);
        Children.Clear();
        Children.Add(own);
    }

    void Finish(bool keep)
    {
        if (box is not { } own) return;
        box = null;
        var typed = own.Text.Trim();
        var isNew = keep && typed != name;
        if (isNew && typed != "") line.Text = typed;
        Children.Clear();
        if (!isInRow) Children.Add(shown);
        // Not in the middle of the key press that ended it.
        DispatcherQueue.TryEnqueue(() =>
        {
            IsOpen = false;
            if (isNew) save(typed);
            closed();
        });
    }
}
