using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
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
    public static ProgressRing Busy() => new() { Width = 18, Height = 18, MinWidth = 0, MinHeight = 0, Foreground = Theme.Soft, IsActive = true };

    // MARK: Buttons

    const string Namespaces = "xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\" xmlns:x=\"http://schemas.microsoft.com/winfx/2006/xaml\"";
    static ControlTemplate Template(string type, string inside) => (ControlTemplate)XamlReader.Load($"<ControlTemplate {Namespaces} TargetType=\"{type}\">{inside}</ControlTemplate>");

    static readonly Lazy<ControlTemplate> plain = new(() => Template("Button", """
        <Border Background="{TemplateBinding Background}" CornerRadius="{TemplateBinding CornerRadius}" Padding="{TemplateBinding Padding}">
          <ContentPresenter Content="{TemplateBinding Content}" Foreground="{TemplateBinding Foreground}" FontSize="{TemplateBinding FontSize}" FontWeight="{TemplateBinding FontWeight}"
            HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}" />
        </Border>
        """));

    public static ControlTemplate PlainTemplate => plain.Value;

    /// Nothing but what is inside, with a radius for the background and the focus ring.
    public static Button Bare(object content, Action pressed, double radius = 0)
    {
        var button = new Button
        {
            Template = plain.Value, Content = content, Background = Theme.Clear, Foreground = Theme.Text, CornerRadius = new CornerRadius(radius), Padding = new Thickness(0),
            HorizontalContentAlignment = HorizontalAlignment.Center, VerticalContentAlignment = VerticalAlignment.Center,
            FocusVisualPrimaryBrush = Theme.Accent, FocusVisualSecondaryBrush = Theme.Clear, FocusVisualMargin = new Thickness(-3), MinWidth = 0, MinHeight = 0,
        };
        button.Click += (_, _) => pressed();
        return button;
    }

    public static Button Primary(string text, Action pressed)
    {
        var button = Bare(text, pressed, 22);
        (button.Background, button.Foreground, button.FontSize, button.FontWeight) = (Theme.Button, Theme.ButtonText, 15, FontWeights.SemiBold);
        (button.Padding, button.MinWidth, button.Height, button.HorizontalAlignment) = (new Thickness(30, 0, 30, 2), 132, 44, HorizontalAlignment.Center);
        var size = Motion.Transform(button);
        void Press(double scale) { Motion.To(size, "ScaleX", scale, (0, 0, 0.58, 1, 150)); Motion.To(size, "ScaleY", scale, (0, 0, 0.58, 1, 150)); }
        button.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, _) => Press(0.97)), true);
        button.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, _) => Press(1)), true);
        button.PointerCaptureLost += (_, _) => Press(1);
        void Dim() => button.Opacity = button.IsEnabled ? 1 : 0.35;
        button.IsEnabledChanged += (_, _) => Dim();
        // It says nothing about a change before it is on the screen.
        button.Loaded += (_, _) => Dim();
        return button;
    }

    public static Button Link(string text, Action pressed)
    {
        var button = Bare(text, pressed, 6);
        (button.Foreground, button.FontSize, button.Padding, button.HorizontalAlignment) = (Theme.Accent, 13, new Thickness(10, 5, 10, 5), HorizontalAlignment.Center);
        button.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, _) => button.Opacity = 0.6), true);
        button.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, _) => button.Opacity = 1), true);
        button.PointerCaptureLost += (_, _) => button.Opacity = 1;
        return button;
    }

    public static Button Quiet(string text, Action pressed)
    {
        var button = Bare(text, pressed, 15);
        (button.Foreground, button.FontSize, button.Padding, button.Height) = (Theme.Soft, 13, new Thickness(13, 0, 13, 1), 30);
        button.PointerEntered += (_, _) => (button.Foreground, button.Background) = (Theme.Text, Theme.Fill);
        button.PointerExited += (_, _) => (button.Foreground, button.Background) = (Theme.Soft, Theme.Clear);
        return button;
    }

    /// Presses the button when this key is pressed anywhere on the same screen.
    /// The question that is open. Until it is answered, no key presses anything behind it.
    public static UIElement? InFront;

    static bool IsInside(DependencyObject? element, UIElement place)
    {
        while (element != null && element != place) element = VisualTreeHelper.GetParent(element);
        return element != null;
    }

    public static Button On(this Button button, VirtualKey key)
    {
        var shortcut = new KeyboardAccelerator { Key = key };
        shortcut.Invoked += (_, e) =>
        {
            // Another button that is focused takes Enter itself, and a hidden one takes nothing.
            if (!button.IsEnabled || !button.IsLoaded || !button.IsHitTestVisible || InFront is { } front && !IsInside(button, front)) return;
            if (key == VirtualKey.Enter && FocusManager.GetFocusedElement(button.XamlRoot) is ButtonBase other && other != button) return;
            e.Handled = true;
            new Microsoft.UI.Xaml.Automation.Peers.ButtonAutomationPeer(button).Invoke();
        };
        button.KeyboardAccelerators.Add(shortcut);
        button.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        return button;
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
            Background = Theme.Accent, BorderBrush = Theme.Line, Foreground = Theme.Knob, VerticalAlignment = VerticalAlignment.Center,
            CornerRadius = new CornerRadius(height / 2), FocusVisualPrimaryBrush = Theme.Accent, FocusVisualSecondaryBrush = Theme.Clear, FocusVisualMargin = new Thickness(-3),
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

    /// A few words side by side; one is chosen.
    public static FrameworkElement Choice<T>(string name, (T Value, string Text)[] options, T chosen, Action<T> set)
    {
        var row = Across(0);
        var group = Guid.NewGuid().ToString();
        foreach (var (value, text) in options)
        {
            var side = options.Length > 3 ? 11 : 16;
            var option = new RadioButton
            {
                Template = word.Value, GroupName = group, Content = text, Height = 30, MinWidth = 0, MinHeight = 0, Padding = new Thickness(side, 0, side, 1),
                IsChecked = Equals(value, chosen), FocusVisualPrimaryBrush = Theme.Accent, FocusVisualSecondaryBrush = Theme.Clear, FocusVisualMargin = new Thickness(-1),
            };
            void Show() => (option.Background, option.Foreground) = option.IsChecked == true ? (Theme.Panel, Theme.Text) : (Theme.Clear, Theme.Soft);
            option.Checked += (_, _) => { Show(); set(value); };
            option.Unchecked += (_, _) => Show();
            Show();
            row.Children.Add(option);
        }
        return new Border { Background = Theme.Fill, CornerRadius = new CornerRadius(13), Padding = new Thickness(3), Child = row, VerticalAlignment = VerticalAlignment.Center }.Named(name);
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

    public static FrameworkElement Row(string title, string note, FrameworkElement? control)
    {
        var words = Column(1, Line(title, 15, null, FontWeights.Medium)).With(down: VerticalAlignment.Center);
        if (note != "")
        {
            var text = Text(note, 13, Theme.Soft);
            (text.TextAlignment, text.HorizontalAlignment) = (TextAlignment.Left, HorizontalAlignment.Left);
            words.Children.Add(text);
        }
        return Sides(words, control, 24, 64);
    }

    public static FrameworkElement SmallRow(string text, string note = "", string? button = null, Action? pressed = null)
    {
        var right = Across(8, Line(note, 12, Theme.Soft).With(new Thickness(0, 0, button == null ? 10 : 0, 0)), button == null ? null : Link(button, pressed!)).With(down: VerticalAlignment.Center);
        return Sides(Line(text, 13, Theme.Soft), right, 8, 32).With(new Thickness(14, 0, 0, 0));
    }

    public static FrameworkElement SmallSwitch(string text, bool on, Action<bool> set) =>
        Sides(Line(text, 13, Theme.Soft), Switch(text, on, set, small: true).With(new Thickness(0, 0, 10, 0)), 8, 32).With(new Thickness(14, 0, 0, 0));

    static Grid Sides(FrameworkElement left, FrameworkElement? right, double space, double height)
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
        var panel = new Border
        {
            Background = Theme.Panel, CornerRadius = new CornerRadius(24), Padding = new Thickness(32), Width = 400, Child = inside,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            Shadow = new ThemeShadow(), Translation = new System.Numerics.Vector3(0, 0, 64),
        };
        // The keyboard stays in the card, and no button is ready to be pressed by a key that was meant for something else.
        var card = new Grid { Background = Theme.Veil, TabFocusNavigation = KeyboardNavigationMode.Cycle, IsTabStop = true, UseSystemFocusVisuals = false, Children = { panel } };
        card.Loaded += (_, _) => { if (!IsInside(FocusManager.GetFocusedElement(card.XamlRoot) as DependencyObject, card)) card.Focus(FocusState.Programmatic); };
        card.Tapped += (_, e) => e.Handled = true;
        AutomationProperties.SetName(panel, title);
        AutomationProperties.SetLiveSetting(panel, Microsoft.UI.Xaml.Automation.Peers.AutomationLiveSetting.Assertive);
        return card;
    }

    public static TextBlock Code(string code)
    {
        var text = Text($"{code[..3]} {code[3..]}", 44, null, FontWeights.SemiBold);
        (text.FontFamily, text.Margin) = (new FontFamily("Cascadia Mono, Consolas"), new Thickness(0, 6, 0, 8));
        return text.Named(string.Join(' ', code.ToCharArray()));
    }

    public static TextBlock? Problem(string? text) => text == null ? null : Text(text, 13, Theme.Accent);
}
