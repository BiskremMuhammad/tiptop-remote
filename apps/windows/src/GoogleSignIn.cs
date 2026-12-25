using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Tiptop;

/// Google, in the person's own browser, which sends its answer to this PC only. Google doesn't let programs show its page themselves.
/// `client` is an OAuth client of the type "Desktop app". Google wants its `secret` too, and says that it isn't one in a program.
sealed class GoogleSignIn(string client, string secret, Action<Uri> open)
{
    public Uri Page = new("https://accounts.google.com/o/oauth2/v2/auth"), Exchange = new("https://oauth2.googleapis.com/token");
    public TimeSpan Patience = TimeSpan.FromMinutes(10);

    /// An ID token made for this `nonce`. Throws `OperationCanceledException` when the person changed their mind, and `TimeoutException`
    /// when they took too long.
    public async Task<string> Ask(string nonce, CancellationToken stop)
    {
        using var over = CancellationTokenSource.CreateLinkedTokenSource(stop);
        over.CancelAfter(Patience);
        try { return await Ask(nonce, stop, over); }
        catch (OperationCanceledException) when (over.IsCancellationRequested && !stop.IsCancellationRequested) { throw new TimeoutException(); }
    }

    async Task<string> Ask(string nonce, CancellationToken stop, CancellationTokenSource over)
    {
        using var listener = new Loopback();
        var back = $"http://127.0.0.1:{listener.Port}/";
        stop.ThrowIfCancellationRequested();
        string verifier = Random(32), state = Random(16);
        open(new($"{Page}?{Form(new()
        {
            ["client_id"] = client, ["redirect_uri"] = back, ["response_type"] = "code", ["scope"] = "openid email", ["nonce"] = nonce, ["state"] = state,
            ["code_challenge"] = Url64(SHA256.HashData(Encoding.ASCII.GetBytes(verifier))), ["code_challenge_method"] = "S256", ["prompt"] = "select_account",
        })}"));
        var said = await listener.Answer(state, over.Token);
        if (said.GetValueOrDefault("code") is not { } code)
            throw said.GetValueOrDefault("error") == "access_denied" ? new OperationCanceledException() : new InvalidDataException("Google said no");

        using var http = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false }) { MaxResponseContentBufferSize = 1 << 20, Timeout = TimeSpan.FromSeconds(30) };
        using var form = new FormUrlEncodedContent(new Dictionary<string, string>
        {
            ["client_id"] = client, ["client_secret"] = secret, ["code"] = code, ["code_verifier"] = verifier, ["grant_type"] = "authorization_code", ["redirect_uri"] = back,
        });
        using var reply = await http.PostAsync(Exchange, form, over.Token);
        reply.EnsureSuccessStatusCode();
        using var json = JsonDocument.Parse(await reply.Content.ReadAsStringAsync(over.Token));
        return json.RootElement.GetProperty("id_token").GetString() ?? throw new InvalidDataException("no token");
    }

    static string Form(Dictionary<string, string> fields) => string.Join('&', fields.Select(field => $"{field.Key}={Uri.EscapeDataString(field.Value)}"));
    static string Random(int count) => Url64(RandomNumberGenerator.GetBytes(count));
    static string Url64(byte[] bytes) => Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
}
