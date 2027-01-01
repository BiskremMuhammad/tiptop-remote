using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using System.Windows.Shell;

namespace Tiptop.Setup;

enum Page { Install, Installing, Update, Updating, OldWindows, Arm, Newer, Other, Failed, UpdateFailed, Remove, Removing, RemoveFailed, Removed }

/// One window: a PC, its words and one button. The PC's screen lights up as Tiptop goes in, then it turns to face you and Tiptop opens. Nothing here
/// touches a file: `IWork` does.
sealed class SetupWindow : Window
{
    readonly Look look = new();
    readonly IWork? work;
    readonly Image asleep = Picture(), awake = Picture();
    readonly TextBlock title, note;
    readonly StackPanel slot = new() { HorizontalAlignment = HorizontalAlignment.Center };
    readonly FrameworkElement pc;
    readonly StackPanel words = new();
    readonly Button close;
    readonly Task<BitmapSource[]> turning;
    Page page;
    ProgressBar? bar;
    /// What the installer said last, from 0 to 1.
    double part;
    bool isOver, wasStopped;
    IntPtr handle;

    /// As soft as in the app: a blur of 26, which WPF counts three times as wide. Drawn once into a picture, because a blur costs the processor more
    /// than all the rest of this window, for every frame.
    static Image Shadow(Brush shade, double scale)
    {
        const double around = 80, wide = 264, high = 39;
        var oval = new Ellipse { Width = wide, Height = high, Fill = shade, Margin = new Thickness(around), Effect = new BlurEffect { Radius = 78, RenderingBias = RenderingBias.Quality } };
        var whole = new Size(wide + 2 * around, high + 2 * around);
        oval.Measure(whole);
        oval.Arrange(new Rect(whole));
        var drawn = new RenderTargetBitmap((int)Math.Ceiling(whole.Width * scale), (int)Math.Ceiling(whole.Height * scale), 96 * scale, 96 * scale, PixelFormats.Pbgra32);
        drawn.Render(oval);
        drawn.Freeze();
        var picture = new Image { Source = drawn, Width = whole.Width, Height = whole.Height };
        Canvas.SetLeft(picture, 88 - around);
        Canvas.SetTop(picture, 303 - around);
        return picture;
    }

    static Image Picture() => new() { Width = 440, Height = 352, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(9, 0, 0, 0) };

    public SetupWindow(Page start, IWork? work)
    {
        this.work = work;
        (Title, Width, MinHeight, SizeToContent, ResizeMode, WindowStartupLocation) = ("Tiptop", 480, 560, SizeToContent.Height, ResizeMode.CanMinimize, WindowStartupLocation.CenterScreen);
        (Background, Foreground, FontFamily, FontSize) = (look.Base, look.Text, new FontFamily("Segoe UI Variable Text, Segoe UI"), 15 * look.TextScale);
        (UseLayoutRounding, FlowDirection) = (true, FlowDirection.LeftToRight);
        Icon = BitmapFrame.Create(new Uri("pack://application:,,,/Tiptop.ico"));
        // Windows draws the corners, the edge and the shadow, and all the rest is ours.
        WindowChrome.SetWindowChrome(this, new WindowChrome { CaptionHeight = 32, GlassFrameThickness = new Thickness(0, 0, 0, 1), ResizeBorderThickness = default, CornerRadius = default, UseAeroCaptionButtons = false });

        var scale = VisualTreeHelper.GetDpi(this).DpiScaleX;
        turning = Task.Run(() => Enumerable.Range(0, 16).Select(one => Look.Picture($"turn-{one:00}", scale)).ToArray());
        (asleep.Source, awake.Source) = (Look.Picture("asleep", scale), Look.Picture("turn-00", scale));
        foreach (var one in new[] { asleep, awake }) RenderOptions.SetBitmapScalingMode(one, BitmapScalingMode.HighQuality);
        var stage = new Canvas { Width = 440, Height = 352 };
        if (look.Shadow is { } shade) stage.Children.Add(Shadow(shade, scale));
        stage.Children.Add(asleep);
        stage.Children.Add(awake);
        pc = new Border { Child = stage, Margin = new Thickness(0, 8, 0, 0), HorizontalAlignment = HorizontalAlignment.Center };

        title = Words(28, look.Text, 432, 4);
        (title.FontWeight, title.FontFamily) = (FontWeights.SemiBold, new FontFamily("Segoe UI Variable Display, Segoe UI"));
        note = Words(15, look.Soft, 380, 4);
        note.MinHeight = 21 * look.TextScale;
        foreach (var one in new[] { title, note }) AutomationProperties.SetLiveSetting(one, AutomationLiveSetting.Polite);
        // A second row of words still fits into 560.
        (slot.Margin, slot.MinHeight) = (new Thickness(0, 24, 0, look.TextScale > 1 ? 28 : 7), 84);
        words.Children.Add(title);
        words.Children.Add(note);
        words.Children.Add(slot);

        close = Cross();
        var glow = new Rectangle { Width = 680, Height = 600, Fill = look.Glow };
        // Its middle at 38 % of the window as it is drawn.
        var light = new Canvas { ClipToBounds = true };
        Canvas.SetLeft(glow, -100);
        Canvas.SetTop(glow, 213 - 300);
        light.Children.Add(glow);
        var column = new StackPanel();
        column.Children.Add(pc);
        column.Children.Add(words);
        Content = new Grid { Children = { light, column, close } };

        PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape) { e.Handled = true; Leave(); } };
        SourceInitialized += (_, _) =>
        {
            handle = new WindowInteropHelper(this).Handle;
            HwndSource.FromHwnd(handle)!.AddHook(Hear);
            Native.Round(handle, look.IsDark);
        };
        Loaded += (_, _) => Activate();
        Show(start);
        Fit();
    }

    TextBlock Words(double size, Brush color, double width, double above) => new()
    {
        FontSize = size * look.TextScale, Foreground = color, MaxWidth = width, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center,
        HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, above, 0, 0), LineHeight = size * look.TextScale * (size == 28 ? 1.25 : 1.4), LineStackingStrategy = LineStackingStrategy.BlockLineHeight,
    };

    /// Two rows equally long, so that no word stands alone: as narrow as it gets without one more row.
    static void Even(TextBlock words, double width)
    {
        double High(double at) { words.MaxWidth = at; words.Measure(new Size(at, double.PositiveInfinity)); return words.DesiredSize.Height; }
        var (high, least) = (High(width), width / 2);
        for (var most = width; most - least > 2;) { var middle = (least + most) / 2; if (High(middle) > high) least = middle; else width = most = middle; }
        words.MaxWidth = width;
    }

    /// The PC keeps its size, unless this screen has no room for the words and the button below it.
    void Fit()
    {
        words.Measure(new Size(480, double.PositiveInfinity));
        var room = SystemParameters.WorkArea.Height - words.DesiredSize.Height - 8;
        if (room < 352) pc.LayoutTransform = new ScaleTransform(Math.Max(0.2, room / 352), Math.Max(0.2, room / 352));
        if (SystemParameters.WorkArea.Height < 560) MinHeight = SystemParameters.WorkArea.Height;
    }

    static double Light(Page page) => page switch { Page.Install or Page.Installing or Page.Updating => 0.3, Page.Update or Page.Newer or Page.Remove or Page.Removing => 1, _ => 0 };
    bool IsWorking => page is Page.Installing or Page.Updating or Page.Removing;

    void Show(Page next)
    {
        var isFirst = !IsLoaded;
        page = next;
        (title.Text, note.Text) = next switch
        {
            Page.Install => ("Tiptop", ""),
            Page.Installing => ("Tiptop", "Installing…"),
            Page.Update => ("A new Tiptop", "Open connections end for a moment."),
            Page.Updating => ("Tiptop", "Updating…"),
            Page.OldWindows => ("Tiptop needs Windows 11", "This PC has an older one."),
            Page.Arm => ("Tiptop doesn’t run here", "It needs an Intel or AMD processor."),
            Page.Newer => ("You have a newer Tiptop", ""),
            // First there, then here. Otherwise this PC stands in the lists twice.
            Page.Other => ("Remove the old Tiptop first", "On another device, remove this PC from your account. Then remove Tiptop here."),
            Page.Failed => ("That didn’t work", "Nothing was installed."),
            Page.UpdateFailed => ("That didn’t work", "Your old Tiptop is still here."),
            Page.Remove => ("Remove Tiptop?", "Your device list stays on this PC."),
            Page.Removing => ("Tiptop", "Removing…"),
            Page.RemoveFailed => ("That didn’t work", "Tiptop is still on this PC."),
            _ => ("Removed", ""),
        };
        Even(note, 380);
        slot.Children.Clear();
        bar = null;
        Button? focus = null;
        void Press(string text, Action pressed) => slot.Children.Add(focus = Main(text, pressed));
        switch (next)
        {
            case Page.Install: Press("Install", () => Go(Page.Installing)); break;
            case Page.Update: Press("Update", () => Go(Page.Updating)); break;
            case Page.Failed: Press("Try again", () => Go(Page.Installing)); break;
            case Page.UpdateFailed: Press("Try again", () => Go(Page.Updating)); break;
            case Page.RemoveFailed: Press("Try again", () => Go(Page.Removing)); break;
            case Page.Newer: Press("Open Tiptop", () => _ = Open()); break;
            case Page.Other:
                Press("Open Settings", () => { Begin("ms-settings:appsfeatures"); Close(); });
                slot.Children.Add(Link("Close", Close));
                break;
            case Page.Remove:
                Press("Remove", () => Go(Page.Removing));
                slot.Children.Add(focus = Link("Cancel", Close));
                break;
            // Windows doesn't say how far that is. Only the light goes out.
            case Page.Removing: break;
            case Page.Installing or Page.Updating: slot.Children.Add(bar = Bar(note.Text)); break;
            default: Press("Close", Close); break;
        }
        close.IsEnabled = next != Page.Removing;
        AutomationProperties.SetName(close, IsWorking ? "Cancel" : "Close");
        awake.Opacity = Light(next);
        if (work == null && IsWorking) Set(0.62);
        Dispatcher.BeginInvoke(new Action(() =>
        {
            // While it works nothing can be pressed but the X.
            if (focus != null) focus.Focus(); else if (close.IsEnabled) close.Focus();
            if (isFirst) return;
            foreach (var one in new[] { title, note }.Where(one => one.Text != ""))
                (UIElementAutomationPeer.FromElement(one) ?? UIElementAutomationPeer.CreatePeerForElement(one))?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
        }), System.Windows.Threading.DispatcherPriority.Loaded);
        if (!isFirst) foreach (var one in new UIElement[] { title, note, slot }) one.BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, Time(0.25)) { EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut } });
    }

    static Duration Time(double seconds) => TimeSpan.FromSeconds(Look.IsStill ? 0.2 : seconds);

    async void Go(Page to)
    {
        var back = page;
        (part, isOver, wasStopped) = (0, false, false);
        Show(to);
        if (work == null) return;
        var shown = Progress(to);
        bool went;
        try { went = await work.Do(handle); }
        catch (Exception error) when (error is Win32Exception or InvalidOperationException or System.IO.IOException or UnauthorizedAccessException) { went = false; }
        if (!went)
        {
            isOver = true;
            var hasOne = System.IO.File.Exists(Program.App);
            Show(to == Page.Removing ? Page.RemoveFailed : wasStopped ? hasOne ? Page.Update : Page.Install : hasOne ? Page.UpdateFailed : Page.Failed);
            Activate();
            return;
        }
        part = 1;
        await shown;
        if (to == Page.Removing) { Show(Page.Removed); return; }
        await Turn();
        await Open();
    }

    /// Follows what the installer says, never backwards. The light takes at least a second and a half.
    async Task Progress(Page of)
    {
        var (clock, shown) = (Stopwatch.StartNew(), 0.0);
        while (!isOver && shown < 1)
        {
            var time = Math.Min(1, clock.Elapsed.TotalSeconds / 1.5);
            var wanted = of == Page.Removing ? time : Math.Min(time, part);
            // Nothing new to show: the PC has the files to write.
            if (wanted <= shown) { await Task.Delay(30); continue; }
            await Frame();
            shown = Math.Max(shown, Math.Min(wanted, shown + 0.04));
            if (!isOver) Set(shown);
        }
    }

    void Set(double shown)
    {
        if (bar != null) bar.Value = shown * 100;
        awake.Opacity = page == Page.Removing ? 1 - shown : 0.3 + 0.7 * shown;
    }

    async Task Turn()
    {
        var pictures = await turning;
        if (!Look.IsStill)
        {
            asleep.Visibility = Visibility.Hidden;
            // Half a second. A PC that is busy for a moment shows the turn later, and doesn't leave it out.
            var (clock, time) = (Stopwatch.StartNew(), 0.0);
            while (true)
            {
                await Frame();
                time = Math.Min(1, time + Math.Min(0.05, clock.Elapsed.TotalSeconds) / 0.5);
                clock.Restart();
                var eased = 1 - Math.Pow(1 - time, 3);
                awake.Source = pictures[(int)Math.Round(eased * 15)];
                awake.Margin = new Thickness(9 - 9 * eased, 0, 0, 0);
                if (time >= 1) break;
            }
        }
        await Task.Delay(200);
    }

    static Task Frame()
    {
        var done = new TaskCompletionSource<bool>();
        void Next(object? sender, EventArgs e) { CompositionTarget.Rendering -= Next; done.TrySetResult(true); }
        CompositionTarget.Rendering += Next;
        return done.Task;
    }

    /// This window goes only once Tiptop's is there, so that the screen is never empty. It waits twenty seconds at most.
    async Task Open()
    {
        IsEnabled = false;
        if (work != null || page == Page.Newer)
        {
            Native.AllowSetForegroundWindow(-1);
            using var app = Begin(Program.App);
            for (var i = 0; app != null && i < 600; i++)
            {
                try { app.Refresh(); if (app.HasExited || Native.IsSeen(app.MainWindowHandle)) break; }
                catch (Exception error) when (error is InvalidOperationException or Win32Exception) { break; }
                await Task.Delay(30);
            }
        }
        for (var clock = Stopwatch.StartNew(); clock.Elapsed.TotalSeconds < 0.25;)
        {
            await Frame();
            Native.Opacity(handle, Math.Max(0, 1 - clock.Elapsed.TotalSeconds / 0.25));
        }
        isOver = true;
        page = Page.Removed;
        Close();
    }

    static Process? Begin(string what)
    {
        try { return Process.Start(new ProcessStartInfo(what) { UseShellExecute = true, WorkingDirectory = what == Program.App ? Program.Folder : "" }); }
        catch (Exception error) when (error is Win32Exception or InvalidOperationException or System.IO.FileNotFoundException) { return null; }
    }

    void Leave() { if (IsWorking) Stop(); else Close(); }

    /// Half way it takes back what it did, and then the first page is there again.
    void Stop()
    {
        if (work is not { CanStop: true } || wasStopped || part >= 1) return;
        wasStopped = true;
        close.IsEnabled = false;
        work.Stop();
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        // Also when Windows or the taskbar asks.
        if (IsWorking && work != null) { e.Cancel = true; Stop(); }
        base.OnClosing(e);
    }

    IntPtr Hear(IntPtr window, int message, IntPtr first, IntPtr second, ref bool handled)
    {
        if ((uint)message != Native.Message) return IntPtr.Zero;
        // The end is only what the installer ends with.
        if (first.ToInt64() == 1 && IsWorking) part = Math.Max(part, Math.Min(0.99, second.ToInt64() / 1000.0));
        if (first.ToInt64() == 2) { if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal; Activate(); }
        handled = true;
        return IntPtr.Zero;
    }

    // The parts, by design/DESIGN.md.

    static FrameworkElementFactory Of<T>(params (DependencyProperty What, object Value)[] with)
    {
        var made = new FrameworkElementFactory(typeof(T));
        foreach (var (what, value) in with) made.SetValue(what, value);
        return made;
    }

    Button Press(string text, Action pressed, double corner, FrameworkElementFactory ground)
    {
        ground.AppendChild(Of<ContentPresenter>((HorizontalAlignmentProperty, HorizontalAlignment.Center), (VerticalAlignmentProperty, VerticalAlignment.Center)));
        // 2 wide and 3 outside, only with the keyboard.
        var ring = new Style(typeof(Control));
        ring.Setters.Add(new Setter(Control.TemplateProperty, new ControlTemplate(typeof(Control)) { VisualTree = Of<Border>((Border.BorderBrushProperty, look.Accent), (Border.BorderThicknessProperty, new Thickness(2)), (Border.CornerRadiusProperty, new CornerRadius(corner + 5)), (MarginProperty, new Thickness(-5))) }));
        var button = new Button { Content = text, Template = new ControlTemplate(typeof(Button)) { VisualTree = ground }, FocusVisualStyle = ring, Cursor = Cursors.Hand, HorizontalAlignment = HorizontalAlignment.Center };
        button.Click += (_, _) => pressed();
        return button;
    }

    Button Main(string text, Action pressed)
    {
        var high = Math.Max(44, 20 * look.TextScale + 16);
        var button = Press(text, pressed, high / 2, Of<Border>((Border.BackgroundProperty, look.Button), (Border.CornerRadiusProperty, new CornerRadius(high / 2)), (Border.PaddingProperty, new Thickness(32, 0, 32, 0))));
        (button.Height, button.MinWidth, button.Foreground, button.FontWeight, button.IsDefault) = (high, 132, look.ButtonText, FontWeights.SemiBold, true);
        var size = new ScaleTransform();
        (button.RenderTransform, button.RenderTransformOrigin) = (size, new Point(0.5, 0.5));
        void To(double value) { foreach (var side in new[] { ScaleTransform.ScaleXProperty, ScaleTransform.ScaleYProperty }) size.BeginAnimation(side, new DoubleAnimation(Look.IsStill ? 1 : value, TimeSpan.FromSeconds(0.15))); }
        button.PreviewMouseLeftButtonDown += (_, _) => To(0.97);
        button.PreviewMouseLeftButtonUp += (_, _) => To(1);
        button.MouseLeave += (_, _) => To(1);
        return button;
    }

    Button Link(string text, Action pressed)
    {
        var button = Press(text, pressed, 10, Of<Border>((Border.BackgroundProperty, Brushes.Transparent), (Border.PaddingProperty, new Thickness(8, 0, 8, 0))));
        (button.FontSize, button.Foreground, button.Margin, button.MinHeight) = (13 * look.TextScale, look.Accent, new Thickness(0, 8, 0, 0), Math.Max(30, 18 * look.TextScale + 12));
        return button;
    }

    /// 46 x 32, as Windows' own.
    Button Cross()
    {
        var cross = new Path { Data = Geometry.Parse("M0,0 L10,10 M10,0 L0,10"), Stroke = look.Text, StrokeThickness = 1, Width = 10, Height = 10, UseLayoutRounding = false };
        var button = Press("", Leave, 0, Of<Border>((Border.BackgroundProperty, new TemplateBindingExtension(BackgroundProperty))));
        (button.Content, button.Width, button.Height, button.Background, button.Cursor) = (cross, 46, 32, Brushes.Transparent, Cursors.Arrow);
        (button.HorizontalAlignment, button.VerticalAlignment) = (HorizontalAlignment.Right, VerticalAlignment.Top);
        // Inside here, or the edge of the window would cut it off.
        button.FocusVisualStyle = new Style(typeof(Control)) { Setters = { new Setter(Control.TemplateProperty, new ControlTemplate(typeof(Control)) { VisualTree = Of<Border>((Border.BorderBrushProperty, look.Accent), (Border.BorderThicknessProperty, new Thickness(2)), (MarginProperty, new Thickness(4)), (Border.CornerRadiusProperty, new CornerRadius(4))) }) } };
        void Under(bool isUnder) => (button.Background, cross.Stroke) = isUnder ? (look.IsContrast ? SystemColors.HighlightBrush : new SolidColorBrush(Color.FromRgb(0xC4, 0x2B, 0x1C)), look.IsContrast ? SystemColors.HighlightTextBrush : Brushes.White) : (Brushes.Transparent, look.Text);
        button.MouseEnter += (_, _) => Under(true);
        button.MouseLeave += (_, _) => Under(false);
        button.IsEnabledChanged += (_, _) => { cross.Opacity = button.IsEnabled ? 1 : 0.35; if (!button.IsEnabled) Under(false); };
        WindowChrome.SetIsHitTestVisibleInChrome(button, true);
        return button;
    }

    ProgressBar Bar(string name)
    {
        var track = Of<Border>((Border.BackgroundProperty, look.Fill), (Border.CornerRadiusProperty, new CornerRadius(2)));
        track.Name = "PART_Track";
        var done = Of<Border>((Border.BackgroundProperty, look.IsContrast ? SystemColors.HighlightBrush : look.Accent), (Border.CornerRadiusProperty, new CornerRadius(2)), (HorizontalAlignmentProperty, HorizontalAlignment.Left));
        done.Name = "PART_Indicator";
        var both = Of<Grid>();
        both.AppendChild(track);
        both.AppendChild(done);
        var made = new ProgressBar { Width = 200, Height = 4, Margin = new Thickness(0, 20, 0, 0), Maximum = 100, Template = new ControlTemplate(typeof(ProgressBar)) { VisualTree = both } };
        AutomationProperties.SetName(made, name);
        return made;
    }
}
