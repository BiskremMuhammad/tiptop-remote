using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Tiptop.Engine;

namespace Tiptop;

/// The first page of all: signing in, without a card in between. It isn't made again while something changes on it, or it would lose the keyboard.
sealed partial class WelcomeWords : StackPanel
{
    readonly AccountModel account;
    readonly TextBlock problem = Ui.Note("", isProblem: true);
    readonly StackPanel ways, waiting, browser;

    public WelcomeWords(AccountModel account, Action comeForward)
    {
        this.account = account;
        ways = AccountCards.Ways(account, comeForward).With(new Thickness(0));
        browser = Ui.Column(4, Ui.Text("Finish in your browser", Theme.Body), Ui.Link("Cancel", account.LeaveBrowser));
        waiting = Ui.Column(8, Ui.Busy().With(across: HorizontalAlignment.Center), browser).With(down: VerticalAlignment.Center);
        MinHeight = Ui.PageHeight;
        foreach (var part in (UIElement[])[Ui.Title("Your desktops at your fingertips"), problem, new Grid { Margin = new Thickness(0, 18, 0, 0), Children = { ways, waiting } }]) Children.Add(part);
        Refresh();
    }

    public void Refresh()
    {
        var isBusy = account.IsWorking || account.IsInBrowser;
        if (ways.Children.OfType<Button>().FirstOrDefault() is { } first) Ui.Hold(this, isBusy, first, () => Show(isBusy));
        else Show(isBusy);
    }

    void Show(bool isBusy)
    {
        var words = account.SignInProblem ?? "";
        if (problem.Text != words)
        {
            problem.Text = words;
            if (words != "" && IsLoaded) Ui.Say(problem, words);
        }
        problem.Visibility = words == "" ? Visibility.Collapsed : Visibility.Visible;
        // They keep their place while one of them works.
        (ways.Opacity, ways.IsHitTestVisible) = (isBusy ? 0 : 1, !isBusy);
        foreach (var way in ways.Children.OfType<Button>())
        {
            way.IsEnabled = !isBusy;
            AutomationProperties.SetAccessibilityView(way, isBusy ? AccessibilityView.Raw : AccessibilityView.Content);
        }
        waiting.Visibility = isBusy ? Visibility.Visible : Visibility.Collapsed;
        browser.Visibility = account.IsInBrowser ? Visibility.Visible : Visibility.Collapsed;
    }
}

/// Whether the owner's devices may open this PC. The button does what the switch in Settings does: Windows Hello asks for the owner, and only then
/// that is saved and this PC listens.
sealed partial class OpenThisPcWords : StackPanel
{
    readonly HostModel host;
    readonly TextBlock note = Ui.Note("");
    readonly Button yes, no;

    public OpenThisPcWords(HostModel host, Action notNow)
    {
        this.host = host;
        const string question = "Open this PC from your devices?";
        yes = Ui.Primary("Turn on", async () => { if (!host.IsAsking) await host.SetOn(true); }).With(new Thickness(0, 16, 0, 0));
        no = Ui.Link("Not now", () => { if (!host.IsAsking) notNow(); }).With(new Thickness(0, 8, 0, 0));
        MinHeight = Ui.PageHeight;
        foreach (var part in (UIElement[])[Ui.Title(question), note, yes, no]) Children.Add(part);
        Loaded += (_, _) => Ui.Say(note, $"{question} {note.Text}");
        Refresh();
    }

    public void Refresh()
    {
        // The old message stays until there is an answer.
        if (!host.IsAsking)
        {
            var words = host.Note ?? "It asks for you every time.";
            if (note.Text != words)
            {
                (note.Text, note.Foreground) = (words, host.Note == null ? Theme.Soft : Theme.Accent);
                if (host.Note != null && IsLoaded) Ui.Say(note, words);
            }
        }
        Ui.Hold(this, host.IsAsking, yes, () => (yes.IsEnabled, no.IsEnabled) = (!host.IsAsking, !host.IsAsking));
    }
}
