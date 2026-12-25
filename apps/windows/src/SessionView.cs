using System.Runtime.InteropServices;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.ApplicationModel.DataTransfer;
using WinRT;

namespace Tiptop;

/// Inside another computer: its screen, and a bar to leave it.
sealed partial class SessionView : Grid
{
    const double BarHeight = 48;
    readonly RemoteSession session;
    readonly MainWindow window;
    readonly nint handle;
    readonly SwapChainPanel panel = new();
    readonly Grid bar = new() { Height = BarHeight, VerticalAlignment = VerticalAlignment.Top, Background = Theme.Base };
    /// Nothing while all is well.
    readonly TextBlock status = Ui.Line("", 13, Theme.Soft);
    readonly Button full;
    readonly ColumnDefinition captions = new();
    /// About files: in the bar, or over the picture while there is no bar.
    readonly Border files = new() { VerticalAlignment = VerticalAlignment.Center };
    object? shownFiles;
    ProgressRing? moving;
    /// Counts clicks: which button, when, where, and how many so far.
    (byte Button, ulong Time, Windows.Foundation.Point At, uint Count) last;

    public SessionView(RemoteSession session, MainWindow window, nint handle)
    {
        (this.session, this.window, this.handle) = (session, window, handle);
        Background = Theme.Black;
        full = Ui.Quiet("Full screen", window.ToggleFullScreen);
        var name = Ui.Line(session.Name, 13, null, FontWeights.SemiBold).With(across: HorizontalAlignment.Center);
        var drag = new Border { Background = Theme.Clear };
        var right = Ui.Across(4, status.With(new Thickness(0, 0, 6, 0)), full, Ui.Quiet("Leave", session.Leave)).With(down: VerticalAlignment.Center);
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bar.ColumnDefinitions.Add(captions);
        SetColumnSpan(name, 4);
        name.IsHitTestVisible = false;
        // Not over the files: what drags the window can't be clicked.
        SetColumn(drag, 1);
        SetColumn(right, 2);
        foreach (var part in (UIElement[])[drag, name, right]) bar.Children.Add(part);
        Children.Add(panel);
        Children.Add(bar);

        Loaded += (_, _) =>
        {
            window.DragBy(drag);
            window.AppWindow.Changed += WindowChanged;
            window.Activated += Activated;
            panel.CompositionScaleChanged += (_, _) => Fit();
            Place();
            Fit();
            // It may have been slow already before there was a picture.
            ShowStatus();
        };
        Unloaded += (_, _) =>
        {
            window.AppWindow.Changed -= WindowChanged;
            window.Activated -= Activated;
            window.DragBy(null);
        };
        panel.SizeChanged += (_, _) => Fit();
        session.Changed += ShowStatus;
        session.Files.Changed += ShowFiles;
        Listen();
        TakeFiles();
    }

    void ShowStatus()
    {
        var words = session.IsSlow ? "Slow connection" : "";
        if (status.Text == words) return;
        status.Text = words;
        if (words == "") return;
        Motion.To(status, "Opacity", 1, Motion.Quick, start: 0);
        Ui.Say(status, words);
    }

    // MARK: Files

    void TakeFiles()
    {
        AllowDrop = true;
        DragOver += (_, e) =>
        {
            if (!e.DataView.Contains(StandardDataFormats.StorageItems)) return;
            e.AcceptedOperation = DataPackageOperation.Copy;
            e.DragUIOverride.Caption = $"Send to {session.Name}";
        };
        Drop += async (_, e) =>
        {
            var wait = e.GetDeferral();
            try
            {
                var paths = (await e.DataView.GetStorageItemsAsync()).Select(item => item.Path).ToArray();
                // Such as an attachment that is dragged right out of a mail.
                if (paths.Any(string.IsNullOrEmpty)) session.Files.Say("Save it on this PC first, then drag it here.");
                else session.Files.Send(paths);
            }
            catch (Exception) { session.Files.Say("That can’t be sent."); }
            finally { wait.Complete(); }
        };
    }

    /// Only made again when it says something else, so that a click on Stop doesn't miss.
    void ShowFiles()
    {
        if (!Equals(shownFiles, session.Files.What))
        {
            shownFiles = session.Files.What;
            files.Child = session.Files.Line();
            moving = (files.Child as Panel)?.Children.OfType<ProgressRing>().FirstOrDefault();
        }
        if (moving != null) moving.Value = session.Files.Percent;
        var isInBar = bar.Visibility == Visibility.Visible;
        var place = isInBar ? bar : (Panel)this;
        if (files.Parent != place)
        {
            (files.Parent as Panel)?.Children.Remove(files);
            place.Children.Add(files);
        }
        files.Visibility = shownFiles == null ? Visibility.Collapsed : Visibility.Visible;
        files.MaxWidth = isInBar ? 320 : 480;
        files.Margin = isInBar ? new Thickness(14, 0, 0, 0) : new Thickness(0, 12, 0, 0);
        files.Padding = isInBar ? default : new Thickness(14, 6, 14, 6);
        files.CornerRadius = new CornerRadius(isInBar ? 0 : 18);
        files.Background = isInBar ? null : Theme.Panel;
        (files.HorizontalAlignment, files.VerticalAlignment) = isInBar ? (HorizontalAlignment.Left, VerticalAlignment.Center) : (HorizontalAlignment.Center, VerticalAlignment.Top);
    }

    void WindowChanged(AppWindow sender, AppWindowChangedEventArgs change) { if (change.DidPresenterChange) Place(); }
    /// Nothing may stay pressed there when this PC's keyboard goes elsewhere.
    void Activated(object sender, WindowActivatedEventArgs e) { if (e.WindowActivationState == WindowActivationState.Deactivated) session.ReleaseAll(); }

    void Place()
    {
        var isFull = window.IsFull;
        panel.Margin = new Thickness(0, isFull ? 0 : BarHeight, 0, 0);
        full.Content = isFull ? "Exit full screen" : "Full screen";
        captions.Width = new GridLength(isFull ? 10 : window.AppWindow.TitleBar.RightInset / (XamlRoot?.RasterizationScale ?? 1) + 4);
        ShowBar(!isFull);
    }

    void ShowBar(bool show) { bar.Visibility = show ? Visibility.Visible : Visibility.Collapsed; ShowFiles(); }

    unsafe void Fit()
    {
        if (!panel.IsLoaded || panel.ActualWidth < 1 || panel.ActualHeight < 1) return;
        var scale = panel.CompositionScaleX;
        var native = MarshalInspectable<SwapChainPanel>.FromManaged(panel);
        try { session.Show(native, handle, (uint)Math.Round(panel.ActualWidth * scale), (uint)Math.Round(panel.ActualHeight * panel.CompositionScaleY), scale); }
        finally { Marshal.Release(native); }
    }

    // MARK: Mouse

    void Listen()
    {
        panel.PointerMoved += (_, e) =>
        {
            var point = e.GetCurrentPoint(panel);
            // Pushing against the top edge shows the bar.
            if (window.IsFull && point.Position.Y < 2) ShowBar(true);
            else if (window.IsFull && point.Position.Y > 80) ShowBar(false);
            // With one button held, the others are told here.
            if (!Press(point)) { var (x, y) = Spot(point); session.Pointer(x, y); }
            e.Handled = true;
        };
        panel.PointerPressed += (_, e) => { panel.CapturePointer(e.Pointer); Press(e.GetCurrentPoint(panel)); e.Handled = true; };
        panel.PointerReleased += (_, e) => { Press(e.GetCurrentPoint(panel)); panel.ReleasePointerCapture(e.Pointer); e.Handled = true; };
        panel.PointerCanceled += (_, _) => session.ReleaseAll();
        panel.PointerWheelChanged += (_, e) =>
        {
            var wheel = e.GetCurrentPoint(panel).Properties;
            // A wheel turns in whole notches of three lines; a touchpad moves by pixels.
            var (delta, isPrecise) = (wheel.MouseWheelDelta / 120.0, wheel.MouseWheelDelta % 120 != 0);
            var amount = delta * (isPrecise ? 50 : 3);
            if (wheel.IsHorizontalMouseWheel) session.Scroll(-amount, 0, isPrecise); else session.Scroll(0, amount, isPrecise);
            e.Handled = true;
        };
    }

    bool Press(PointerPoint point)
    {
        var (button, down) = point.Properties.PointerUpdateKind switch
        {
            PointerUpdateKind.LeftButtonPressed => (0, true),
            PointerUpdateKind.LeftButtonReleased => (0, false),
            PointerUpdateKind.RightButtonPressed => (1, true),
            PointerUpdateKind.RightButtonReleased => (1, false),
            PointerUpdateKind.MiddleButtonPressed => (2, true),
            PointerUpdateKind.MiddleButtonReleased => (2, false),
            PointerUpdateKind.XButton1Pressed => (3, true),
            PointerUpdateKind.XButton1Released => (3, false),
            PointerUpdateKind.XButton2Pressed => (4, true),
            PointerUpdateKind.XButton2Released => (4, false),
            _ => (-1, false),
        };
        if (button < 0) return false;
        if (down)
        {
            var (time, at) = (point.Timestamp, point.Position);
            var again = last.Button == button && time - last.Time < Native.GetDoubleClickTime() * 1000 && Math.Abs(at.X - last.At.X) < 4 && Math.Abs(at.Y - last.At.Y) < 4;
            last = ((byte)button, time, at, again ? last.Count + 1 : 1);
        }
        var (x, y) = Spot(point);
        session.Button(x, y, (byte)button, down, Math.Max(last.Count, 1));
        return true;
    }

    /// As a fraction of the picture, which stands in the middle as big as fits.
    (double, double) Spot(PointerPoint point)
    {
        var (width, height) = (panel.ActualWidth, panel.ActualHeight);
        var scale = Math.Min(width / session.Size.Width, height / session.Size.Height);
        double Part(double at, double all, double picture) => picture > 0 ? Math.Clamp((at - (all - picture) / 2) / picture, 0, 1) : 0;
        return (Part(point.Position.X, width, session.Size.Width * scale), Part(point.Position.Y, height, session.Size.Height * scale));
    }
}
