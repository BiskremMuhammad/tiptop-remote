using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using Tiptop;

// A pretend Google and a pretend browser on this computer. No account and no internet.
var google = new HttpListener();
var free = new TcpListener(IPAddress.Loopback, 0);
free.Start();
var home = $"http://127.0.0.1:{((IPEndPoint)free.LocalEndpoint).Port}/";
free.Stop();
google.Prefixes.Add(home);
google.Start();
var refuses = false;
Dictionary<string, string> asked = [];
_ = Task.Run(async () =>
{
    while (true)
    {
        var call = await google.GetContextAsync();
        var form = Read(await new StreamReader(call.Request.InputStream).ReadToEndAsync());
        var proof = Convert.ToBase64String(SHA256.HashData(Encoding.ASCII.GetBytes(form["code_verifier"]))).TrimEnd('=').Replace('+', '-').Replace('/', '_');
        var isRight = !refuses && form["code"] == "4/0Ab+c d&é" && form["client_id"] == "me" && form["client_secret"] == "sesame" && form["grant_type"] == "authorization_code"
            && form["redirect_uri"] == asked["redirect_uri"] && proof == asked["code_challenge"];
        call.Response.StatusCode = isRight ? 200 : 400;
        call.Response.Close(Encoding.UTF8.GetBytes(isRight ? $$"""{"access_token":"x","id_token":"made for {{asked["nonce"]}}"}""" : """{"error":"invalid_grant"}"""), true);
    }
});

var browser = new HttpClient();
async Task<string> SignIn(Func<string, string, Task> person, CancellationToken stop = default)
{
    var acting = Task.CompletedTask;
    var signIn = new GoogleSignIn("me", "sesame", page =>
    {
        asked = Read(page.Query[1..]);
        acting = person(asked["redirect_uri"], asked["state"]);
    }) { Page = new("https://accounts.google.com/o/oauth2/v2/auth"), Exchange = new(home + "token") };
    try { return await signIn.Ask("n+1/2=", stop); } finally { await acting; }
}
string Yes(string back, string state) => $"{back}?state={state}&iss=https%3A%2F%2Faccounts.google.com&code={Uri.EscapeDataString("4/0Ab+c d&é")}&scope=email+openid&authuser=0";

await Test("signs in", async () =>
{
    var page = "";
    Same("made for n+1/2=", await SignIn(async (back, state) => page = await browser.GetStringAsync(Yes(back, state))));
    Same(true, page.Contains("Now go back to Tiptop."));
    Same("openid email code S256 select_account", string.Join(' ', asked["scope"], asked["response_type"], asked["code_challenge_method"], asked["prompt"]));
    Same(true, asked["redirect_uri"].StartsWith("http://127.0.0.1:") && asked["state"].Length >= 22);
});
await Test("listens to nobody else", async () => Same("made for n+1/2=", await SignIn(async (back, state) =>
{
    foreach (var path in new[] { "favicon.ico", "", "?code=evil", "?state=wrong&code=evil", $"?state={state}&state={state}&code=evil", $"x?state={state}&code=evil" })
        Same(HttpStatusCode.NotFound, (await browser.GetAsync(back + path)).StatusCode);
    Same(HttpStatusCode.NotFound, (await browser.PostAsync(Yes(back, state), null)).StatusCode);
    using (var rude = new TcpClient("127.0.0.1", new Uri(back).Port)) await rude.GetStream().WriteAsync(new byte[20_000]);
    await browser.GetStringAsync(Yes(back, state));
})));
await Test("nobody can block the way", async () =>
{
    var time = Stopwatch.StartNew();
    Same("made for n+1/2=", await SignIn(async (back, state) =>
    {
        var silent = Enumerable.Range(0, 40).Select(_ => new TcpClient("127.0.0.1", new Uri(back).Port)).ToArray();
        await browser.GetStringAsync(Yes(back, state));
        foreach (var one in silent) one.Dispose();
    }));
    Same(true, time.Elapsed < TimeSpan.FromSeconds(25));
});
await Test("the person says no", () => Cancelled(SignIn((back, state) => browser.GetAsync($"{back}?error=access_denied&state={state}"))));
await Test("the person goes back to the app", async () =>
{
    using var stop = new CancellationTokenSource();
    var back = "";
    await Cancelled(SignIn((address, _) => { back = address; stop.CancelAfter(100); return Task.CompletedTask; }, stop.Token));
    try { await browser.GetAsync(back); Same("closed", "still listening"); } catch (HttpRequestException) { }
});
await Test("Google has a problem", async () =>
{
    try { await SignIn((back, state) => browser.GetAsync($"{back}?error=server_error&state={state}")); Same("an error", "none"); } catch (InvalidDataException) { }
    refuses = true;
    try { await SignIn((back, state) => browser.GetAsync(Yes(back, state))); Same("an error", "none"); } catch (HttpRequestException) { }
});
return 0;

static Dictionary<string, string> Read(string form) => form.Split('&').Select(pair => pair.Split('=', 2)).ToDictionary(pair => pair[0], pair => WebUtility.UrlDecode(pair[1]));
static async Task Test(string name, Func<Task> work)
{
    await work().WaitAsync(TimeSpan.FromSeconds(60));
    Console.WriteLine($"ok: {name}");
}
static async Task Cancelled(Task<string> work)
{
    try { await work; } catch (OperationCanceledException) { return; }
    throw new Exception("It should have been cancelled");
}
static void Same<T>(T wanted, T got) { if (!Equals(wanted, got)) throw new Exception($"wanted {wanted}, got {got}"); }
