using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Tiptop.Engine;
using Windows.System;

namespace Tiptop;

/// Everything about the account that needs an answer now, one thing at a time, over whatever is on screen. Adding a device has pages of its own.
static class AccountCards
{
    enum Kind { SignIn, Waiting, Code, Unsure, Ended, Recover, RecoveryCode, Unsaved, Request, StartOwn, OwnBrowser, OwnUnsure }
    /// What it shows. The same key keeps it, with what was typed in it. `CanOwn`: with the link to start an own account.
    sealed record Shown(Kind Kind, string Text, string? Problem, string? Code, bool CanOwn = false);

    public static object? Key(AccountModel account, bool isSigningIn, bool isRecovering, bool codeCanWait)
    {
        var (state, problem) = (account.State, Words.For(account.State.Problem));
        if (state.RecoveryCode is { } groups) return new Shown(Kind.RecoveryCode, string.Join('-', groups), null, null);
        if (state.Request is { } request) return new Shown(Kind.Request, $"{request.Id}\n{request.Platform}\n{request.Name}", problem, request.Code);
        // No other device can say yes, so asking again would only end here once more.
        var needsCode = state is { RequestEnded: true, MayBeListed: false, EndReason: AccountProblem.NeedsRecoveryCode };
        // Before the six digits: they never come up over this page.
        // With new keys this PC is signed out, and the page stays.
        if (!account.IsActive && account.Own.IsOpen) return account.Own.Step(state.MayBeListed) switch
        {
            OwnStep.Working when account.InBrowserWith is { } way => new Shown(Kind.OwnBrowser, way, null, null),
            OwnStep.Unsure => new Shown(Kind.OwnUnsure, "", null, null),
            var step => new Shown(Kind.StartOwn, step == OwnStep.Over ? "over" : "", account.Own.Words(account.WayName, account.SignInProblem, account.HasLeft), null),
        };
        if (state.Phase is AccountPhase.Waiting waiting)
            return isRecovering || needsCode && waiting.Code == null ? new Shown(Kind.Recover, !account.IsRecovering ? "" : state.IsOwnerAsked ? "asking" : "working", problem, needsCode ? "only" : null, account.CanStartOwn)
                : waiting.Code != null ? new Shown(Kind.Code, "", problem, waiting.Code)
                // It says "Not added" only once the engine knows that this PC isn't on the list.
                : new Shown(state.MayBeListed ? Kind.Unsure : state.RequestEnded ? Kind.Ended : Kind.Waiting, "", problem, null, !state.MayBeListed && account.CanStartOwn);
        if (isSigningIn && !account.IsActive) return new Shown(Kind.SignIn, account.InBrowserWith is { } who ? who : account.IsWorking ? "working" : "", account.SignInProblem, null);
        if (account.IsActive && state.IsRecoveryCodeUnsaved && !codeCanWait) return new Shown(Kind.Unsaved, "", problem, null);
        return null;
    }

    public static UIElement? Make(AccountModel account, object key, MainWindow window, Action<bool> recover, Action close, Action later)
    {
        var shown = (Shown)key;
        var problem = Ui.Problem(shown.Problem);
        // Its page first, so that nothing else shows in between.
        Action? own = shown.CanOwn ? () => { account.OpenOwn(); recover(false); } : null;
        return shown.Kind switch
        {
            Kind.SignIn when shown.Text is "Apple" or "Google" => Ui.Card("Finish in your browser", $"{shown.Text} asks you there. Then this goes on by itself.",
                Ui.Busy().With(new Thickness(0, 13, 0, 13)), Ui.Link("Cancel", account.LeaveBrowser).On(VirtualKey.Escape)),
            Kind.SignIn => Ui.Card("Sign in", "Use the same account on all your devices. They find each other by themselves.", problem,
                shown.Text == "working" ? Ui.Busy().With(new Thickness(0, 13, 0, 13)) : Ways(account, window.ComeForward), Ui.Link("Not now", close).On(VirtualKey.Escape)),
            Kind.Waiting => Waiting(account, window, shown.Problem, () => recover(true), own),
            Kind.Code => Code(account, window, shown.Code!, shown.Problem),
            Kind.Unsure => Unsure(account, window, shown.Problem),
            Kind.Ended => Ended(account, window, shown.Problem, () => recover(true), own),
            Kind.Recover => Recover(account, window, shown.Problem, shown.Text, shown.Code == "only" ? null : () => recover(false), own),
            Kind.StartOwn => StartOwn(account, window, shown.Problem, shown.Text == "over"),
            Kind.OwnBrowser => OwnBrowser(account, window, shown.Text),
            Kind.OwnUnsure => OwnUnsure(account, window),
            Kind.RecoveryCode => Saved(account, shown.Text),
            // Nobody saved the code that works now, and it can't be shown again.
            Kind.Unsaved => Ui.Card("Get a recovery code", "If you ever lose all your devices, this is the only way back in. You haven’t saved one yet.", problem,
                Go("Show my code", account.NewRecoveryCode), Ui.Link("Later", later).On(VirtualKey.Escape)),
            _ => Request(account, window, shown),
        };
    }

    public static StackPanel Ways(AccountModel account, Action comeForward)
    {
        var ways = new StackPanel { Spacing = 10, Margin = new Thickness(0, 6, 0, 0) };
        if (account.HasApple) ways.Children.Add(Ui.Apple(async () => await account.SignInWithApple(comeForward)));
        if (account.HasGoogle) ways.Children.Add(Ui.Google(async () => await account.SignInWithGoogle(comeForward)));
        if (account.HasTestSignIn) ways.Children.Add(Ui.Primary("Continue with a test account", async () => await account.SignInForTesting()));
        if (ways.Children.Count == 0) ways.Children.Add(Ui.Text("This copy of Tiptop wasn’t built with a way to sign in.", 13, Theme.Accent));
        return ways;
    }

    // MARK: This PC is new on the account

    static TextBlock? Trouble(string? problem) => problem == null ? null : Ui.Note(problem, isProblem: true);
    static string Spoken(params string?[] parts) => string.Join(' ', parts.OfType<string>().Select(part => part[^1] is '.' or '?' ? part : part + "."));
    static string Digits(string code) => string.Join(' ', code.ToCharArray());
    static Button Lost(Action recover) => Ui.Link("I don’t have my other devices", recover).With(new Thickness(0, 8, 0, 0));
    /// Always the last one on its page.
    static Button? Own(Action? start) => start == null ? null : Ui.Link("Not your account? Start your own", start).With(new Thickness(0, 8, 0, 0));
    static void Turn(bool on, params Button?[] buttons) { foreach (var button in buttons) if (button != null) button.IsEnabled = on; }

    static StepPage Waiting(AccountModel account, MainWindow window, string? problem, Action recover, Action? start)
    {
        const string words = "Open Tiptop on your other device", note = "It asks if this is you.";
        var (title, lost, own) = (Ui.Title(words), Lost(recover), Own(start));
        return new(window, Spoken(words, note, problem), title, Ui.Column(0, Ui.Busy().With(new Thickness(0, 0, 0, 12), HorizontalAlignment.Center), title, Ui.Note(note), Trouble(problem), lost, own), account.Cancel,
            () => Turn(!account.IsAnswering, lost, own));
    }

    /// The code stays in sight until somebody has said yes or no. Enter says neither.
    static StepPage Code(AccountModel account, MainWindow window, string code, string? problem)
    {
        const string compare = "Same code there?", agreed = "Now say yes there";
        var title = Ui.Title(account.State.HasAgreed ? agreed : compare);
        var (yes, busy) = (Ui.Primary("Yes, same code", async () => await account.CodesMatch()), Ui.Busy().With(across: HorizontalAlignment.Center, down: VerticalAlignment.Center));
        var no = Ui.Link("No", account.Refuse).With(new Thickness(0, 8, 0, 0));
        return new(window, Spoken(title.Text, problem, Digits(code)), title, Ui.Column(0, title, Trouble(problem), Ui.Code(code).With(new Thickness(0, 20, 0, 8)),
            new Grid { Height = 44, Margin = new Thickness(0, 8, 0, 0), Children = { yes, busy } }, no), account.Cancel, () =>
        {
            var hasAgreed = account.State.HasAgreed;
            (yes.Visibility, busy.Visibility) = hasAgreed ? (Visibility.Collapsed, Visibility.Visible) : (Visibility.Visible, Visibility.Collapsed);
            (yes.IsEnabled, no.IsEnabled) = (!account.IsAnswering, !account.IsAnswering);
            var now = hasAgreed ? agreed : compare;
            if (title.Text == now) return;
            title.Text = now;
            if (title.IsLoaded) Ui.Say(title, now);
        });
    }

    /// After a no from here, until it is known that this PC is off the list. Mostly that takes no time.
    static StepPage Unsure(AccountModel account, MainWindow window, string? problem)
    {
        const string words = "Not finished yet", note = "This PC may still be on your account. Taking it off.";
        var (title, again) = (Ui.Title(words), Ui.Link("Ask again", async () => await account.AskAgain()).With(new Thickness(0, 16, 0, 0)));
        var all = Ui.Column(0, Ui.Busy().With(new Thickness(0, 0, 0, 12), HorizontalAlignment.Center), title, Ui.Note(note), Trouble(problem), again);
        return new(window, "", title, Ui.Column(0, Ui.Later(all, title, Spoken(words, note, problem), again)), account.Cancel, () => again.IsEnabled = !account.IsAnswering);
    }

    static StepPage Ended(AccountModel account, MainWindow window, string? problem, Action recover, Action? start)
    {
        const string words = "Not added", note = "You’re still signed in.";
        var (title, own) = (Ui.Title(words), Own(start));
        var (again, lost) = (Ui.Primary("Ask again", async () => await account.AskAgain()).With(new Thickness(0, 16, 0, 0)), Lost(recover));
        return new(window, Spoken(words, note, problem), title, Ui.Column(0, title, Ui.Note(note), Trouble(problem), again, lost, own), account.Cancel,
            () => Turn(!account.IsAnswering, again, lost, own));
    }

    /// Every other device is lost. What went wrong stays with what was typed until they try again or leave.
    /// `back`: null when there is no other way, because no other device can say yes.
    static StepPage Recover(AccountModel account, MainWindow window, string? problem, string work, Action? back, Action? start)
    {
        const string note = "This PC becomes your only device. The others are removed, and you get a new code.";
        var words = back == null ? "Use your recovery code" : "Enter your recovery code";
        var (title, isWorking) = (Ui.Title(words), work != "");
        var box = Ui.Field("Recovery code", "XXXXX-XXXXX-XXXXX-XXXXX-XXXXX", 14, 44);
        (box.FontFamily, box.TextAlignment, box.CharacterCasing, box.Width, box.Margin) = (new FontFamily("Cascadia Mono, Consolas"), TextAlignment.Center, CharacterCasing.Upper, 360, new Thickness(0, 24, 0, 16));
        (box.Text, box.IsReadOnly) = (account.TypedCode, isWorking);
        box.Resources["TextControlBorderThemeThicknessFocused"] = new Thickness(1.5);
        box.Resources["TextControlBorderBrushFocused"] = Theme.Accent;
        // Their own question has its own way out.
        var leave = back == null ? null : isWorking ? Ui.Link("Cancel", account.Cancel) : Ui.Link("Back", () => { account.TypedCode = ""; back(); });
        if (leave != null) leave.On(VirtualKey.Escape).With(new Thickness(0, 8, 0, 0)).IsEnabled = work != "asking";
        // Somebody new took the wrong turn: they are asked for a code that they never had.
        var own = Own(start);
        Turn(!isWorking, own);
        var go = Ui.Primary("Continue", async () => await account.Recover(box.Text)).On(VirtualKey.Enter);
        void Look() => go.IsEnabled = !isWorking && EngineTools.IsRecoveryCode(box.Text);
        Look();
        box.TextChanged += (_, _) => { account.TypedCode = box.Text; Look(); };
        box.Loaded += (_, _) => { box.Focus(FocusState.Programmatic); box.Select(box.Text.Length, 0); };
        FrameworkElement next = isWorking ? new Grid { Height = 44, Children = { Ui.Busy().With(across: HorizontalAlignment.Center, down: VerticalAlignment.Center) } } : go;
        return new(window, isWorking ? "" : Spoken(words, note, problem), title, Ui.Column(0, title, Ui.Note(note), Trouble(problem), box, next, leave, own), back == null && work != "asking" ? account.Cancel : null);
    }

    // MARK: The account that it waits at isn't theirs

    /// Only the way they signed in with is offered: another one wouldn't free this sign-in. `isOver`: it can't go on, and the words say why.
    static StepPage StartOwn(AccountModel account, MainWindow window, string? problem, bool isOver)
    {
        const string words = "Start your own";
        var (title, back) = (Ui.Title(words), Ui.Link("Back", account.LeaveOwn).On(VirtualKey.Escape).With(new Thickness(0, 8, 0, 0)));
        if (isOver) return new(window, Spoken(words, problem), title, Ui.Column(0, title, Trouble(problem), back));
        var note = StartingOwn.Note(account.WayName);
        async void Go() => await account.StartOwn(window.ComeForward);
        var way = account.SignedInWith switch { "apple" => Ui.Apple(Go), "google" => Ui.Google(Go), _ => Ui.Primary("Continue with a test account", Go) };
        var busy = Ui.Busy().With(across: HorizontalAlignment.Center, down: VerticalAlignment.Center);
        var (wasWorking, times) = (false, 0);
        void Swap(bool isSlow) => (way.Visibility, busy.Visibility) = isSlow ? (Visibility.Collapsed, Visibility.Visible) : (Visibility.Visible, Visibility.Collapsed);
        async void Wait()
        {
            var mine = ++times;
            await Task.Delay(1000);
            if (wasWorking && mine == times) Swap(true);
        }
        Swap(false);
        return new(window, Spoken(words, note, problem), title, Ui.Column(0, title, Ui.Note(note), Trouble(problem),
            new Grid { Height = 44, Margin = new Thickness(0, 16, 0, 0), Children = { way, busy } }, back), refresh: () =>
        {
            var isWorking = !account.Own.CanLeave;
            (way.IsEnabled, back.IsEnabled) = (!isWorking, !isWorking);
            if (isWorking == wasWorking) return;
            wasWorking = isWorking;
            Swap(false);
            if (isWorking) Wait();
        });
    }

    /// The words of every sign-in, on this page: what is behind it belongs to the other account.
    static StepPage OwnBrowser(AccountModel account, MainWindow window, string way)
    {
        const string words = "Finish in your browser";
        var (title, note) = (Ui.Title(words), $"{way} asks you there. Then this goes on by itself.");
        return new(window, Spoken(words, note), title, Ui.Column(0, title, Ui.Note(note),
            new Grid { Height = 44, Margin = new Thickness(0, 16, 0, 0), Children = { Ui.Busy().With(across: HorizontalAlignment.Center, down: VerticalAlignment.Center) } },
            Ui.Link("Cancel", account.LeaveBrowser).On(VirtualKey.Escape).With(new Thickness(0, 8, 0, 0))));
    }

    /// Somebody there had said yes, and it isn't certain yet that this PC is off that list again. The engine goes on trying.
    static StepPage OwnUnsure(AccountModel account, MainWindow window)
    {
        const string words = "Not finished yet", note = "This PC may still be on that account. Taking it off.";
        var (title, back) = (Ui.Title(words), Ui.Link("Back", account.LeaveOwn).On(VirtualKey.Escape).With(new Thickness(0, 16, 0, 0)));
        var all = Ui.Column(0, Ui.Busy().With(new Thickness(0, 0, 0, 12), HorizontalAlignment.Center), title, Ui.Note(note), back);
        return new(window, "", title, Ui.Column(0, Ui.Later(all, title, Spoken(words, note), back)));
    }

    // MARK: Cards

    /// Somebody clicked the notification, and there is no request to show.
    public static Grid Clicked(AfterClick card, Action close)
    {
        var (title, note) = card switch
        {
            AfterClick.Nothing => ("Nothing needs you now", "It was answered on another device, or it ran out."),
            AfterClick.Offline => ("You’re offline", "If something still needs you, it shows here when you’re back online."),
            _ => ("One moment", ""),
        };
        var made = card == AfterClick.Moment ? Ui.Card(title, note, Ui.Busy().With(new Thickness(0, 13, 0, 13)), Ui.Link("Cancel", close).On(VirtualKey.Escape))
            : Ui.Card(title, note, Ui.Primary("OK", close).On(VirtualKey.Enter));
        made.Loaded += (_, _) => Ui.Say(made, Spoken(title, note == "" ? null : note));
        return made;
    }

    static Grid Saved(AccountModel account, string code)
    {
        var groups = code.Split('-');
        var text = Ui.Text($"{string.Join("  ", groups.Take(3))}\n{string.Join("  ", groups.Skip(3))}", 21, null, FontWeights.SemiBold);
        // Not selectable: only the button below marks it as secret when it copies.
        (text.FontFamily, text.LineHeight) = (new FontFamily("Cascadia Mono, Consolas"), 32);
        text.Named("Recovery code " + string.Join(' ', code.Replace("-", "").ToCharArray()));
        Button? copy = null;
        copy = Ui.Link("Copy", () => { if (ClipboardText.Write(code, isSecret: true)) copy!.Content = "Copied"; });
        return Ui.Card("Save your recovery code", "If you ever lose all your devices, this is the only way back in. Keep it somewhere other than this PC.",
            text.With(new Thickness(0, 6, 0, 10)), Ui.Primary("I saved it", account.CodeSaved), copy);
    }

    /// Can't be pressed again while it works.
    static Button Go(string text, Func<Task> work)
    {
        Button? own = null;
        return own = Ui.Primary(text, async () => { own!.IsEnabled = false; await work(); own.IsEnabled = true; });
    }

    /// Another device is new, and this one can let it in. Its name stands only in the second question: before that, nothing has proved it.
    /// Neither Enter nor Esc answers, and Windows Hello asks after "Yes, add it".
    static StepPage Request(AccountModel account, MainWindow window, Shown shown)
    {
        var parts = shown.Text.Split('\n');
        var kind = parts[1] switch { "ios" => "iPhone", "android" => "Android device", "windows" => "Windows PC", "linux" => "Linux PC", "mac" => "Mac", _ => "device" };
        const string note = "Someone signed in to your account there.";
        var title = Ui.Title(shown.Code == null ? $"Is this new {kind} yours?" : NameWords.Code(parts[2] == "" ? "it" : parts[2]));
        // Also inside a name that is longer than the line.
        title.TextWrapping = TextWrapping.Wrap;
        var yes = shown.Code == null ? Ui.Primary("Yes, it’s mine", async () => await account.Look(parts[0])) : Ui.Primary("Yes, add it", async () => await account.Approve());
        var no = Ui.Link("No", () => account.Decline(parts[0])).With(new Thickness(0, 8, 0, 0));
        var page = shown.Code is { } code
            ? Ui.Column(0, title, Trouble(shown.Problem), Ui.Code(code).With(new Thickness(0, 20, 0, 8)), yes.With(new Thickness(0, 8, 0, 0)), no)
            : Ui.Column(0, title, Ui.Note(note), Trouble(shown.Problem), yes.With(new Thickness(0, 16, 0, 0)), no);
        // Once they said yes, the way out is Windows' own question. Afterwards the yes may be on its way already.
        return new(window, shown.Code == null ? Spoken(title.Text, note, shown.Problem) : Spoken(title.Text, shown.Problem, Digits(shown.Code)), title, page, refresh: () =>
            (yes.IsEnabled, no.IsEnabled) = (!account.IsAnswering && !account.State.IsAdding, !account.IsAnswering && !account.State.IsAdding));
    }
}
