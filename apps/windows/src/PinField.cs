using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Shapes;
using Windows.System;

namespace Tiptop;

/// Six dots. Deliberately not a text box: Windows and password managers have nothing to fill in, save or suggest.
sealed partial class PinField : UserControl
{
    readonly Ellipse[] dots = [.. Enumerable.Range(0, 6).Select(_ => new Ellipse { Width = 11, Height = 11, Fill = Theme.Line })];
    readonly Action<string> done;
    readonly string label;
    string digits = "";

    /// `news` is said before the field says its own name.
    public PinField(string label, Action<string> done, string? news = null)
    {
        (this.label, this.done) = (label, done);
        var row = Ui.Across(14, dots).With(across: HorizontalAlignment.Center, down: VerticalAlignment.Center);
        var box = new Border { Width = 190, Height = 46, CornerRadius = new CornerRadius(14), Background = Theme.Fill, BorderBrush = Theme.Accent, Child = row };
        Content = box;
        HorizontalAlignment = HorizontalAlignment.Center;
        (IsTabStop, UseSystemFocusVisuals) = (true, false);
        GotFocus += (_, _) => box.BorderThickness = new Thickness(1.5);
        LostFocus += (_, _) => box.BorderThickness = new Thickness(0);
        Tapped += (_, _) => Focus(FocusState.Pointer);
        Loaded += (_, _) =>
        {
            if (news != null) Ui.Say(this, news);
            Focus(FocusState.Programmatic);
        };
        Unloaded += (_, _) => Type("");
    }

    protected override void OnKeyDown(KeyRoutedEventArgs e)
    {
        // Digits by position on the number row would be wrong on some keyboards, but Windows names them the same on all.
        var digit = e.Key switch
        {
            >= VirtualKey.Number0 and <= VirtualKey.Number9 => e.Key - VirtualKey.Number0,
            >= VirtualKey.NumberPad0 and <= VirtualKey.NumberPad9 => e.Key - VirtualKey.NumberPad0,
            _ => -1,
        };
        if (e.Key == VirtualKey.Back) { Type(digits.Length > 0 ? digits[..^1] : ""); e.Handled = true; }
        else if (digit >= 0 && !e.KeyStatus.WasKeyDown) { Press((char)('0' + digit)); e.Handled = true; }
        base.OnKeyDown(e);
    }

    public void Press(char digit)
    {
        Type(digits + digit);
        if (digits.Length < 6) return;
        var pin = digits;
        Type("");
        done(pin);
    }

    void Type(string now)
    {
        digits = now;
        for (var i = 0; i < 6; i++) dots[i].Fill = i < digits.Length ? Theme.Text : Theme.Line;
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    /// Says how many numbers were typed, never which.
    sealed partial class Peer(PinField owner) : FrameworkElementAutomationPeer(owner), IValueProvider
    {
        protected override string GetNameCore() => owner.label;
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Custom;
        protected override bool IsPasswordCore() => true;
        protected override object GetPatternCore(PatternInterface pattern) => pattern == PatternInterface.Value ? this : base.GetPatternCore(pattern);
        public bool IsReadOnly => true;
        public string Value => $"{owner.digits.Length} of 6 numbers typed";
        public void SetValue(string value) { }
    }
}
