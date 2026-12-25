namespace Tiptop;

/// Apple, in the person's own browser. Apple answers only to our server, which sends the browser back to this PC with a pickup code.
/// The engine makes the page's address and does the rest: see "Signing in with Apple in a browser" in packages/protocol/ACCOUNT.md.
sealed class AppleSignIn(Action<Uri> open) : IDisposable
{
    /// As long as the server accepts an answer.
    public TimeSpan Patience = TimeSpan.FromMinutes(10);
    readonly Loopback listener = new();
    /// The page's address names it, so it is open before there is a page.
    public ushort Port => listener.Port;

    /// The end of the address that led back here, for the engine. It has no code when the person said no.
    /// Throws `OperationCanceledException` when they came back to the app without an answer, and `TimeoutException` when they took too long.
    public async Task<string> Ask(string page, string state, CancellationToken stop)
    {
        using var over = CancellationTokenSource.CreateLinkedTokenSource(stop);
        over.CancelAfter(Patience);
        stop.ThrowIfCancellationRequested();
        open(new(page));
        try
        {
            var said = await listener.Answer(state, over.Token);
            return "/?" + string.Join('&', said.Select(one => $"{one.Key}={Uri.EscapeDataString(one.Value)}"));
        }
        catch (OperationCanceledException) when (!stop.IsCancellationRequested) { throw new TimeoutException(); }
    }

    public void Dispose() => listener.Dispose();
}
