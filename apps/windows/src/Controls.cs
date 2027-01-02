using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.System;
using Windows.UI.Text;

namespace Tiptop;

/// The small set of things every screen is made of. They behave like Windows controls and look like Tiptop.
static class Ui
{
    public static TextBlock Text(string text, double size = 15, Brush? color = null, FontWeight? weight = null, double maxWidth = double.PositiveInfinity) => new()
    {
        Text = text, FontSize = size, Foreground = color ?? Theme.Text, FontWeight = weight ?? FontWeights.Normal,
        TextWrapping = TextWrapping.WrapWholeWords, TextAlignment = TextAlignment.Center, MaxWidth = maxWidth,
        HorizontalAlignment = HorizontalAlignment.Center,
    };

    /// On one line, with dots if it is too long.
    public static TextBlock Line(string text, double size = 15, Brush? color = null, FontWeight? weight = null)
    {
        var line = Text(text, size, color, weight);
        (line.TextWrapping, line.TextTrimming, line.TextAlignment, line.HorizontalAlignment, line.VerticalAlignment) =
            (TextWrapping.NoWrap, TextTrimming.CharacterEllipsis, TextAlignment.Left, HorizontalAlignment.Left, VerticalAlignment.Center);
        return line;
    }

    /// How much room words take on one line, in the size that the person chose for all text.
    public static double Width(string words, double size)
    {
        var line = Line(words, size);
        line.Measure(new(double.PositiveInfinity, double.PositiveInfinity));
        return line.DesiredSize.Width;
    }

    public static StackPanel Column(double spacing, params UIElement?[] items) => Stack(Orientation.Vertical, spacing, items);
    public static StackPanel Across(double spacing, params UIElement?[] items) => Stack(Orientation.Horizontal, spacing, items);
    static StackPanel Stack(Orientation way, double spacing, UIElement?[] items)
    {
        var stack = new StackPanel { Orientation = way, Spacing = spacing };
        foreach (var item in items) if (item != null) stack.Children.Add(item);
        return stack;
    }

    public static T With<T>(this T element, Thickness? margin = null, HorizontalAlignment? across = null, VerticalAlignment? down = null) where T : FrameworkElement
    {
        if (margin is { } space) element.Margin = space;
        if (across is { } x) element.HorizontalAlignment = x;
        if (down is { } y) element.VerticalAlignment = y;
        return element;
    }

    public static T Named<T>(this T element, string name) where T : FrameworkElement
    {
        AutomationProperties.SetName(element, name);
        return element;
    }

    public static UIElement Rule() => new Border { Height = 1, Background = Theme.Line };
    /// From Windows' own set of icons.
    public static FontIcon Glyph(string glyph, double size, Brush? color = null) => new() { Glyph = glyph, FontSize = size, Foreground = color ?? Theme.Soft };
    public static ProgressRing Busy() => new() { Width = 18, Height = 18, MinWidth = 0, MinHeight = 0, Foreground = Theme.Soft, IsActive = true };

    /// What scrolls fades into the panel at its lower end, only while there is more below.
    public static Grid Fades(ScrollViewer list)
    {
        var shade = new Border { Height = 32, Margin = list.Margin, VerticalAlignment = VerticalAlignment.Bottom, Background = Theme.FadePanel, IsHitTestVisible = false, Visibility = Visibility.Collapsed };
        void Look() => shade.Visibility = list.ScrollableHeight - list.VerticalOffset > 1 ? Visibility.Visible : Visibility.Collapsed;
        list.ViewChanged += (_, _) => Look();
        // The list knows how much there is after it was laid out, not when its size changes.
        list.LayoutUpdated += (_, _) => Look();
        return new Grid { Children = { list, shade } };
    }

    // MARK: Pages with one question

    /// So high at least, and from the top: then the title is at the same place on all of them.
    public const double PageHeight = 152;

    public static TextBlock Title(string words)
    {
        var title = Text(words, Theme.Title, null, FontWeights.SemiBold);
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
        return title;
    }

    public static TextBlock Note(string words, bool isProblem = false) => Text(words, Theme.Body, isProblem ? Theme.Accent : Theme.Soft, maxWidth: 420).With(new Thickness(0, 4, 0, 0));

    /// For what is mostly over before anybody has to read anything: nothing shows for a second, and then it comes in softly. Its keys work at once.
    public static Grid Later(FrameworkElement all, TextBlock title, string spoken, Button button)
    {
        (all.Opacity, all.IsHitTestVisible, button.IsTabStop) = (0, false, false);
        AutomationProperties.SetAccessibilityView(title, AccessibilityView.Raw);
        all.Loaded += async (_, _) =>
        {
            await Task.Delay(1000);
            if (!all.IsLoaded) return;
            (all.IsHitTestVisible, button.IsTabStop) = (true, true);
            AutomationProperties.SetAccessibilityView(title, AccessibilityView.Content);
            Motion.To(all, "Opacity", 1, Motion.Soon, start: 0);
            Say(title, spoken);
        };
        // The way content comes in belongs to what is around it.
        return new Grid { Children = { all } };
    }

    // MARK: Buttons

    public const string Namespaces = "xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\" xmlns:x=\"http://schemas.microsoft.com/winfx/2006/xaml\"";
    static ControlTemplate Template(string type, string inside) => (ControlTemplate)XamlReader.Load($"<ControlTemplate {Namespaces} TargetType=\"{type}\">{inside}</ControlTemplate>");

    static readonly Lazy<ControlTemplate> plain = new(() => Template("Button", """
        <Border Background="{TemplateBinding Background}" CornerRadius="{TemplateBinding CornerRadius}" Padding="{TemplateBinding Padding}">
          <ContentPresenter Content="{TemplateBinding Content}" Foreground="{TemplateBinding Foreground}" FontSize="{TemplateBinding FontSize}" FontWeight="{TemplateBinding FontWeight}"
            HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}" />
        </Border>
        """));

    public static ControlTemplate PlainTemplate => plain.Value;

    /// Windows' ring lies outside of this and is 2 thick, so 3 stay free around a button.
    static readonly Thickness Ring = new(-5);

    /// Nothing but what is inside, with a radius for the background and the focus ring.
    public static Button Bare(object content, Action pressed, double radius = 0) => Bare(new Button(), content, pressed, radius);

    public static Button Bare(Button button, object content, Action pressed, double radius)
    {
        (button.Template, button.Content, button.Background, button.Foreground, button.CornerRadius, button.Padding) = (plain.Value, content, Theme.Clear, Theme.Text, new CornerRadius(radius), new Thickness(0));
        (button.HorizontalContentAlignment, button.VerticalContentAlignment) = (HorizontalAlignment.Center, VerticalAlignment.Center);
        (button.FocusVisualPrimaryBrush, button.FocusVisualSecondaryBrush, button.FocusVisualMargin, button.MinWidth, button.MinHeight) = (Theme.Accent, Theme.Clear, Ring, 0, 0);
        button.Click += (_, _) => pressed();
        return button;
    }

    public static Button Primary(string text, Action pressed)
    {
        var button = Bare(text, pressed, 22);
        (button.Background, button.Foreground, button.FontSize, button.FontWeight) = (Theme.Button, Theme.ButtonText, 15, FontWeights.SemiBold);
        (button.Padding, button.MinWidth, button.Height, button.HorizontalAlignment) = (new Thickness(30, 0, 30, 2), 132, 44, HorizontalAlignment.Center);
        Sinks(button);
        void Dim() => button.Opacity = button.IsEnabled ? 1 : 0.35;
        button.IsEnabledChanged += (_, _) => Dim();
        // It says nothing about a change before it is on the screen.
        button.Loaded += (_, _) => Dim();
        return button;
    }

    /// Two answers that weigh the same, side by side. Neither is the one we would like.
    public static Button Even(string text, Action pressed)
    {
        var button = Bare(text, pressed, 22);
        (button.Background, button.FontSize, button.FontWeight, button.Padding, button.Height, button.HorizontalAlignment) = (Theme.Fill, Theme.Body, FontWeights.SemiBold, new Thickness(12, 0, 12, 2), 44, HorizontalAlignment.Stretch);
        Sinks(button);
        return button;
    }

    /// Gives way a little under the mouse.
    public static void Sinks(Button button)
    {
        var size = Motion.Transform(button);
        void Press(double scale) { Motion.To(size, "ScaleX", scale, (0, 0, 0.58, 1, 150)); Motion.To(size, "ScaleY", scale, (0, 0, 0.58, 1, 150)); }
        button.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, _) => Press(0.97)), true);
        button.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, _) => Press(1)), true);
        button.PointerCaptureLost += (_, _) => Press(1);
    }

    /// Google's own colours and logo, as its rules ask. White in both themes.
    public static Button Google(Action pressed) => SignIn("Continue with Google", GoogleLogo(18), Theme.GoogleText, Theme.White, Theme.GoogleLine, pressed);

    /// `ink`: all of it in this one colour.
    static Viewbox GoogleLogo(double size, Brush? ink = null)
    {
        var logo = (Viewbox)XamlReader.Load($"""
        <Viewbox {Namespaces}><Canvas Width="48" Height="48">
          <Path Fill="#EA4335" Data="M24 9.5c3.54 0 6.71 1.22 9.21 3.6l6.85-6.85C35.9 2.38 30.47 0 24 0 14.62 0 6.51 5.38 2.56 13.22l7.98 6.19C12.43 13.72 17.74 9.5 24 9.5z" />
          <Path Fill="#4285F4" Data="M46.98 24.55c0-1.57-.15-3.09-.38-4.55H24v9.02h12.94c-.58 2.96-2.26 5.48-4.78 7.18l7.73 6c4.51-4.18 7.09-10.36 7.09-17.65z" />
          <Path Fill="#FBBC05" Data="M10.53 28.59c-.48-1.45-.76-2.99-.76-4.59s.27-3.14.76-4.59l-7.98-6.19C.92 16.46 0 20.12 0 24c0 3.88.92 7.54 2.56 10.78l7.97-6.19z" />
          <Path Fill="#34A853" Data="M24 48c6.48 0 11.93-2.13 15.89-5.81l-7.73-6c-2.15 1.45-4.92 2.3-8.16 2.3-6.26 0-11.57-4.22-13.47-9.91l-7.98 6.19C6.51 42.62 14.62 48 24 48z" />
        </Canvas></Viewbox>
        """);
        (logo.Width, logo.Height) = (size, size);
        if (ink != null) foreach (var part in ((Canvas)logo.Child).Children.OfType<Microsoft.UI.Xaml.Shapes.Path>()) part.Fill = ink;
        return logo;
    }

    /// Black on light and white on dark, which Apple asks for.
    public static Button Apple(Action pressed) => SignIn("Continue with Apple", AppleLogo(18, Theme.AppleText).With(new Thickness(0, 0, 0, 2)), Theme.AppleText, Theme.AppleFill, Theme.Clear, pressed);

    static Viewbox AppleLogo(double size, Brush ink)
    {
        var logo = (Microsoft.UI.Xaml.Shapes.Path)XamlReader.Load($"""
        <Path {Namespaces} Data="M12.152 6.896c-.948 0-2.415-1.078-3.96-1.04-2.04.027-3.91 1.183-4.961 3.014-2.117 3.675-.546 9.103 1.519 12.09 1.013 1.454 2.208 3.09 3.792 3.039 1.52-.065 2.09-.987 3.935-.987 1.831 0 2.35.987 3.96.948 1.637-.026 2.676-1.48 3.676-2.948 1.156-1.688 1.636-3.325 1.662-3.415-.039-.013-3.182-1.221-3.22-4.857-.026-3.04 2.48-4.494 2.597-4.559-1.429-2.09-3.623-2.324-4.39-2.376-2-.156-3.675 1.09-4.61 1.09zM15.53 3.83c.843-1.012 1.4-2.427 1.245-3.83-1.207.052-2.662.805-3.532 1.818-.78.896-1.454 2.338-1.273 3.714 1.338.104 2.715-.688 3.559-1.701" />
        """);
        logo.Fill = ink;
        var sheet = new Canvas { Width = 24, Height = 24 };
        sheet.Children.Add(logo);
        return new Viewbox { Width = size, Height = size, Child = sheet };
    }

    /// The same shape for each.
    static Button SignIn(string text, UIElement logo, SolidColorBrush ink, SolidColorBrush fill, SolidColorBrush line, Action pressed)
    {
        var inside = Across(10, logo, Line(text, 15, ink, FontWeights.Medium)).With(across: HorizontalAlignment.Center, down: VerticalAlignment.Center);
        var button = Bare(new Border { Background = fill, BorderBrush = line, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(22), Child = inside }, pressed, 22).Named(text);
        (button.HorizontalContentAlignment, button.VerticalContentAlignment, button.HorizontalAlignment) = (HorizontalAlignment.Stretch, VerticalAlignment.Stretch, HorizontalAlignment.Center);
        (button.Width, button.Height) = (260, 44);
        Sinks(button);
        return button;
    }

    /// A few things to do, right under what you clicked.
    public static void Menu(FrameworkElement under, (string Name, Action Act, bool IsAlert)[] actions, bool atEnd = false, Action? closed = null)
    {
        var look = new Style(typeof(FlyoutPresenter));
        foreach (var (what, value) in ((DependencyProperty, object)[])
        [
            (Control.BackgroundProperty, Theme.Raised), (Control.BorderBrushProperty, Theme.Line), (Control.CornerRadiusProperty, new CornerRadius(14)),
            (Control.PaddingProperty, new Thickness(6)), (FrameworkElement.MinWidthProperty, 160.0),
        ]) look.Setters.Add(new Setter(what, value));
        var list = new StackPanel();
        var menu = new Flyout { Content = list, FlyoutPresenterStyle = look, Placement = atEnd ? FlyoutPlacementMode.BottomEdgeAlignedRight : FlyoutPlacementMode.Bottom };
        Action? chosen = null;
        foreach (var (name, act, isAlert) in actions)
        {
            var item = Bare(Line(name, 14, isAlert ? Theme.Accent : null), () => { chosen = act; menu.Hide(); }, 9).Named(name);
            (item.Height, item.Padding, item.HorizontalAlignment, item.HorizontalContentAlignment) = (36, new Thickness(12, 0, 12, 1), HorizontalAlignment.Stretch, HorizontalAlignment.Left);
            // Close to the edge of the menu, which would cut off a wider ring.
            item.FocusVisualMargin = new Thickness(-3);
            item.PointerEntered += (_, _) => item.Background = Theme.Fill;
            item.PointerExited += (_, _) => item.Background = Theme.Clear;
            list.Children.Add(item);
        }
        // Closing gives the focus back first. What was chosen may want it.
        menu.Closed += (_, _) => { closed?.Invoke(); chosen?.Invoke(); };
        menu.ShowAt(under);
    }

    /// One line to type in. It looks like Tiptop, and Windows does the rest.
    public static TextBox Field(string name, string placeholder, double size, double height)
    {
        var box = new TextBox
        {
            PlaceholderText = placeholder, FontSize = size, IsSpellCheckEnabled = false, IsTextPredictionEnabled = false, SelectionHighlightColor = Theme.Selection, Height = height, MinHeight = 0,
            Padding = new Thickness(12, Math.Max(0, (height - size * 1.34) / 2), 12, 0), BorderThickness = new Thickness(0), CornerRadius = new CornerRadius(Math.Min(14, height / 3)),
        }.Named(name);
        foreach (var key in (string[])["TextControlBackground", "TextControlBackgroundPointerOver", "TextControlBackgroundFocused"]) box.Resources[key] = Theme.Fill;
        foreach (var key in (string[])["TextControlForeground", "TextControlForegroundPointerOver", "TextControlForegroundFocused"]) box.Resources[key] = Theme.Text;
        foreach (var key in (string[])["TextControlPlaceholderForeground", "TextControlPlaceholderForegroundPointerOver", "TextControlPlaceholderForegroundFocused"]) box.Resources[key] = Theme.Soft;
        box.Resources["TextControlBorderThemeThicknessFocused"] = new Thickness(0);
        return box;
    }

    public static Button Link(object content, Action pressed)
    {
        var button = Bare(content, pressed, 6);
        (button.Foreground, button.FontSize, button.Padding, button.HorizontalAlignment) = (Theme.Accent, 13, new Thickness(10, 5, 10, 5), HorizontalAlignment.Center);
        button.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, _) => button.Opacity = 0.6), true);
        // Pressing it may have turned it off.
        void Dim() => button.Opacity = button.IsEnabled ? 1 : 0.35;
        button.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, _) => Dim()), true);
        button.PointerCaptureLost += (_, _) => Dim();
        button.IsEnabledChanged += (_, _) => Dim();
        button.Loaded += (_, _) => Dim();
        return button;
    }

    public static Button Quiet(string text, Action pressed)
    {
        var button = Bare(text, pressed, 15);
        // Higher only for very large text.
        (button.Foreground, button.FontSize, button.Padding, button.MinHeight) = (Theme.Soft, 13, new Thickness(13, 0, 13, 1), 30);
        button.PointerEntered += (_, _) => (button.Foreground, button.Background) = (Theme.Text, Theme.Fill);
        button.PointerExited += (_, _) => (button.Foreground, button.Background) = (Theme.Soft, Theme.Clear);
        return button;
    }

    /// The question that is open. Until it is answered, no key presses anything behind it.
    public static UIElement? InFront;

    public static bool IsInside(DependencyObject? element, UIElement place)
    {
        while (element != null && element != place) element = VisualTreeHelper.GetParent(element);
        return element != null;
    }

    /// Those on the screen that have a key.
    static readonly List<(Button Button, VirtualKey Key)> keyed = [];

    /// Presses the button when this key is pressed anywhere on the same screen.
    public static Button On(this Button button, VirtualKey key)
    {
        // One that is off, hidden or behind a question takes nothing.
        static bool Takes(Button one) => one.IsEnabled && one.IsLoaded && one.IsHitTestVisible && (InFront is not { } front || IsInside(one, front));
        button.Loaded += (_, _) => { keyed.Remove((button, key)); keyed.Add((button, key)); };
        button.Unloaded += (_, _) => { if (!button.IsLoaded) keyed.Remove((button, key)); };
        var shortcut = new KeyboardAccelerator { Key = key };
        shortcut.Invoked += (_, e) =>
        {
            // Always, or Windows itself presses the button that it asked, whether that is behind something or not. It asks only one of them,
            // so this finds the right one.
            e.Handled = true;
            if (NameField.IsOpen) return;
            // Enter belongs to the button that has the keyboard. Windows may ask here before that one hears of it, and then it no longer does.
            var focused = key == VirtualKey.Enter ? FocusManager.GetFocusedElement(button.XamlRoot) as ButtonBase : null;
            var right = focused != null ? focused is Button own && Takes(own) ? own : null : Takes(button) ? button : keyed.LastOrDefault(one => one.Key == key && Takes(one.Button)).Button;
            if (right != null) new ButtonAutomationPeer(right).Invoke();
        };
        button.KeyboardAccelerators.Add(shortcut);
        button.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        return button;
    }

    /// `change` turns the buttons of this page off while something works, and on again. Meanwhile the page keeps the keyboard, which Windows would
    /// take to any other button.
    public static void Hold(UIElement page, bool isBusy, Button first, Action change)
    {
        var wasBusy = page.IsTabStop;
        var isHere = page.XamlRoot is { } root && IsInside(FocusManager.GetFocusedElement(root) as DependencyObject, page);
        if (isBusy) (page.IsTabStop, page.UseSystemFocusVisuals) = (true, false);
        change();
        if (isHere && isBusy && !wasBusy) page.Focus(FocusState.Programmatic);
        if (isHere && wasBusy && !isBusy) first.Focus(FocusState.Programmatic);
        if (!isBusy) page.IsTabStop = false;
    }

    // MARK: Choices

    static readonly Lazy<ControlTemplate> slide = new(() => Template("ToggleButton", """
        <Grid Background="Transparent">
          <Border x:Name="Off" CornerRadius="{TemplateBinding CornerRadius}" Background="{TemplateBinding BorderBrush}" />
          <Border x:Name="On" CornerRadius="{TemplateBinding CornerRadius}" Background="{TemplateBinding Background}" Opacity="0" />
          <Ellipse x:Name="Knob" Fill="{TemplateBinding Foreground}" HorizontalAlignment="Left" Margin="2" Width="{TemplateBinding MinWidth}">
            <Ellipse.RenderTransform><TranslateTransform x:Name="Place" /></Ellipse.RenderTransform>
          </Ellipse>
        </Grid>
        """));

    public static ToggleButton Switch(string name, bool on, Action<bool> set, bool small = false)
    {
        var (width, height) = small ? (30.0, 18.0) : (42.0, 24.0);
        var toggle = new ToggleButton
        {
            Template = slide.Value, IsChecked = on, Width = width, Height = height, MinWidth = height - 4, MinHeight = 0, Padding = new Thickness(0),
            Background = Theme.Accent, BorderBrush = Theme.Track, Foreground = Theme.Knob, VerticalAlignment = VerticalAlignment.Center,
            CornerRadius = new CornerRadius(height / 2), FocusVisualPrimaryBrush = Theme.Accent, FocusVisualSecondaryBrush = Theme.Clear, FocusVisualMargin = Ring,
        }.Named(name);
        void Show(bool still)
        {
            if (Find(toggle, "On") is not Border filled || Find(toggle, "Knob") is not Ellipse { RenderTransform: TranslateTransform place }) return;
            var isOn = toggle.IsChecked == true;
            Motion.To(filled, "Opacity", isOn ? 1 : 0, (0, 0, 0.58, 1, 180), still);
            Motion.To(place, "X", isOn ? width - height : 0, (0, 0, 0.58, 1, 180), still);
        }
        toggle.Loaded += (_, _) => Show(true);
        toggle.Click += (_, _) => { Show(false); set(toggle.IsChecked == true); };
        // Set from outside, for example when Windows Hello wasn't confirmed.
        toggle.Checked += (_, _) => Show(false);
        toggle.Unchecked += (_, _) => Show(false);
        return toggle;
    }

    static readonly Lazy<ControlTemplate> word = new(() => Template("RadioButton", """
        <Border Background="{TemplateBinding Background}" CornerRadius="10" Padding="{TemplateBinding Padding}">
          <ContentPresenter Content="{TemplateBinding Content}" Foreground="{TemplateBinding Foreground}" FontSize="13" HorizontalAlignment="Center" VerticalAlignment="Center" />
        </Border>
        """));

    /// A few words side by side; one is chosen. `wide`: as high as this, and all of the width, in equal parts.
    public static FrameworkElement Choice<T>(string name, (T Value, string Text)[] options, T chosen, Action<T> set, double? wide = null)
    {
        Panel row = wide == null ? Across(0) : new Grid();
        var group = Guid.NewGuid().ToString();
        foreach (var (value, text) in options)
        {
            var side = options.Length > 3 ? 11 : 16;
            var option = new RadioButton
            {
                Template = word.Value, GroupName = group, Content = text, Height = 30, MinWidth = 0, MinHeight = 0, Padding = new Thickness(side, 0, side, 1),
                IsChecked = Equals(value, chosen), FocusVisualPrimaryBrush = Theme.Accent, FocusVisualSecondaryBrush = Theme.Clear, FocusVisualMargin = new Thickness(-1),
            };
            void Show() => (option.Background, option.Foreground) = option.IsChecked == true ? (Theme.Raised, Theme.Text) : (Theme.Clear, Theme.Soft);
            option.Checked += (_, _) => { Show(); set(value); };
            option.Unchecked += (_, _) => Show();
            Show();
            if (row is Grid grid)
            {
                (option.Height, option.HorizontalAlignment) = (wide!.Value, HorizontalAlignment.Stretch);
                Grid.SetColumn(option, grid.ColumnDefinitions.Count);
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            }
            row.Children.Add(option);
        }
        return new Border { Background = Theme.Fill, CornerRadius = new CornerRadius(wide == null ? 13 : 14), Padding = new Thickness(wide == null ? 3 : 4), Child = row, VerticalAlignment = VerticalAlignment.Center }.Named(name);
    }

    static readonly Lazy<ControlTemplate> tile = new(() => Template("RadioButton", """<ContentPresenter Content="{TemplateBinding Content}" HorizontalAlignment="Stretch" VerticalAlignment="Stretch" />"""));

    /// Auto, light or dark, each with its icon.
    public static FrameworkElement ThemePicker(string chosen, Action<string> set)
    {
        var row = new Grid { ColumnSpacing = 10, Margin = new Thickness(0, 16, 0, 16) }.Named("Theme");
        var group = Guid.NewGuid().ToString();
        foreach (var (id, name, glyph) in ((string, string, string)[])[("auto", "Auto", "\uE793"), ("light", "Light", "\uE706"), ("dark", "Dark", "\uE708")])
        {
            var (icon, text) = (Glyph(glyph, 22), Text(name, 13));
            var box = new Border { CornerRadius = new CornerRadius(14), BorderThickness = new Thickness(1.5), Padding = new Thickness(0, 14, 0, 12), Child = Column(8, icon, text) };
            var option = new RadioButton
            {
                Template = tile.Value, GroupName = group, Content = box, MinWidth = 0, HorizontalAlignment = HorizontalAlignment.Stretch, IsChecked = id == chosen,
                CornerRadius = new CornerRadius(14), FocusVisualPrimaryBrush = Theme.Accent, FocusVisualSecondaryBrush = Theme.Clear, FocusVisualMargin = Ring,
            }.Named(name);
            void Show()
            {
                var isOn = option.IsChecked == true;
                (box.Background, box.BorderBrush, icon.Foreground) = isOn ? (Theme.Raised, Theme.Accent, Theme.Accent) : (Theme.Fill, Theme.Clear, Theme.Soft);
                (text.Foreground, text.FontWeight) = isOn ? (Theme.Text, FontWeights.SemiBold) : (Theme.Soft, FontWeights.Normal);
            }
            option.Checked += (_, _) => { Show(); set(id); };
            option.Unchecked += (_, _) => Show();
            Show();
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            Grid.SetColumn(option, row.Children.Count);
            row.Children.Add(option);
        }
        return row;
    }

    public static DependencyObject? Find(DependencyObject from, string name)
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(from); i++)
        {
            var child = VisualTreeHelper.GetChild(from, i);
            if (child is FrameworkElement element && element.Name == name) return child;
            if (Find(child, name) is { } found) return found;
        }
        return null;
    }

    // MARK: Rows and cards

    /// Settings that belong together, with a line between them.
    public static FrameworkElement Panel(string title, params UIElement?[] rows)
    {
        var inside = new StackPanel();
        foreach (var row in rows)
        {
            if (row == null) continue;
            if (inside.Children.Count > 0) inside.Children.Add(Rule());
            inside.Children.Add(row);
        }
        var panel = new Border { Background = Theme.Panel, BorderBrush = Theme.Line, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(Theme.Corner.Group), Padding = new Thickness(16, 0, 16, 0), Child = inside };
        return title == "" ? panel : Column(8, Line(title, 13, Theme.Soft, FontWeights.Medium).With(new Thickness(16, 0, 0, 0)), panel);
    }

    public static FrameworkElement Row(string title, string note, FrameworkElement? control)
    {
        var words = Column(1, Line(title, 15, null, FontWeights.Medium)).With(down: VerticalAlignment.Center);
        if (note != "") words.Children.Add(Note(Text(note, 13, Theme.Soft)));
        words.Margin = new Thickness(0, 12, 0, 12);
        return Sides(words, control, 24, note == "" ? 56 : 64);
    }

    /// With a note that changes. Always as high as with one, so that nothing below it moves.
    public static FrameworkElement Row(string title, TextBlock note, FrameworkElement? control) =>
        Sides(Column(1, Line(title, 15, null, FontWeights.Medium), Note(note)).With(new Thickness(0, 12, 0, 12), down: VerticalAlignment.Center), control, 24, 64);

    static TextBlock Note(TextBlock text)
    {
        (text.TextAlignment, text.HorizontalAlignment) = (TextAlignment.Left, HorizontalAlignment.Left);
        return text;
    }

    /// A way to sign in: `apple` or `google`. One that isn't on the account is all in one quiet colour.
    public static FrameworkElement WayRow(string provider, string name, string? note, bool isOff, FrameworkElement? control)
    {
        var ink = isOff ? Theme.Soft : Theme.Text;
        var words = Column(1, Line(name, 15, ink, FontWeights.Medium), note == null ? null : Line(note, 13, Theme.Soft)).With(down: VerticalAlignment.Center);
        var logo = provider == "apple" ? AppleLogo(20, ink) : GoogleLogo(20, isOff ? ink : null);
        return Sides(Across(16, logo.With(down: VerticalAlignment.Center), words), control, 24, note == null ? 56 : 64);
    }

    /// With a name that can be changed.
    public static FrameworkElement Row(NameField name, FrameworkElement control) => Sides(name.With(new Thickness(0, 12, 0, 12), down: VerticalAlignment.Center), control, 24, 56);

    public static Grid Sides(FrameworkElement left, FrameworkElement? right, double space, double height)
    {
        var row = new Grid { MinHeight = height, ColumnSpacing = space };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(left);
        if (right != null) { Grid.SetColumn(right, 1); row.Children.Add(right); }
        return row;
    }

    /// A question in the middle of the window. The rest waits.
    public static Grid Card(string title, string note, params UIElement?[] content)
    {
        var inside = Column(14, Text(title, 20, null, FontWeights.SemiBold), note == "" ? null : Text(note, 15, Theme.Soft));
        foreach (var item in content) if (item != null) inside.Children.Add(item);
        return Card(title, inside);
    }

    /// The same for long names: they are never cut. When the window is too low for all of it, only the title and the note scroll,
    /// and a small arrow says so. What is below them always shows.
    public static Grid TallCard(string title, string note, params UIElement?[] content)
    {
        // It ends before the window does.
        return Card(title, Scrolls(14, Column(14, Text(title, 20, null, FontWeights.SemiBold), note == "" ? null : Text(note, 15, Theme.Soft)), content), around: 24);
    }

    /// `words` scroll when there is no room for all of them, and what is below always shows.
    public static Grid Scrolls(double spacing, StackPanel words, params UIElement?[] content)
    {
        // Also inside a word that is longer than the line.
        foreach (var text in words.Children.OfType<TextBlock>()) text.TextWrapping = TextWrapping.Wrap;
        var scroll = new ScrollViewer { Content = words, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, UseSystemFocusVisuals = false, IsTabStop = false };
        var arrow = Glyph("\uE70D", 11).With(across: HorizontalAlignment.Center, down: VerticalAlignment.Center);
        AutomationProperties.SetAccessibilityView(arrow, AccessibilityView.Raw);
        arrow.IsTextScaleFactorEnabled = false;
        var more = new Border { Background = Theme.Panel, Height = 20, VerticalAlignment = VerticalAlignment.Bottom, IsHitTestVisible = false, Visibility = Visibility.Collapsed, Child = arrow };
        void Follow()
        {
            // The arrow has its place below the words, and the last line above it is a whole one.
            var room = scroll.ActualHeight + scroll.Margin.Bottom;
            var free = words.ActualHeight > room + 1 ? room - LastLine(words, room - more.Height) : 0;
            if (Math.Abs(free - scroll.Margin.Bottom) > 0.5) scroll.Margin = new Thickness(0, 0, 0, free);
            scroll.IsTabStop = scroll.ScrollableHeight > 1;
            more.Visibility = scroll.VerticalOffset < scroll.ScrollableHeight - 1 ? Visibility.Visible : Visibility.Collapsed;
        }
        scroll.ViewChanged += (_, _) => Follow();
        scroll.SizeChanged += (_, _) => Follow();
        words.SizeChanged += (_, _) => Follow();
        var rest = Column(spacing, content);
        Grid.SetRow(rest, 1);
        var inside = new Grid { RowSpacing = spacing, Children = { scroll, more, rest } };
        inside.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        inside.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        return inside;
    }

    /// Where the last line ends that fits into this height completely.
    public static double LastLine(Panel words, double height)
    {
        var last = 0.0;
        foreach (var text in words.Children.OfType<TextBlock>())
            for (var i = 0; i <= text.Text.Length + 1; i++)
                if (text.ContentStart.GetPositionAtOffset(i, Microsoft.UI.Xaml.Documents.LogicalDirection.Forward) is { } place)
                {
                    var end = text.ActualOffset.Y + place.GetCharacterRect(Microsoft.UI.Xaml.Documents.LogicalDirection.Forward).Bottom;
                    if (end <= height && end > last) last = end;
                }
        return last > 0 ? last : height;
    }

    /// `panel` with a shadow under it, by itself the one of cards, `lift`: 20 down, 90 wide. The one Windows draws by itself is narrow and has an edge.
    public static Grid Lift(Border panel, float down = 20, float blur = 90)
    {
        var under = new Border { IsHitTestVisible = false };
        var compositor = ElementCompositionPreview.GetElementVisual(under).Compositor;
        var (shape, shadow) = (compositor.CreateSpriteVisual(), compositor.CreateDropShadow());
        (shadow.BlurRadius, shadow.Offset, shape.Shadow) = (blur, new System.Numerics.Vector3(0, down, 0), shadow);
        ElementCompositionPreview.SetElementChildVisual(under, shape);
        under.SizeChanged += (_, e) => shape.Size = new((float)e.NewSize.Width, (float)e.NewSize.Height);
        void Colour() => (shadow.Color, shadow.Opacity) = Theme.Shade;
        Colour();
        under.Loaded += (_, _) => { Theme.Changed += Colour; Colour(); };
        under.Unloaded += (_, _) => Theme.Changed -= Colour;
        return new Grid { Children = { under, panel } };
    }

    static Grid Card(string title, FrameworkElement inside, double around = 0)
    {
        var panel = new Border
        {
            Background = Theme.Panel, CornerRadius = new CornerRadius(24), Padding = new Thickness(32), Child = inside,
        };
        var lifted = Lift(panel);
        (lifted.Width, lifted.Margin, lifted.HorizontalAlignment, lifted.VerticalAlignment) = (400, new Thickness(around), HorizontalAlignment.Center, VerticalAlignment.Center);
        AutomationProperties.SetName(panel, title);
        AutomationProperties.SetLiveSetting(panel, Microsoft.UI.Xaml.Automation.Peers.AutomationLiveSetting.Assertive);
        return InFrontOfAll(lifted, Theme.Veil);
    }

    /// The keyboard stays in it, and no button is ready to be pressed by a key that was meant for something else.
    public static Grid InFrontOfAll(Grid lifted, Brush veil)
    {
        var card = new Grid { Background = veil, TabFocusNavigation = KeyboardNavigationMode.Cycle, IsTabStop = true, UseSystemFocusVisuals = false, Children = { lifted } };
        card.Loaded += (_, _) => { if (!IsInside(FocusManager.GetFocusedElement(card.XamlRoot) as DependencyObject, card)) card.Focus(FocusState.Programmatic); };
        card.Tapped += (_, e) => e.Handled = true;
        return card;
    }

    public static TextBlock Code(string code)
    {
        var text = Text($"{code[..3]} {code[3..]}", 44, null, FontWeights.SemiBold);
        (text.FontFamily, text.Margin) = (new FontFamily("Cascadia Mono, Consolas"), new Thickness(0, 6, 0, 8));
        return text.Named(string.Join(' ', code.ToCharArray()));
    }

    /// A screen reader says this at once, wherever the keyboard is.
    public static void Say(UIElement on, string words) => FrameworkElementAutomationPeer.CreatePeerForElement(on)?
        .RaiseNotificationEvent(AutomationNotificationKind.Other, AutomationNotificationProcessing.ImportantAll, words, "Tiptop");

    public static TextBlock? Problem(string? text) => text == null ? null : Text(text, 13, Theme.Accent);
}
