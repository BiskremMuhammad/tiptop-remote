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
    enum Kind { SignIn, Waiting, Approve, Ended, Code, Recover, RecoveryCode, Unsaved, Request }
    /// What the card shows. The same key keeps the card, with what was typed in it.
    sealed record Shown(Kind Kind, string Text, string? Problem, string? Code);

    public static object? Key(AccountModel account, bool isSigningIn, bool isRecovering, bool codeCanWait)
    {
        var (state, problem) = (account.State, Words.For(account.State.Problem));
        if (state.RecoveryCode is { } groups) return new Shown(Kind.RecoveryCode, string.Join('-', groups), null, null);
        if (state.Request is { } request) return new Shown(Kind.Request, $"{request.Id}\n{request.Platform}\n{request.Name}", problem, request.Code);
        if (state.Phase is AccountPhase.Waiting waiting)
            return isRecovering ? new Shown(Kind.Recover, !account.IsRecovering ? "" : state.IsOwnerAsked ? "asking" : "working", problem, null) : state.RequestEnded ? new Shown(Kind.Ended, Words.For(state.EndReason) ?? "", null, null)
                : waiting.Code == null ? new Shown(Kind.Waiting, "", problem, null) : waiting.Code == account.MatchedCode ? new Shown(Kind.Approve, "", problem, null)
                : new Shown(Kind.Code, "", null, waiting.Code);
        if (isSigningIn && !account.IsActive) return new Shown(Kind.SignIn, account.InBrowserWith is { } who ? who : state.Phase is AccountPhase.Working ? "working" : "",
            account.IsLate ? Words.For(new AccountProblem.Expired()) : problem, null);
        if (account.IsActive && state.IsRecoveryCodeUnsaved && !codeCanWait) return new Shown(Kind.Unsaved, "", problem, null);
        return null;
    }

    public static UIElement? Make(AccountModel account, object key, Action<bool> recover, Action close, Action later, Action comeForward)
    {
        var shown = (Shown)key;
        var problem = Ui.Problem(shown.Problem);
        return shown.Kind switch
        {
            Kind.SignIn when shown.Text is "Apple" or "Google" => Ui.Card("Finish in your browser", $"{shown.Text} asks you there. Then this goes on by itself.",
                Ui.Busy().With(new Thickness(0, 13, 0, 13)), Ui.Link("Cancel", account.LeaveBrowser).On(VirtualKey.Escape)),
            Kind.SignIn => Ui.Card("Sign in", "Use the same account on all your devices. They find each other by themselves.", problem,
                shown.Text == "working" ? Ui.Busy().With(new Thickness(0, 13, 0, 13)) : Ways(account, comeForward), Ui.Link("Not now", close).On(VirtualKey.Escape)),
            Kind.Code => Code(account, shown.Code!, () => recover(true)),
            Kind.Approve => Waiting(account, "Now approve it there", "This screen goes on by itself.", problem, () => recover(true)),
            Kind.Waiting => Waiting(account, "One more step", "Open Tiptop on a device you already use. It will ask if this PC is yours.", problem, () => recover(true)),
            Kind.Ended => Ui.Card("Not added", $"{shown.Text} Your recovery code still works.".TrimStart(),
                Ui.Link("I don’t have my other devices", () => recover(true)), Ui.Link("Ask again", account.Cancel).On(VirtualKey.Escape)),
            Kind.Recover => Recover(account, problem, shown.Text, () => recover(false)),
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
        if (account.HasApple) ways.Children.Add(Ui.Apple(async () => await account.SignInWithApple(comeForward)));
        if (account.HasGoogle) ways.Children.Add(Ui.Google(async () => await account.SignInWithGoogle(comeForward)));
        if (account.HasTestSignIn) ways.Children.Add(Ui.Primary("Continue with a test account", async () => await account.SignInForTesting()));
        if (ways.Children.Count == 0) ways.Children.Add(Ui.Text("This copy of Tiptop wasn’t built with a way to sign in.", 13, Theme.Accent));
        return ways;
    }

    static Grid Waiting(AccountModel account, string title, string note, UIElement? problem, Action recover) => Ui.Card(title, note, problem,
        Ui.Busy().With(new Thickness(0, 10, 0, 10)), Ui.Link("I don’t have my other devices", recover), Ui.Link("Cancel", account.Cancel).On(VirtualKey.Escape));

    /// This PC is new on the account.
    static Grid Code(AccountModel account, string code, Action recover)
    {
        var both = new Grid();
        void Show(UIElement card) { both.Children.Clear(); both.Children.Add(card); }
        void Ask()
        {
            // Whoever has a lost device can say yes there as often as they like.
            var lost = Ui.Link("I don’t have my other devices", recover);
            Show(Ui.Card("Does your other device show this code?", "", Ui.Problem(Words.For(account.State.Problem)), Ui.Code(code),
                Go("Yes, they match", async () =>
                {
                    lost.IsEnabled = false;
                    // Then the next card takes this one's place.
                    if (!await account.CodesMatch(code)) Ask();
                }),
                lost, Ui.Link("No, cancel", account.Cancel).On(VirtualKey.Escape)));
        }
        Ask();
        return both;
    }

    /// Every other device is lost.
    static Grid Recover(AccountModel account, UIElement? problem, string work, Action back)
    {
        var isWorking = work != "";
        var box = Ui.Field("Recovery code", "XXXXX-XXXXX-XXXXX-XXXXX-XXXXX", 14, 44);
        (box.FontFamily, box.TextAlignment, box.CharacterCasing) = (new FontFamily("Cascadia Mono, Consolas"), TextAlignment.Center, CharacterCasing.Upper);
        (box.Text, box.IsReadOnly) = (account.TypedCode, isWorking);
        // Their own question has its own way out.
        var leave = isWorking ? Ui.Link("Cancel", account.Cancel) : Ui.Link("Back", () => { account.TypedCode = ""; back(); });
        leave.On(VirtualKey.Escape).IsEnabled = work != "asking";
        var go = Ui.Primary("Continue", async () => await account.Recover(box.Text)).On(VirtualKey.Enter);
        void Look() => go.IsEnabled = !isWorking && EngineTools.IsRecoveryCode(box.Text);
        Look();
        box.TextChanged += (_, _) => { account.TypedCode = box.Text; Look(); };
        box.Loaded += (_, _) => { box.Focus(FocusState.Programmatic); box.Select(box.Text.Length, 0); };
        return Ui.Card("Enter your recovery code", "This PC becomes your only device. The others are removed, and you get a new code.", problem, box,
            isWorking ? Ui.Busy().With(new Thickness(0, 13, 0, 13)) : go, leave);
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
