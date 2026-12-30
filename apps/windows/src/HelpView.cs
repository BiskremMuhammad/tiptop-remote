using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;

namespace Tiptop;

/// Which version this is, and where to turn.
sealed partial class HelpView : UserControl
{
    internal static string Version => typeof(HelpView).Assembly.GetName().Version is { } own ? $"{own.Major}.{own.Minor}.{own.Build}" : "";

    readonly Button licences;
    /// Back from the licences the keyboard is where it was.
    public void Return() => licences.Focus(FocusState.Programmatic);

    public HelpView(Action licences)
    {
        var icon = new Image { Width = 72, Height = 72, Source = new BitmapImage { DecodePixelType = DecodePixelType.Logical, DecodePixelWidth = 72, UriSource = new(System.IO.Path.Combine(AppContext.BaseDirectory, "Icon.png")) } };
        AutomationProperties.SetAccessibilityView(icon, AccessibilityView.Raw);
        var name = Ui.Text("Tiptop Remote", Theme.Heading, weight: FontWeights.SemiBold).With(new Thickness(0, 8, 0, 4));
        AutomationProperties.SetHeadingLevel(name, AutomationHeadingLevel.Level1);
        var problem = Ui.Text("This PC has no browser.", Theme.Small, Theme.Accent);
        problem.Visibility = Visibility.Collapsed;
        void Open(string address)
        {
            problem.Visibility = Web.Shows(address) ? Visibility.Collapsed : Visibility.Visible;
            if (problem.Visibility == Visibility.Visible) Ui.Say(problem, problem.Text);
        }

        var version = Ui.Row($"Version {Version}", "", null);
        // To copy it into a mail to support.
        foreach (var text in ((Grid)version).Children.OfType<StackPanel>().SelectMany(words => words.Children.OfType<TextBlock>())) (text.IsTextSelectionEnabled, text.SelectionHighlightColor) = (true, Theme.Selection);

        var page = Ui.Column(24, Ui.Column(0, icon, name, Ui.Text("Your desktops at your fingertips", Theme.Small, Theme.Soft)), Ui.Panel("", version),
            Ui.Panel("", Link("Contact support", true, () => Open(Web.Support), "WhatsApp"), Link("Privacy", true, () => Open(Web.Privacy)), this.licences = Link("Licences", false, licences),
                Link("Developer", true, () => Open(Web.Developer), "biskremer")), problem);
        (page.Width, page.HorizontalAlignment, page.VerticalAlignment, page.Margin) = (560, HorizontalAlignment.Center, VerticalAlignment.Top, new Thickness(24, 8, 24, 48));
        // Below the bar with Done.
        var scroll = new ScrollViewer { Content = page, Margin = new Thickness(0, 48, 0, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        scroll.SizeChanged += (_, e) => page.Width = Math.Clamp(e.NewSize.Width - 48, 0, 560);
        Content = scroll;
    }

    /// All of the row can be pressed. The arrow leads out of the app, the chevron to a page in it.
    static Button Link(string title, bool isInBrowser, Action pressed, string note = "")
    {
        var icon = Ui.Glyph(isInBrowser ? "\uE72A" : "\uE76C", 12).With(down: VerticalAlignment.Center);
        icon.MirroredWhenRightToLeft = true;
        // Windows has no arrow that points up and out.
        if (isInBrowser) (icon.RenderTransformOrigin, icon.RenderTransform) = (new Windows.Foundation.Point(0.5, 0.5), new RotateTransform { Angle = -45 });
        AutomationProperties.SetAccessibilityView(icon, AccessibilityView.Raw);
        var row = Ui.Bare(Ui.Row(title, "", note == "" ? icon : Ui.Across(8, Ui.Line(note, Theme.Small, Theme.Soft), icon)), pressed, Theme.Corner.Inner).Named(title);
        if (isInBrowser) AutomationProperties.SetHelpText(row, note == "" ? "Opens in your browser" : $"{note}. Opens in your browser");
        (row.HorizontalAlignment, row.HorizontalContentAlignment, row.VerticalContentAlignment) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, VerticalAlignment.Stretch);
        // Between the lines above and below. Outside of them the group would cut it off.
        row.FocusVisualMargin = new Thickness(-8, 4, -8, 4);
        row.PointerEntered += (_, _) => icon.Foreground = Theme.Text;
        row.PointerExited += (_, _) => icon.Foreground = Theme.Soft;
        row.AddHandler(PointerPressedEvent, new PointerEventHandler((_, _) => row.Opacity = 0.6), true);
        row.AddHandler(PointerReleasedEvent, new PointerEventHandler((_, _) => row.Opacity = 1), true);
        row.PointerCaptureLost += (_, _) => row.Opacity = 1;
        return row;
    }
}
