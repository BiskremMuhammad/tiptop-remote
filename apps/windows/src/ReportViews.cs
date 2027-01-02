using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Windows.System;

namespace Tiptop;

// The weekly report, as people see it. What is in it and when it goes says `WeeklyReport`. The words are the owner's.

/// Comes once. Both answers look the same, and Esc is "Don’t share".
static class ReportCard
{
    const string Question = "Help make Tiptop better", What = "Once a week, this device can tell us how well Tiptop works for you and which parts you use, so we know what to fix first.",
        Never = "Your name, your account, your screen and what you type are never part of it.";
    /// The letter is so wide, and stands so far out of the card. So much room it has in there.
    const double Letter = 172, Out = 52, Free = 56;

    public static Grid Make(WeeklyReport report)
    {
        var title = Ui.Text(Question, Theme.Heading, weight: FontWeights.SemiBold);
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
        Button no = Ui.Even("Don’t share", () => report.Answer(false)).On(VirtualKey.Escape), yes = Ui.Even("Share", () => report.Answer(true));
        var answers = new Grid { Children = { no, yes }, Margin = new Thickness(0, 12, 0, 0) };
        // With large text one above the other, still equally wide.
        if (Theme.TextScale > 1.3)
        {
            answers.RowSpacing = 8;
            for (var i = 0; i < 2; i++) answers.RowDefinitions.Add(new() { Height = GridLength.Auto });
            Grid.SetRow(yes, 1);
        }
        else
        {
            answers.ColumnSpacing = 12;
            for (var i = 0; i < 2; i++) answers.ColumnDefinitions.Add(new() { Width = new GridLength(1, GridUnitType.Star) });
            Grid.SetColumn(yes, 1);
        }

        var inside = Ui.Scrolls(12, Ui.Column(12, title, Ui.Text(What, Theme.Body, Theme.Soft), Ui.Text(Never)), answers, More(HorizontalAlignment.Center).With(new Thickness(0, 4, 0, 0)));
        inside.Margin = new Thickness(32, 32 + Free + 12, 32, 32);
        // One less than the corner of the line around it.
        var light = new Border { Background = Theme.CardGlow, CornerRadius = new CornerRadius(Theme.Corner.Card - 1) };
        var panel = new Border { Background = Theme.Panel, BorderBrush = Theme.Line, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(Theme.Corner.Card), Child = new Grid { Children = { light, inside } } };
        var letter = new Image { Width = Letter, VerticalAlignment = VerticalAlignment.Top, Source = new BitmapImage { DecodePixelType = DecodePixelType.Logical, DecodePixelWidth = (int)Letter, UriSource = new(System.IO.Path.Combine(AppContext.BaseDirectory, "Letter.png")) } };
        AutomationProperties.SetAccessibilityView(letter, AccessibilityView.Raw);
        var shade = new Ellipse { Width = Letter, Height = 64, Margin = new Thickness(0, 94, 0, 0), VerticalAlignment = VerticalAlignment.Top, Fill = Theme.Shadow, IsHitTestVisible = false };
        var all = new Grid { Width = 400, Margin = new Thickness(24), VerticalAlignment = VerticalAlignment.Center, Children = { Ui.Lift(panel).With(new Thickness(0, Out, 0, 0)), shade, letter } };
        var card = Ui.InFrontOfAll(all, Theme.PaleVeil);
        card.Loaded += (_, _) => Ui.Say(title, $"{Question}. {What} {Never}");
        return card;
    }

    /// To the part of our privacy page about this, in the browser.
    public static StackPanel More(HorizontalAlignment at)
    {
        const string words = "See what we collect and why";
        var problem = Ui.Text("This PC has no browser.", Theme.Small, Theme.Accent);
        (problem.Visibility, problem.HorizontalAlignment) = (Visibility.Collapsed, at);
        var link = Ui.Link(words, () =>
        {
            problem.Visibility = Web.Shows(Web.Report) ? Visibility.Collapsed : Visibility.Visible;
            if (problem.Visibility == Visibility.Visible) Ui.Say(problem, problem.Text);
        });
        link.HorizontalAlignment = at;
        AutomationProperties.SetHelpText(link, "Opens in your browser");
        return Ui.Column(0, link, problem);
    }
}

/// In Settings: the switch, and while it is on, what went out last. It changes in place, so that the switch moves and the keyboard stays on it.
sealed partial class ReportRows : UserControl
{
    const string Share = "Share how Tiptop works for you", See = "See the last report";
    readonly WeeklyReport report;
    readonly Action showLast;
    readonly ToggleButton toggle;
    readonly StackPanel last = Ui.Column(0);
    (bool, WeeklyReport.Last?) shown;
    Button? way;
    public void Return() => way?.Focus(FocusState.Programmatic);

    public ReportRows(WeeklyReport report, Action showLast)
    {
        (this.report, this.showLast) = (report, showLast);
        toggle = Ui.Switch(Share, report.IsOn, on =>
        {
            report.Set(on);
            // Where nothing can be kept, it stays off.
            if (report.IsOn != on) { toggle!.IsChecked = report.IsOn; Ui.Say(toggle, Settings.NotSaved); }
        });
        // The link begins where the words above it do, right below them.
        var words = Ui.Column(0, Ui.Line(Share, Theme.Body, null, FontWeights.Medium), ReportCard.More(HorizontalAlignment.Left).With(new Thickness(-10, -3, 0, -5)));
        Content = Ui.Panel("", Ui.Column(0, Ui.Sides(words.With(new Thickness(0, 12, 0, 12), down: VerticalAlignment.Center), toggle, 24, 64), last));
        Fill(isStill: true);
        void Update() => Fill(isStill: false);
        Loaded += (_, _) => { report.Changed += Update; Update(); };
        Unloaded += (_, _) => report.Changed -= Update;
    }

    void Fill(bool isStill)
    {
        if (toggle.IsChecked != report.IsOn) toggle.IsChecked = report.IsOn;
        var now = (report.IsOn, report.Newest);
        if (!isStill && shown == now) return;
        var comes = !isStill && report.IsOn && !shown.Item1;
        shown = now;
        last.Children.Clear();
        way = null;
        if (!report.IsOn) return;
        last.Children.Add(Ui.Rule());
        last.Children.Add(report.Newest is { } sent ? way = HelpView.Link(See, false, showLast, below: $"Sent on {WeeklyNote.Day(sent.On)}") : Ui.Row(See, "Nothing sent yet.", null));
        if (comes) Motion.To(last, "Opacity", 1, Motion.Soon, start: 0);
    }
}

/// All of what was sent, in words.
sealed partial class LastReportView : UserControl
{
    public LastReportView(WeeklyReport.Last sent)
    {
        var rows = sent.Note.Rows.Select(row =>
        {
            var name = Ui.Line(row.Name);
            AutomationProperties.SetAccessibilityView(name, AccessibilityView.Raw);
            var value = Ui.Text(row.Value, Theme.Body, Theme.Soft).Named($"{row.Name}: {row.Value}").With(across: HorizontalAlignment.Right, down: VerticalAlignment.Center);
            value.TextAlignment = TextAlignment.Right;
            var line = new Grid { MinHeight = 32, ColumnSpacing = 16, Padding = new Thickness(0, 4, 0, 4), Children = { name, value } };
            line.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
            line.ColumnDefinitions.Add(new() { Width = new GridLength(1, GridUnitType.Star) });
            Grid.SetColumn(value, 1);
            return line;
        });
        var page = Ui.Column(16, Ui.Column(4, Ui.Title("The last report"), Ui.Text($"Sent on {WeeklyNote.Day(sent.On)}. This is all of it.", Theme.Body, Theme.Soft)), Ui.Panel("", [.. rows]));
        (page.Width, page.HorizontalAlignment, page.VerticalAlignment, page.Margin) = (560, HorizontalAlignment.Center, VerticalAlignment.Top, new Thickness(24, 0, 24, 48));
        // Below the bar with Back.
        var scroll = new ScrollViewer { Content = page, Margin = new Thickness(0, 48, 0, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        scroll.SizeChanged += (_, e) => page.Width = Math.Clamp(e.NewSize.Width - 48, 0, 560);
        Content = scroll;
    }
}
