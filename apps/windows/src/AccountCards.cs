using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Tiptop.Engine;
using Windows.System;

namespace Tiptop;

/// Everything about the account that needs an answer now, one card at a time, over whatever is on screen.
static class AccountCards
{
    enum Kind { SignIn, Waiting, Code, Recover, RecoveryCode, Unsaved, Request }
    /// What the card shows. The same key keeps the card, with what was typed in it.
    sealed record Shown(Kind Kind, string Text, string? Problem, string? Code);

    public static object? Key(AccountModel account, bool isSigningIn, bool isRecovering, bool codeCanWait)
    {
        var (state, problem) = (account.State, Words.For(account.State.Problem));
        if (state.RecoveryCode is { } groups) return new Shown(Kind.RecoveryCode, string.Join('-', groups), null, null);
        if (state.Request is { } request) return new Shown(Kind.Request, $"{request.Id}\n{request.Platform}\n{request.Name}", problem, request.Code);
        if (state.Phase is AccountPhase.Waiting waiting)
            return isRecovering ? new Shown(Kind.Recover, "", problem, null) : waiting.Code != null ? new Shown(Kind.Code, "", null, waiting.Code) : new Shown(Kind.Waiting, "", problem, null);
        if (isSigningIn && !account.IsActive) return new Shown(Kind.SignIn, account.IsInBrowser ? "browser" : state.Phase is AccountPhase.Working ? "working" : "", problem, null);
        if (account.IsActive && state.IsRecoveryCodeUnsaved && !codeCanWait) return new Shown(Kind.Unsaved, "", problem, null);
        return null;
    }

    public static UIElement? Make(AccountModel account, object key, Action<bool> recover, Action close, Action later, Action comeForward)
    {
        var shown = (Shown)key;
        var problem = Ui.Problem(shown.Problem);
        return shown.Kind switch
        {
            Kind.SignIn when shown.Text == "browser" => Ui.Card("Finish in your browser", "Google asks you there. Then this goes on by itself.",
                Ui.Busy().With(new Thickness(0, 13, 0, 13)), Ui.Link("Cancel", account.LeaveBrowser).On(VirtualKey.Escape)),
            Kind.SignIn => Ui.Card("Sign in", "Use the same account on all your devices. They find each other by themselves.", problem,
                shown.Text == "working" ? Ui.Busy().With(new Thickness(0, 13, 0, 13)) : Ways(account, comeForward), Ui.Link("Not now", close).On(VirtualKey.Escape)),
            Kind.Code => Code(account, shown.Code!),
            Kind.Waiting => Waiting(account, "One more step", "Open Tiptop on a device you already use. It will ask if this PC is yours.", problem, () => recover(true)),
            Kind.Recover => Recover(account, problem, () => recover(false)),
            Kind.RecoveryCode => Saved(account, shown.Text),
            // Nobody saved the code that works now, and it can't be shown again.
            Kind.Unsaved => Ui.Card("Get a recovery code", "If you ever lose all your devices, this is the only way back in. You haven’t saved one yet.", problem,
                Go("Show my code", account.NewRecoveryCode), Ui.Link("Later", later).On(VirtualKey.Escape)),
            _ => Request(account, shown, problem),
        };
    }

    static StackPanel Ways(AccountModel account, Action comeForward)
    {
        var ways = new StackPanel { Spacing = 10, Margin = new Thickness(0, 6, 0, 0) };
        if (account.HasGoogle) ways.Children.Add(Ui.Primary("Continue with Google", async () => await account.SignInWithGoogle(comeForward)));
        if (account.HasTestSignIn) ways.Children.Add(Ui.Primary("Continue with a test account", async () => await account.SignInForTesting()));
        if (ways.Children.Count == 0) ways.Children.Add(Ui.Text("This copy of Tiptop wasn’t built with a way to sign in.", 13, Theme.Accent));
        return ways;
    }

    static Grid Waiting(AccountModel account, string title, string note, UIElement? problem, Action? recover) => Ui.Card(title, note, problem,
        Ui.Busy().With(new Thickness(0, 10, 0, 10)), recover == null ? null : Ui.Link("I don’t have my other devices", recover), Ui.Link("Cancel", account.Cancel).On(VirtualKey.Escape));

    /// This PC is new on the account.
    static Grid Code(AccountModel account, string code)
    {
        var both = new Grid();
        void Show(UIElement card) { both.Children.Clear(); both.Children.Add(card); }
        void Ask() => Show(Ui.Card("Does your other device show this code?", "", Ui.Problem(Words.For(account.State.Problem)), Ui.Code(code),
            Go("Yes, they match", async () =>
            {
                if (await account.CodesMatch()) Show(Waiting(account, "Now approve it there", "This screen goes on by itself.", null, null)); else Ask();
            }),
            Ui.Link("No, cancel", account.Cancel).On(VirtualKey.Escape)));
        Ask();
        return both;
    }

    /// Every other device is lost.
    static Grid Recover(AccountModel account, UIElement? problem, Action back)
    {
        var box = new TextBox
        {
            PlaceholderText = "XXXXX-XXXXX-XXXXX-XXXXX-XXXXX", FontFamily = new FontFamily("Cascadia Mono, Consolas"), FontSize = 14, TextAlignment = TextAlignment.Center,
            IsSpellCheckEnabled = false, IsTextPredictionEnabled = false, CharacterCasing = CharacterCasing.Upper, Height = 44, Padding = new Thickness(12, 12, 12, 0),
            BorderThickness = new Thickness(0), CornerRadius = new CornerRadius(14), HorizontalAlignment = HorizontalAlignment.Stretch,
        }.Named("Recovery code");
        foreach (var name in (string[])["TextControlBackground", "TextControlBackgroundPointerOver", "TextControlBackgroundFocused"]) box.Resources[name] = Theme.Fill;
        foreach (var name in (string[])["TextControlForeground", "TextControlForegroundPointerOver", "TextControlForegroundFocused"]) box.Resources[name] = Theme.Text;
        foreach (var name in (string[])["TextControlPlaceholderForeground", "TextControlPlaceholderForegroundPointerOver", "TextControlPlaceholderForegroundFocused"]) box.Resources[name] = Theme.Soft;
        box.Resources["TextControlBorderThemeThicknessFocused"] = new Thickness(0);
        Button? go = null;
        go = Ui.Primary("Continue", async () =>
        {
            go!.IsEnabled = false;
            await account.Recover(box.Text);
            go.IsEnabled = EngineTools.IsRecoveryCode(box.Text);
        }).On(VirtualKey.Enter);
        go.IsEnabled = false;
        box.TextChanged += (_, _) => go.IsEnabled = EngineTools.IsRecoveryCode(box.Text);
        box.Loaded += (_, _) => box.Focus(FocusState.Programmatic);
        return Ui.Card("Enter your recovery code", "This PC becomes your only device. The others are removed, and you get a new code.", problem, box, go, Ui.Link("Back", back).On(VirtualKey.Escape));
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

    /// Another device is new, and this one can let it in.
    static Grid Request(AccountModel account, Shown shown, UIElement? problem)
    {
        var parts = shown.Text.Split('\n');
        if (shown.Code is { } code)
            return Ui.Card($"Does {(parts[2] == "" ? "it" : parts[2])} show this code?", "Approve only if both codes are the same.", problem, Ui.Code(code), Go("Approve", account.Approve), Ui.Link("No, they’re different", account.Decline));
        var kind = parts[1] switch { "ios" => "an iPhone", "android" => "an Android device", "windows" => "a Windows PC", "linux" => "a Linux PC", "mac" => "a Mac", _ => "a device" };
        return Ui.Card($"Are you adding {kind}?", "Someone signed in to your account there. If it isn’t you, say no.", problem, Go("Yes, it’s me", () => account.Look(parts[0])), Ui.Link("No, it’s not me", account.Decline));
    }
}
