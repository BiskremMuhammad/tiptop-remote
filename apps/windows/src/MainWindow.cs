using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Graphics;
using Windows.System;

namespace Tiptop;

enum Page { Home, Look, Settings, Help, Licences, Report }

sealed partial class MainWindow : Window
{
    public Page Page = Page.Home;
    public nint Handle { get; }
    public bool IsFull => AppWindow.Presenter.Kind == AppWindowPresenterKind.FullScreen;
    /// Closing the window ends the app, unless this PC can be opened.
    public Func<bool> StaysOpen = () => false;
    public readonly Front Front = new();
    /// Null when a store brings new ones, or nobody does.
    public NewVersions? Versions
    {
        get;
        set { field = value; if (value != null) value.Changed += ShowDot; }
    }
    /// Null in a copy without a server.
    public WeeklyReport? Report
    {
        get;
        set { field = value; if (value != null) value.Changed += () => DispatcherQueue.TryEnqueue(Layout); }
    }
    readonly Microsoft.UI.Dispatching.DispatcherQueueTimer asks;
    /// Somebody has the window in front of them since then.
    long cameBack;
    /// On the icon of Help: a newer version waits. Each bar has its own, because the last one is still there while the next comes.
    Ellipse? dot;
    Button? helps;
    bool hasDot;
    const string Waits = "Help, update waiting";

    readonly Grid root = new(), bar = new() { Height = 48, VerticalAlignment = VerticalAlignment.Top };
    readonly Border handle = new() { Background = Theme.Clear };
    readonly Slot buttons = new() { VerticalAlignment = VerticalAlignment.Center }, settings = new(), help = new(), licences = new(), last = new(), cards = new();
    readonly ColumnDefinition captions = new() { Width = new GridLength(146) };
    /// What moves the window: a page that covers everything, or else what is below it.
    UIElement? pageDrag, drag;
    /// Everything but the questions.
    Cover? behind;
    AppModel? model;
    Home? home;
    HomeStyleButton? style;
    Button? changeLook, theme;
    bool isSigningIn, isRecovering, codeCanWait;
    (string Title, string Note, string Yes, Action Act)? question;

    public MainWindow()
    {
        Title = "Tiptop Remote";
        asks = DispatcherQueue.CreateTimer();
        asks.IsRepeating = false;
        asks.Tick += (_, _) => AskForReports();
        Front.Changed += () => { cameBack = Environment.TickCount64; OfferReports(); };
        Handle = Win32Interop.GetWindowFromWindowId(AppWindow.Id);
        ShowOnceDrawn();
        AppWindow.SetIcon(System.IO.Path.Combine(AppContext.BaseDirectory, "Tiptop.ico"));
        ExtendsContentIntoTitleBar = true;
        AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Tall;
        var scale = Native.GetDpiForWindow(Handle) / 96.0;
        var area = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
        var (width, height) = (Math.Min((int)(1080 * scale), area.Width), Math.Min((int)(700 * scale), area.Height));
        AppWindow.MoveAndResize(new RectInt32(area.X + (area.Width - width) / 2, area.Y + (area.Height - height) / 2, width, height));
        if (AppWindow.Presenter is OverlappedPresenter presenter) (presenter.PreferredMinimumWidth, presenter.PreferredMinimumHeight) = ((int)(820 * scale), (int)(600 * scale));
        AppWindow.Closing += (_, e) =>
        {
            if (!StaysOpen()) return;
            // Closing the window must not cut off a device that is connected to this PC.
            e.Cancel = true;
            home?.Leave();
            Report?.Answer(false);
            AppWindow.Hide();
        };
        Activated += (_, e) => { Front.Activated(e.WindowActivationState != WindowActivationState.Deactivated); Seen(); };
        AppWindow.Changed += (_, _) => Seen();
        void Seen()
        {
            Front.Shown(IsSeen);
            // What was drawn meanwhile had to do with the last answer.
            if (IsSeen && captions.Width.Value != CaptionWidth) DispatcherQueue.TryEnqueue(Layout);
        }

        // Also what a button or a text field keeps for itself.
        root.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, _) => Front.Touched()), true);
        root.AddHandler(UIElement.KeyDownEvent, new KeyEventHandler((_, _) => Front.Touched()), true);
        // When the window comes up, Windows puts the keyboard on something and may draw the ring there. It belongs to whoever uses the keyboard.
        root.PreviewKeyDown += (_, _) => UsesKeyboard = true;
        root.PointerEntered += Look;
        root.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler(Look), true);
        void Look(object _, PointerRoutedEventArgs e) => UsesFingers = e.Pointer.PointerDeviceType == Microsoft.UI.Input.PointerDeviceType.Touch;
        root.GotFocus += (_, e) => { if (!UsesKeyboard && e.OriginalSource is Control { FocusState: FocusState.Keyboard } marked) marked.Focus(FocusState.Pointer); };

        root.Background = Theme.Base;
        root.Children.Add(new Rectangle { Fill = Theme.Glow });
        root.Children.Add(Nowhere);
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bar.ColumnDefinitions.Add(captions);
        Grid.SetColumn(buttons, 1);
        bar.Children.Add(handle);
        bar.Children.Add(buttons);
        Content = root;
        Drag();
        Theme.Changed += Colour;
        Colour();
    }

    /// Another one takes the place of the last, and begins at home.
    public void Show(AppModel model)
    {
        var before = behind;
        (this.model, Page, question) = (model, Page.Home, null);
        (isSigningIn, isRecovering, codeCanWait) = (false, false, false);
        foreach (var part in (FrameworkElement[])[settings, help, licences, last, bar]) (part.Parent as Panel)?.Children.Remove(part);
        home = new(model, this);
        behind = new(new Grid { Children = { home, settings, help, licences, last, bar } }) { IsCovered = Ui.InFront != null };
        if (before == null)
        {
            root.Children.Add(behind);
            root.Children.Add(cards);
            Theme.Changed += Layout;
            root.SizeChanged += (_, _) => FitBar();
            // Also when somebody makes all text in Windows larger.
            buttons.SizeChanged += (_, _) => FitBar();
        }
        else root.Children[root.Children.IndexOf(before)] = behind;
        void Follow()
        {
            if (model.Account?.IsActive == true) isSigningIn = false;
            if (model.Account?.IsWaiting != true) isRecovering = false;
            Layout();
        }
        model.Viewer.Changed += Follow;
        model.Host.Changed += Follow;
        if (model.Account != null) model.Account.Changed += Follow;
        Layout();
    }

    /// Windows draws the three buttons itself, and needs their colours.
    void Colour()
    {
        root.RequestedTheme = Theme.IsDark ? ElementTheme.Dark : ElementTheme.Light;
        var bar = AppWindow.TitleBar;
        (bar.ButtonBackgroundColor, bar.ButtonInactiveBackgroundColor) = (Theme.Clear.Color, Theme.Clear.Color);
        (bar.ButtonForegroundColor, bar.ButtonInactiveForegroundColor) = (Theme.Text.Color, Theme.Soft.Color);
        (bar.ButtonHoverBackgroundColor, bar.ButtonHoverForegroundColor) = (Theme.Fill.Color, Theme.Text.Color);
        (bar.ButtonPressedBackgroundColor, bar.ButtonPressedForegroundColor) = (Theme.Line.Color, Theme.Text.Color);
    }

    public void Go(Page page)
    {
        if (Page == page) return;
        Page = page;
        home?.Update();
    }

    /// A key was pressed in this window since the app started.
    public bool UsesKeyboard;
    /// The last press in this window was a finger's, not that of a mouse or a pen.
#if DEMO
    public bool UsesFingers { get => field || Demo.IsOn && Demo.Has("--fingers"); private set { if (field == value) return; field = value; FingersChanged?.Invoke(); } }
#else
    public bool UsesFingers { get; private set { if (field == value) return; field = value; FingersChanged?.Invoke(); } }
#endif
    public event Action? FingersChanged;
    public bool IsSigningIn => isSigningIn;
    public void SignIn() { isSigningIn = true; Layout(); }

    public void Confirm(string title, string note, string yes, Action act) { question = (title, note, yes, act); Layout(); }

    /// How much of the bar belongs to Windows' own buttons.
    public double CaptionWidth => IsFull ? 0 : kept is { } width && AppWindow.TitleBar.RightInset == 0 ? width : captionRoom.Look(IsSeen, AppWindow.TitleBar.RightInset, root.XamlRoot?.RasterizationScale ?? 1);
    readonly CaptionRoom captionRoom = new();
    /// As it was before Windows' buttons went. Without them it says there is no room.
    double? kept;
    bool hasCaptions = true;
    /// Moves nothing: the picture has all of the window. One point in the corner, because for less than that Windows keeps the last part.
    public readonly Border Nowhere = new() { Width = 1, Height = 1, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top };

    /// Windows' own buttons, which draw over everything.
    public void ShowCaptions(bool on)
    {
        if (hasCaptions == on) return;
        if (!on && !IsFull) kept = CaptionWidth;
        hasCaptions = on;
        // In full screen there are none, and there is no title bar of our own. It counts again after that.
        if (ExtendsContentIntoTitleBar) AppWindow.TitleBar.PreferredHeightOption = CaptionHeight;
    }
    TitleBarHeightOption CaptionHeight => hasCaptions ? TitleBarHeightOption.Tall : TitleBarHeightOption.Collapsed;
    /// Not minimised, and not closed to the icon near the clock.
    bool IsSeen => Native.IsWindowVisible(Handle) && !Native.IsIconic(Handle);

    /// Everything around the stage follows from the state.
    public void Layout()
    {
        if (model == null || home == null) return;
        var (isHome, isInside) = (Page is Page.Home or Page.Look, home.IsInside);
        if (home.IsHitTestVisible != isHome || home.Opacity != (isHome ? 1 : 0)) Motion.Fade(home, isHome);
        settings.Show(Page is Page.Settings or Page.Report ? Page.Settings : null, () => new SettingsView(model, this), from: 0);
        help.Show(Page is Page.Help or Page.Licences ? Page.Help : null, () => new HelpView(() => Go(Page.Licences), Versions, model.Settings), from: 0);
        licences.Show(Page == Page.Licences ? Page : null, () => new LicencesView(), from: 0);
        this.last.Show(Page == Page.Report ? Page : null, () => Report?.Newest is { } sent ? new LastReportView(sent) : null, from: 0);
        // Help stays as it was behind the licences, at the same place, and Settings behind the last report.
        void Behind(Slot page, bool isCovered, bool isBack, Action returns)
        {
            var isSeen = isCovered ? Visibility.Collapsed : Visibility.Visible;
            if (page.Visibility == isSeen) return;
            page.Visibility = isSeen;
            if (isCovered) return;
            Motion.Arrive(page, from: 0);
            // Once what had the keyboard is gone.
            if (isBack) DispatcherQueue.TryEnqueue(() => returns());
        }
        Behind(help, Page == Page.Licences, Page == Page.Help, () => help.Children.OfType<HelpView>().FirstOrDefault()?.Return());
        Behind(settings, Page == Page.Report, Page == Page.Settings, () => settings.Children.OfType<SettingsView>().FirstOrDefault()?.Return());

        captions.Width = new GridLength(CaptionWidth);
        bar.Visibility = isInside ? Visibility.Collapsed : Visibility.Visible;
        // While somebody picks a look, there is only the "Done" of that.
        buttons.Show(home.IsBusy || Page == Page.Look ? null : (model, Page, model.First, home.Device != null, home.HasChoice, Theme.IsDark), () => !isHome
            ? (Page == Page.Report ? Ui.Quiet("Back", () => Go(Page.Settings)) : Ui.Quiet("Done", () => Go(Page == Page.Licences ? Page.Help : Page.Home))).On(VirtualKey.Escape)
            // The first pages have one way on, and one that leaves them for later.
            : model.First is { } first ? Ui.Across(4, ThemeSwitch(model), first == FirstPage.Welcome ? Ui.Quiet("Not now", () => { model.SkipWelcome(); home.Update(); }).On(VirtualKey.Escape) : null)
            : Ui.Across(4, home.Device == null ? null : (changeLook = Ui.Quiet("Change look", () => Go(Page.Look))), home.HasChoice ? (style = new(home.SwitchStyle)).Button : null, theme = ThemeSwitch(model), HelpButton(), Ui.Quiet("Settings", () => Go(Page.Settings))), isStill: true);
        // Not made again for this, or the button would lose the keyboard. In the list, each computer has its own "Change look".
        if (changeLook != null) changeLook.Visibility = home.IsList ? Visibility.Collapsed : Visibility.Visible;
        style?.Show(home.IsList);
        FitBar();

        var (viewer, host) = (model.Viewer, model.Host);
        if (question is { } ask) cards.Show(ask, () => Ui.Card(ask.Title, ask.Note, Ui.Primary(ask.Yes, () => { question = null; ask.Act(); Layout(); }), Ui.Link("Cancel", () => { question = null; Layout(); }).On(VirtualKey.Escape)), from: 0);
        else if (viewer.CodeCheck is { } check)
            cards.Show(check, () => Pairing(NameWords.Code(check.Host), NameWords.Picked(check.Picked, check.Host), check.Code, "Yes, pair", () => viewer.AnswerCode(true), "No", () => viewer.AnswerCode(false)), from: 0);
        else if (host.State.Request is { } request)
            cards.Show(request, () => Pairing($"Let {request.Device} open this PC?", "Only if it shows the same code.", request.Code, "Allow", async () => await host.Allow(), "Don’t allow", host.Decline), from: 0);
        else if (model.Account is { } account && AccountCards.Key(account, isSigningIn, isRecovering, codeCanWait || model.Notices?.Card != null) is { } key)
            cards.Show((account, key), () => AccountCards.Make(account, key, this, recover: on => { isRecovering = on; account.ProblemSeen(); Layout(); }, close: () => { isSigningIn = false; account.LeaveSignIn(); account.ProblemSeen(); Layout(); }, later: () => { codeCanWait = true; account.ProblemSeen(); Layout(); }), from: 0,
                // From one page to the next, what is behind must not shine through.
                isStill: cards.Children.FirstOrDefault() is StepPage);
        else if (model.Notices is { Card: { } after } notices) cards.Show(after, () => AccountCards.Clicked(after, notices.EndClick), from: 0);
        // Last of all, and never over an open computer.
        else if (Report is { IsAsking: true } report && !home.IsBusy) cards.Show(report, () => ReportCard.Make(report), from: 0);
        else
        {
            // While the last one goes away, the keyboard may go back to what was behind it.
            Ui.InFront = null;
            cards.Show(null, () => null);
        }
        Ui.InFront = cards.Children.Count > 0 ? cards : null;
        // Otherwise the open computer would get the answer.
        if (viewer.Session is { } open) open.IsAsked = Ui.InFront != null;
        // A menu belongs to what is behind, and so do Controls and the tips.
        if (Ui.InFront != null) home.CloseControls(); else home.OfferTips();
        if (Ui.InFront != null && behind is { IsCovered: false } && root.XamlRoot is { } shown)
            foreach (var popup in VisualTreeHelper.GetOpenPopupsForXamlRoot(shown)) popup.IsOpen = false;
        if (behind != null) behind.IsCovered = Ui.InFront != null;
        OfferReports();
        var page = cards.Children.FirstOrDefault() as StepPage;
        page?.Refresh();
        var part = page is { IsLoaded: true } ? page.Drag : null;
        if (part == pageDrag) return;
        pageDrag = part;
        if (!IsFull) Drag();
    }

    /// Whether nothing else is going on.
    bool MayAskForReports => Report is { IsDue: true } && Front.Is && Page == Page.Home && Ui.InFront == null && model is { First: null, IsBusy: false } && home is { IsBusy: false };

    /// Whoever just came back wants something else first, and the way out of a computer has to be over. It comes only once, so somebody has to see it.
    void OfferReports()
    {
        if (!MayAskForReports) { asks.Stop(); return; }
        if (asks.IsRunning) return;
        asks.Interval = TimeSpan.FromMilliseconds(Math.Max(1000, 10_000 - (Environment.TickCount64 - cameBack)));
        asks.Start();
    }

    void AskForReports()
    {
        var isInMiddle = NameField.IsOpen || root.XamlRoot is not { } shown || VisualTreeHelper.GetOpenPopupsForXamlRoot(shown).Count > 0;
        if (MayAskForReports && !isInMiddle) Report!.Ask(); else OfferReports();
    }

    /// From light to dark and back in one click.
    static Button ThemeSwitch(AppModel model)
    {
        var name = Theme.IsDark ? "Switch to light theme" : "Switch to dark theme";
        var button = Ui.Quiet("", () => model.SetAppearance(Theme.IsDark ? "light" : "dark")).Named(name);
        (button.Content, button.Width, button.Padding) = (new FontIcon { Glyph = Theme.IsDark ? "\uE706" : "\uE708", FontSize = 15 }, 38, new Thickness(0));
        ToolTipService.SetToolTip(button, Theme.IsDark ? "Light theme" : "Dark theme");
        return button;
    }

    Button HelpButton()
    {
        var button = Ui.Quiet("", () => Go(Page.Help));
        // 8 wide, with a ring of 2 around it.
        dot = new() { Width = 12, Height = 12, Fill = Theme.Accent, Stroke = Theme.Base, StrokeThickness = 2, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 1, 5, 0), Opacity = hasDot ? 1 : 0, IsHitTestVisible = false };
        // The question mark in a circle.
        var icon = new Grid { Width = 38, Height = 30, Children = { new FontIcon { Glyph = "\uE9CE", FontSize = 18 }, dot } };
        (button.Content, button.Width, button.Padding) = (icon, 38, new Thickness(0));
        ToolTipService.SetToolTip(button, "Help");
        helps = button.Named(hasDot ? Waits : "Help");
        return button;
    }

    void ShowDot()
    {
        var isThere = Versions?.HasNewer == true;
        if (hasDot == isThere) return;
        helps?.Named(isThere ? Waits : "Help");
        hasDot = isThere;
        if (dot != null) Motion.To(dot, "Opacity", isThere ? 1 : 0, Motion.Quick);
    }

    public void ShowHelp() { ComeForward(); Go(Page.Help); }

    /// Without room for all of them, light or dark leaves the bar first. Settings has it too.
    void FitBar()
    {
        if (theme?.Parent is not StackPanel row || root.ActualWidth == 0) return;
        var needed = theme.Width;
        foreach (var other in row.Children)
        {
            if (other == theme || other.Visibility == Visibility.Collapsed) continue;
            other.Measure(new(double.PositiveInfinity, double.PositiveInfinity));
            needed += other.DesiredSize.Width + row.Spacing;
        }
        theme.Visibility = needed + 24 <= root.ActualWidth - CaptionWidth ? Visibility.Visible : Visibility.Collapsed;
    }

    static Grid Pairing(string title, string note, string code, string yes, Action accept, string no, Action refuse)
    {
        var digits = Ui.Code(code);
        // All of it, because the first key goes to a button.
        digits.Loaded += (_, _) => Ui.Say(digits, $"{title} {note} {string.Join(' ', code.ToCharArray())}");
        return Ui.TallCard(title, note, digits, Ui.Primary(yes, accept), Ui.Link(no, refuse).On(VirtualKey.Escape));
    }

    /// Brings it up from wherever it is.
    /// Windows shows a new window white until its first picture is there. So it stays out of sight until then, a second and a half at most.
    void ShowOnceDrawn()
    {
        Native.Cloak(Handle, true);
        var (frames, isDone) = (0, false);
        var timer = DispatcherQueue.CreateTimer();
        void After(double seconds) { timer.Stop(); (timer.Interval, timer.IsRepeating) = (TimeSpan.FromSeconds(seconds), false); timer.Start(); }
        // Drawn isn't shown yet: what Windows puts on the screen comes up to a fifth of a second later.
        void Count(object? sender, object e)
        {
            if (++frames < 4) return;
            Microsoft.UI.Xaml.Media.CompositionTarget.Rendering -= Count;
            After(0.25);
        }
        void Done()
        {
            if (isDone) return;
            isDone = true;
            Microsoft.UI.Xaml.Media.CompositionTarget.Rendering -= Count;
            Native.Cloak(Handle, false);
        }
        root.Loaded += (_, _) => { if (!isDone) Microsoft.UI.Xaml.Media.CompositionTarget.Rendering += Count; };
        timer.Tick += (_, _) => Done();
        // When Windows starts Tiptop, that is only once somebody opens the window.
        VisibilityChanged += (_, e) => { if (e.Visible && !isDone && frames == 0) After(1.5); };
    }

    public void ComeForward()
    {
        AppWindow.Show();
        if (AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } presenter) presenter.Restore();
        Activate();
        Native.SetForegroundWindow(Handle);
    }

    /// The part of the screen that moves the window. Null: the bar of the window itself.
    public void DragBy(UIElement? part) { if (drag == part) return; drag = part; if (!IsFull) Drag(); }
    void Drag() => SetTitleBar(pageDrag ?? drag ?? handle);

    public void ToggleFullScreen()
    {
        var goesFull = !IsFull;
        // A title bar of our own leaves a bright line along the top of a full screen.
        ExtendsContentIntoTitleBar = !goesFull;
        if (!goesFull)
        {
            AppWindow.TitleBar.PreferredHeightOption = CaptionHeight;
            Drag();
            Colour();
        }
        AppWindow.SetPresenter(goesFull ? AppWindowPresenterKind.FullScreen : AppWindowPresenterKind.Overlapped);
    }

    public void LeaveFullScreen() { if (IsFull) ToggleFullScreen(); }
}
