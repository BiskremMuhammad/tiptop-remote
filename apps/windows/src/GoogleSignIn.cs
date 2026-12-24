using System.Net;
using System.Net.Sockets;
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

    /// An ID token made for this `nonce`. Throws `OperationCanceledException` when the person changed their mind.
    public async Task<string> Ask(string nonce, CancellationToken stop)
    {
        using var over = CancellationTokenSource.CreateLinkedTokenSource(stop);
        over.CancelAfter(Patience);
        using var listener = new TcpListener(IPAddress.Loopback, 0) { ExclusiveAddressUse = true };
        listener.Start();
        var back = $"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}/";
        string verifier = Random(32), state = Random(16);
        open(new($"{Page}?{Form(new()
        {
            ["client_id"] = client, ["redirect_uri"] = back, ["response_type"] = "code", ["scope"] = "openid email", ["nonce"] = nonce, ["state"] = state,
            ["code_challenge"] = Url64(SHA256.HashData(Encoding.ASCII.GetBytes(verifier))), ["code_challenge_method"] = "S256", ["prompt"] = "select_account",
        })}"));
        var code = await Answer(listener, state, over.Token);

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

    /// Any program on this PC can knock here. Only who knows `state` gets listened to, and nobody can keep the browser waiting.
    static async Task<string> Answer(TcpListener listener, string state, CancellationToken stop)
    {
        var answer = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        using var registered = stop.Register(() => answer.TrySetCanceled(stop));
        using var room = new SemaphoreSlim(16);
        using var done = CancellationTokenSource.CreateLinkedTokenSource(stop);
        var hearing = new List<Task>();
        async Task Accept()
        {
            while (true)
            {
                await room.WaitAsync(done.Token);
                var caller = await listener.AcceptTcpClientAsync(done.Token);
                hearing.RemoveAll(one => one.IsCompleted);
                hearing.Add(Hear(caller));
            }
        }
        async Task Hear(TcpClient caller)
        {
            using var _ = caller;
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(stop);
            limit.CancelAfter(TimeSpan.FromSeconds(5));
            try
            {
                var stream = caller.GetStream();
                var said = Read(await FirstLine(stream, limit.Token));
                var isOurs = said != null && said.TryGetValue("state", out var theirs) && CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(theirs), Encoding.UTF8.GetBytes(state));
                var code = isOurs ? said!.GetValueOrDefault("code") : null;
                await Reply(stream, isOurs, code != null ? "Now go back to Tiptop." : "You’re not signed in.", limit.Token);
                if (!isOurs) return;
                if (code != null) answer.TrySetResult(code);
                else if (said!.GetValueOrDefault("error") == "access_denied") answer.TrySetCanceled(CancellationToken.None);
                else answer.TrySetException(new InvalidDataException("Google said no"));
            }
            catch (Exception error) when (error is IOException or SocketException or OperationCanceledException or ObjectDisposedException) { }
            finally { room.Release(); }
        }
        var accepting = Accept();
        try { return await answer.Task; }
        finally
        {
            done.Cancel();
            listener.Stop();
            try { await accepting; } catch (Exception error) when (error is OperationCanceledException or SocketException or ObjectDisposedException) { }
            await Task.WhenAll(hearing);
        }
    }

    /// "GET /?code=… HTTP/1.1", and nothing of what follows.
    static async Task<string> FirstLine(NetworkStream stream, CancellationToken stop)
    {
        var (bytes, count) = (new byte[8192], 0);
        while (count < bytes.Length)
        {
            var more = await stream.ReadAsync(bytes.AsMemory(count), stop);
            if (more == 0) break;
            count += more;
            var end = bytes.AsSpan(0, count).IndexOf("\r\n"u8);
            if (end >= 0) return Encoding.ASCII.GetString(bytes, 0, end);
        }
        return "";
    }

    static Dictionary<string, string>? Read(string line)
    {
        if (line.Split(' ') is not ["GET", var path, _] || !path.StartsWith("/?")) return null;
        var said = new Dictionary<string, string>();
        foreach (var pair in path[2..].Split('&'))
            if (pair.Split('=', 2) is [var name, var value] && !said.TryAdd(name, WebUtility.UrlDecode(value))) return null;
        return said;
    }

    static async Task Reply(NetworkStream stream, bool isOurs, string text, CancellationToken stop)
    {
        var page = Encoding.UTF8.GetBytes(!isOurs ? "" : $$"""
            <!doctype html><meta charset="utf-8"><meta name="color-scheme" content="light dark"><title>Tiptop Remote</title>
            <style>body{font:600 24px "Segoe UI",sans-serif;display:grid;place-items:center;height:90vh;margin:0}</style><p>{{text}}</p>
            """);
        var head = $"HTTP/1.1 {(isOurs ? "200 OK" : "404 Not Found")}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {page.Length}\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Security-Policy: default-src 'none'; style-src 'unsafe-inline'\r\nConnection: close\r\n\r\n";
        await stream.WriteAsync(Encoding.ASCII.GetBytes(head).Concat(page).ToArray(), stop);
    }

    static string Form(Dictionary<string, string> fields) => string.Join('&', fields.Select(field => $"{field.Key}={Uri.EscapeDataString(field.Value)}"));
    static string Random(int count) => Url64(RandomNumberGenerator.GetBytes(count));
    static string Url64(byte[] bytes) => Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
}
