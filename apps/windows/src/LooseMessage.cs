using Microsoft.UI.Dispatching;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;

namespace Tiptop;

/// A message that has no computer to stand with. It goes by itself once it was there to be read, or when it is pressed.
sealed partial class LooseMessage : Grid
{
    readonly TextBlock name = Ui.Text("", weight: FontWeights.SemiBold), words = Ui.Text("", color: Theme.Accent);
    readonly Button all;
    readonly DispatcherQueueTimer reading;
    Trouble? shown;

    public LooseMessage(double size, Action forget)
    {
        (name.FontSize, words.FontSize, words.TextWrapping, name.TextWrapping) = (size, size, TextWrapping.Wrap, TextWrapping.Wrap);
        all = Ui.Bare(Ui.Column(3, name, words), forget, Theme.Corner.Group);
        all.Padding = new Thickness(20, 12, 20, 12);
        Children.Add(Ui.Lift(new Border { Background = Theme.Panel, CornerRadius = new CornerRadius(Theme.Corner.Group), Child = all }, down: 8, blur: 36));
        (MaxWidth, HorizontalAlignment, Visibility) = (420, HorizontalAlignment.Center, Visibility.Collapsed);
        reading = DispatcherQueue.CreateTimer();
        (reading.Interval, reading.IsRepeating) = (TimeSpan.FromSeconds(10), true);
        // Whoever listens may need longer, and presses it.
        reading.Tick += (_, _) => { if (!AutomationPeer.ListenerExists(AutomationEvents.LiveRegionChanged)) forget(); };
    }

    /// Null: there is nothing to say here. The time begins when it can be seen.
    public void Show(Trouble? now)
    {
        if (ReferenceEquals(shown, now)) return;
        shown = now;
        reading.Stop();
        Visibility = now == null ? Visibility.Collapsed : Visibility.Visible;
        if (now == null) return;
        (name.Text, name.Visibility, words.Text) = (now.Name ?? "", now.Name == null ? Visibility.Collapsed : Visibility.Visible, now.Words);
        all.Named(now.Spoken);
        Motion.To(this, "Opacity", 1, Motion.Soon, start: 0);
        reading.Start();
    }
}
