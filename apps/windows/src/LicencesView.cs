using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace Tiptop;

/// What the app has inside that others wrote, and their licences.
sealed partial class LicencesView : UserControl
{
    readonly ItemsRepeater list = new() { ItemTemplate = new Paragraphs(), Opacity = 0, TabFocusNavigation = KeyboardNavigationMode.Once };

    public LicencesView()
    {
        var title = Ui.Text("Licences", 24, weight: FontWeights.SemiBold).With(across: HorizontalAlignment.Left);
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
        var page = Ui.Column(24, title, list);
        (page.MaxWidth, page.Margin) = (640, new Thickness(32, 8, 32, 48));
        // Below the bar with Done.
        var scroll = new ScrollViewer { Content = page, Margin = new Thickness(0, 48, 0, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto, IsTabStop = true, UseSystemFocusVisuals = false };
        Content = scroll;
        // So that the arrow keys move the text at once.
        Loaded += (_, _) => scroll.Focus(FocusState.Programmatic);
        Fill();
    }

    async void Fill()
    {
        var pieces = await Task.Run(() =>
        {
            try { return LicenceText.Read(File.ReadAllText(System.IO.Path.Combine(AppContext.BaseDirectory, "Licences.txt"))); }
            catch (IOException) { return []; }
        });
        list.ItemsSource = pieces.ConvertAll<object>(piece => piece);
        Motion.To(list, "Opacity", 1, (0, 0, 0.58, 1, 200));
    }

    /// Makes only the paragraphs that are on the screen, and uses them again for the next ones.
    sealed partial class Paragraphs : IElementFactory
    {
        readonly Stack<TextBlock> free = [];

        public UIElement GetElement(ElementFactoryGetArgs args)
        {
            var piece = (LicenceText.Piece)args.Data;
            var isName = piece.Kind == LicenceText.Kind.Name;
            if (!free.TryPop(out var text))
                text = new TextBlock { TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, SelectionHighlightColor = Theme.Selection };
            (text.Text, text.FontSize, text.Margin) = (piece.Text, isName ? 16 : 13, new Thickness(0, piece.Above, 0, 0));
            (text.Foreground, text.FontWeight, text.LineHeight) = (isName ? Theme.Text : Theme.Soft, isName ? FontWeights.SemiBold : FontWeights.Normal, piece.Kind == LicenceText.Kind.Text ? 20 : 0);
            AutomationProperties.SetHeadingLevel(text, isName ? AutomationHeadingLevel.Level2 : AutomationHeadingLevel.None);
            return text;
        }

        public void RecycleElement(ElementFactoryRecycleArgs args) { if (args.Element is TextBlock text) free.Push(text); }
    }
}

/// The word beside the version. Only the line under it says that it can be pressed.
sealed partial class LicencesLink : Button
{
    public LicencesLink(Action pressed)
    {
        var word = Ui.Text("Licences", 12, Theme.Soft);
        // As high as its line of text, this leaves 3 between the letters and the line.
        var line = new Border { Height = 1, Background = Theme.Soft, Opacity = 0.45, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 0, -1) };
        var both = new Grid();
        both.Children.Add(word);
        both.Children.Add(line);
        Ui.Bare(this, both, pressed, 6).Named("Licences");
        // More room to click than what you see. It takes no space from anything.
        (Padding, MinHeight, Margin) = (new Thickness(10, 0, 10, 0), 32, new Thickness(0, -8, -10, -8));
        ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.Hand);
        void Over(bool isOver) => (word.Foreground, line.Background, line.Opacity) = (isOver ? Theme.Text : Theme.Soft, isOver ? Theme.Text : Theme.Soft, isOver ? 1 : 0.45);
        PointerEntered += (_, _) => Over(true);
        PointerExited += (_, _) => Over(false);
        AddHandler(PointerPressedEvent, new PointerEventHandler((_, _) => word.Opacity = 0.6), true);
        AddHandler(PointerReleasedEvent, new PointerEventHandler((_, _) => word.Opacity = 1), true);
        PointerCaptureLost += (_, _) => word.Opacity = 1;
    }
}
