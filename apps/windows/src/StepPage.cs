using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Shapes;
using Windows.System;

namespace Tiptop;

/// One step of adding a device, in place of everything else. It begins at the same place whatever is on it, and scrolls when that is too much.
sealed partial class StepPage : Grid
{
    /// The part that moves the window. The page lies over the usual one.
    public readonly Border Drag = new() { Background = Theme.Clear };
    readonly MainWindow window;
    readonly ColumnDefinition captions = new();
    readonly Action? refresh;

    /// `spoken`: what a screen reader says when the page comes. `cancel`: leaves all of it. `refresh`: for what changes while the page stays, so that the keyboard stays where it is.
    public StepPage(MainWindow window, string spoken, TextBlock title, StackPanel content, Action? cancel = null, Action? refresh = null)
    {
        (this.window, this.refresh) = (window, refresh);
        Background = Theme.Base;
        (TabFocusNavigation, IsTabStop, UseSystemFocusVisuals) = (KeyboardNavigationMode.Cycle, true, false);
        content.Padding = new Thickness(24, 0, 24, 16);
        var scroll = new ScrollViewer { Content = content, IsTabStop = false, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        SizeChanged += (_, e) => scroll.Margin = new Thickness(0, Math.Max(48, e.NewSize.Height * 0.23), 0, 0);
        var bar = new Grid { Height = 48, VerticalAlignment = VerticalAlignment.Top };
        foreach (var column in (ColumnDefinition[])[new() { Width = new GridLength(1, GridUnitType.Star) }, new() { Width = GridLength.Auto }, captions]) bar.ColumnDefinitions.Add(column);
        bar.Children.Add(Drag);
        if (cancel != null)
        {
            var leave = Ui.Quiet("Cancel", cancel).On(VirtualKey.Escape).With(down: VerticalAlignment.Center);
            SetColumn(leave, 1);
            bar.Children.Add(leave);
        }
        foreach (var part in (UIElement[])[new Rectangle { Fill = Theme.Glow }, scroll, bar]) Children.Add(part);
        Tapped += (_, e) => e.Handled = true;
        if (spoken != "") AutomationProperties.SetName(this, title.Text);
        Loaded += (_, _) =>
        {
            // No button is ready to be pressed by a key that was meant for something else.
            if (!Ui.IsInside(FocusManager.GetFocusedElement(XamlRoot) as DependencyObject, this)) Focus(FocusState.Programmatic);
            if (spoken != "") Ui.Say(title, spoken);
            window.Layout();
        };
        Refresh();
    }

    public void Refresh()
    {
        captions.Width = new GridLength(window.CaptionWidth);
        var had = XamlRoot is { } root ? FocusManager.GetFocusedElement(root) as Button : null;
        refresh?.Invoke();
        // From a button that is off now, Windows would take the keyboard to the next one, and that may be "Cancel".
        if (had is { IsEnabled: false } or { Visibility: Visibility.Collapsed } && Ui.IsInside(had, this)) Focus(FocusState.Programmatic);
    }
}
