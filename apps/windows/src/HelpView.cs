using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;

namespace Tiptop;

/// Which version this is, and where to turn.
sealed partial class HelpView : UserControl
{
    /// The name as it was given. The numbers that Windows keeps lose the zero of 1.27.0105.
    internal static string Version => (typeof(HelpView).Assembly.GetCustomAttributes(typeof(System.Reflection.AssemblyInformationalVersionAttribute), false) is [System.Reflection.AssemblyInformationalVersionAttribute own]) ? own.InformationalVersion : "";

    readonly Button licences;
    /// Back from the licences the keyboard is where it was.
    public void Return() => licences.Focus(FocusState.Programmatic);

    /// `versions`: null when a store brings new ones.
    public HelpView(Action licences, NewVersions? versions, Settings settings)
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

        // The note and the button stay the same ones, so that the keyboard stays where it is.
        TextBlock note = Ui.Text("", 13, Theme.Soft);
        var (side, busy, waits) = (new Grid { MinWidth = 1 }, Ui.Busy(), "");
        var press = Ui.Link("", () => _ = versions?.Press());
        press.Margin = new Thickness(0, 0, -10, 0);
        var version = versions == null ? Ui.Row($"Version {Version}", "", null) : Ui.Row($"Version {Version}", note, side);
        if (versions != null)
        {
            (busy.HorizontalAlignment, busy.VerticalAlignment, press.VerticalAlignment) = (HorizontalAlignment.Right, VerticalAlignment.Center, VerticalAlignment.Center);
            AutomationProperties.SetAccessibilityView(busy, AccessibilityView.Raw);
            side.Children.Add(press);
            side.Children.Add(busy);
            void Show()
            {
                (note.Text, note.Foreground, note.Visibility) = (versions.Words, versions.IsProblem ? Theme.Accent : Theme.Soft, versions.Words == "" ? Visibility.Collapsed : Visibility.Visible);
                (press.Visibility, busy.Visibility) = versions.Button == null ? (Visibility.Collapsed, Visibility.Visible) : (Visibility.Visible, Visibility.Collapsed);
                busy.IsActive = versions.Button == null;
                if (versions.Button is { } words && press.Content as string != words) { press.Content = words; press.Named(words); }
                if (waits != versions.Said && versions.Said != "" && IsLoaded) Ui.Say(this, versions.Said);
                waits = versions.Said;
            }
            Show();
            Loaded += (_, _) => { versions.Changed += Show; Show(); };
            Unloaded += (_, _) => versions.Changed -= Show;
        }
        // To copy it into a mail to support.
        foreach (var text in ((Grid)version).Children.OfType<StackPanel>().SelectMany(words => words.Children.OfType<TextBlock>())) (text.IsTextSelectionEnabled, text.SelectionHighlightColor) = (true, Theme.Selection);

        var page = Ui.Column(24, Ui.Column(0, icon, name, Ui.Text("Your desktops at your fingertips", Theme.Small, Theme.Soft)), Ui.Panel("", version, versions == null ? null : ByItself(settings)),
            Ui.Panel("", Link("Contact support", true, () => Open(Web.Support), "WhatsApp"), Link("Privacy", true, () => Open(Web.Privacy)), this.licences = Link("Licences", false, licences),
                Link("Developer", true, () => Open(Web.Developer), "biskremer")), problem);
        (page.Width, page.HorizontalAlignment, page.VerticalAlignment, page.Margin) = (560, HorizontalAlignment.Center, VerticalAlignment.Top, new Thickness(24, 8, 24, 48));
        // Below the bar with Done.
        var scroll = new ScrollViewer { Content = page, Margin = new Thickness(0, 48, 0, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        scroll.SizeChanged += (_, e) => page.Width = Math.Clamp(e.NewSize.Width - 48, 0, 560);
        Content = scroll;
    }

    static FrameworkElement ByItself(Settings settings)
    {
        const string when = "When nobody uses this PC";
        var note = Ui.Text(when, 13, Theme.Soft);
        ToggleButton? toggle = null;
        toggle = Ui.Switch("Update automatically", settings.UpdatesItself, on =>
        {
            var isSaved = settings.TryUpdatesItself(on);
            (note.Text, note.Foreground) = isSaved ? (when, Theme.Soft) : (Settings.NotSaved, Theme.Accent);
            if (isSaved) return;
            toggle!.IsChecked = !on;
            Ui.Say(toggle, Settings.NotSaved);
        });
        return Ui.Row("Update automatically", note, toggle);
    }

    /// All of the row can be pressed. The arrow leads out of the app, the chevron to a page in it. `note` stands at the end, `below` under the title.
    internal static Button Link(string title, bool isInBrowser, Action pressed, string note = "", string below = "")
    {
        var icon = Ui.Glyph(isInBrowser ? "\uE72A" : "\uE76C", 12).With(down: VerticalAlignment.Center);
        icon.MirroredWhenRightToLeft = true;
        // Windows has no arrow that points up and out.
        if (isInBrowser) (icon.RenderTransformOrigin, icon.RenderTransform) = (new Windows.Foundation.Point(0.5, 0.5), new RotateTransform { Angle = -45 });
        AutomationProperties.SetAccessibilityView(icon, AccessibilityView.Raw);
        var row = Ui.Bare(Ui.Row(title, below, note == "" ? icon : Ui.Across(8, Ui.Line(note, Theme.Small, Theme.Soft), icon)), pressed, Theme.Corner.Inner).Named(title);
        if (isInBrowser) AutomationProperties.SetHelpText(row, note == "" ? "Opens in your browser" : $"{note}. Opens in your browser");
        else if (below != "") AutomationProperties.SetHelpText(row, below);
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
