using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using Tiptop;

// Signing in through the browser, with a pretend Google and a pretend browser on this computer. No account and no internet.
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
async Task<string> SignIn(Func<string, string, Task> person, CancellationToken stop = default, TimeSpan? patience = null)
{
    var acting = Task.CompletedTask;
    var signIn = new GoogleSignIn("me", "sesame", page =>
    {
        asked = Read(page.Query[1..]);
        acting = person(asked["redirect_uri"], asked["state"]);
    }) { Page = new("https://accounts.google.com/o/oauth2/v2/auth"), Exchange = new(home + "token") };
    if (patience is { } time) signIn.Patience = time;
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
await Test("it doesn't wait forever, and says so", () => TooLate(SignIn((_, _) => Task.CompletedTask, patience: TimeSpan.FromMilliseconds(200))));
await Test("Google has a problem", async () =>
{
    try { await SignIn((back, state) => browser.GetAsync($"{back}?error=server_error&state={state}")); Same("an error", "none"); } catch (InvalidDataException) { }
    refuses = true;
    try { await SignIn((back, state) => browser.GetAsync(Yes(back, state))); Same("an error", "none"); } catch (HttpRequestException) { }
});

// Apple. The engine makes the address of the page and reads the answer, so here is only the way through the browser.
async Task<string> Apple(Func<string, Task> person, CancellationToken stop = default, TimeSpan? patience = null)
{
    var (acting, opened) = (Task.CompletedTask, "");
    using var signIn = new AppleSignIn(shown =>
    {
        opened = shown.AbsoluteUri;
        acting = Task.Run(() => person(Read(shown.Query[1..])["redirect_uri"]));
    });
    if (patience is { } time) signIn.Patience = time;
    var page = $"https://appleid.apple.com/auth/authorize?scope=name%20email&nonce=a%2B%2F%3D&state=windows.{signIn.Port}.ours&redirect_uri={Uri.EscapeDataString($"http://127.0.0.1:{signIn.Port}/")}";
    Same(true, signIn.Port >= 1024);
    try { return await signIn.Ask(page, "ours", stop); }
    finally { if (opened != "") Same(page, opened); await acting; }
}
await Test("Apple: signs in", async () =>
{
    var page = "";
    Same("/?code=0f1e&state=ours", await Apple(async back => page = await browser.GetStringAsync(back + "?code=0f1e&state=ours")));
    Same(true, page.Contains("Now go back to Tiptop."));
});
await Test("Apple: goes on waiting after anything that isn't ours", async () => Same("/?code=0f1e&state=ours", await Apple(async back =>
{
    foreach (var path in new[] { "", "?code=evil", "?state=wrong", "?code=evil&state=wrong", "?state=ours&state=ours&code=evil", "apple?code=evil&state=ours" })
        Same(HttpStatusCode.NotFound, (await browser.GetAsync(back + path)).StatusCode);
    await browser.GetStringAsync(back + "?code=0f1e&state=ours");
})));
await Test("Apple: the person says no", async () =>
{
    var page = "";
    Same("/?state=ours", await Apple(async back => page = await browser.GetStringAsync(back + "?state=ours")));
    Same(true, page.Contains("You’re not signed in."));
});
await Test("Apple: the person goes back to the app", async () =>
{
    using var stop = new CancellationTokenSource();
    var back = "";
    await Cancelled(Apple(address => { back = address; stop.CancelAfter(100); return Task.CompletedTask; }, stop.Token));
    try { await browser.GetAsync(back + "?code=0f1e&state=ours"); Same("closed", "still listening"); } catch (HttpRequestException) { }
});
await Test("Apple: no page opens after a no in the app", () => Cancelled(Apple(_ => throw new Exception("It opened"), new CancellationToken(true))));
await Test("Apple: it doesn't wait forever, and says so", () => TooLate(Apple(_ => Task.CompletedTask, patience: TimeSpan.FromMilliseconds(200))));
await Test("Licences: names, licences and paragraphs, with either line ends", () =>
{
    foreach (var end in (string[])["\n", "\r\n"])
    {
        var pieces = LicenceText.Read("Hello.\n\n@@ a 1, b 2\nMIT\n\n(c) A\n(c) B\n\nWords.\n".Replace("\n", end));
        Same("Text Hello. 0|Name a 1, b 2 36|Licence MIT 4|Text (c) A\n(c) B 12|Text Words. 10", string.Join('|', pieces.Select(piece => $"{piece.Kind} {piece.Text} {piece.Above}")));
    }
    return Task.CompletedTask;
});
await Test("Opening: the computer that was pressed stays in front", () =>
{
    // The first letter is the id, the rest the name.
    string[] Ids(string[] found, string? pressed, params string[] before) => [.. Row.With(found, pressed, before, one => one[..1])];
    string Front(string[] row, string? pressed, string? chosen, string ready = "") => row[Row.InFront(row, pressed, chosen, one => one[..1], one => one[..1] == ready)];
    string[] all = ["aAir", "bStudio", "cTower"];
    Same("bStudio", Front(all, null, "b"));
    Same("bStudio", Front(all, "b", "a"));
    Same("aAir", Front(all, "a", "c", ready: "b"));
    Same("cTower", Front(all, null, "gone", ready: "c"));
    Same("aAir", Front(all, null, null));
    // Renamed, and in another order.
    Same("bNew", Front(["bNew", "aAir"], "b", "a"));
    // Gone from the list, it stays, under the last name it had.
    string[] left = ["aAir", "cTower"];
    Same("aAir cTower bNew", string.Join(' ', Ids(left, "bStudio", "aAir", "bNew", "cTower")));
    Same("aAir cTower bStudio", string.Join(' ', Ids(left, "bStudio")));
    Same("bNew", Front(Ids(left, "bStudio", "bNew"), "b", "a", ready: "a"));
    Same("bStudio", string.Join(' ', Ids([], "bStudio")));
    // Neither twice nor longer than it is needed.
    Same("aAir bNew", string.Join(' ', Ids(["aAir", "bNew"], "bStudio", "bStudio")));
    Same("aAir cTower", string.Join(' ', Ids(left, null, "aAir", "bStudio", "cTower")));
    return Task.CompletedTask;
});
await Test("Opening: the words name the computer, whichever way its name is written", () =>
{
    Same("PIN to open \u2068MacBook Air\u2069", NameWords.Pin("MacBook Air"));
    Same("Windows Hello to open \u2068MacBook Air\u2069", NameWords.Hello("MacBook Air"));
    Same("\u2068حاسوب\u2069 is no longer paired. Pair it again.", NameWords.Gone("حاسوب"));
    Same("Wrong PIN. 2 tries left.", NameWords.Wrong(2));
    Same("Wrong PIN. 1 try left.", NameWords.Wrong(1));
    return Task.CompletedTask;
});
await Test("Pairing: the card says when a computer gives another name than the one that was picked", () =>
{
    Same("Does \u2068Studio Mac\u2069 show this code?", NameWords.Code("Studio Mac"));
    Same("You picked \u2068Office PC\u2069. It will be saved as \u2068Studio Mac\u2069.", NameWords.Picked("Office PC", "Studio Mac"));
    Same("", NameWords.Picked("Studio Mac", "Studio Mac"));
    // One letter with its accent, and a letter followed by one.
    Same("", NameWords.Picked("Cafe\u0301", "Caf\u00E9"));
    // Capitals and spaces in between count.
    Same(false, NameWords.Picked("studio Mac", "Studio Mac") == "");
    Same(false, NameWords.Picked("Studio  Mac", "Studio Mac") == "");
    // Announced with spaces for its dots, also at the ends. The words keep them.
    Same("", NameWords.Picked("Dr  Lee s PC", "Dr. Lee.s PC"));
    Same("", NameWords.Picked("Studio Mac", ".Studio Mac."));
    Same("", NameWords.Picked("Cafe\u0301 1", "Caf\u00E9.1."));
    Same(false, NameWords.Picked("StudioMac", "Studio.Mac") == "");
    Same("You picked \u2068Office PC\u2069. It will be saved as \u2068Studio.Mac\u2069.", NameWords.Picked("Office PC", "Studio.Mac"));
    // It has no other form, and that is no reason to stop.
    Same(false, NameWords.Picked("Mac\uFFFE", "Mac") == "");
    Same("", NameWords.Picked("Mac\uFFFE", "Mac\uFFFE"));
    return Task.CompletedTask;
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
static async Task TooLate(Task<string> work)
{
    try { await work; } catch (TimeoutException) { return; }
    throw new Exception("It should have taken too long");
}
static void Same<T>(T wanted, T got) { if (!Equals(wanted, got)) throw new Exception($"wanted {wanted}, got {got}"); }
