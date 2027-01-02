using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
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

await Test("the bar keeps its room for Windows' own buttons", () =>
{
    var room = new CaptionRoom();
    Same(146.0, room.Look(false, -31850, 1));
    Same(142.0, room.Look(true, 138, 1));
    // Not to be seen, less than nothing, and no scale.
    Same(142.0, room.Look(false, 0, 1));
    Same(142.0, room.Look(true, -31850, 1));
    Same(142.0, room.Look(true, 0, 0));
    Same(142.0, room.Look(true, 207, 1.5));
    Same(4.0, room.Look(true, 0, 1));
    return Task.CompletedTask;
});
await Test("a new version comes when nobody is there", async () =>
{
    var pc = new PretendPc();
    var updates = pc.Make();
    var steps = "";
    updates.Changed += () => steps += $"{updates.Said}|";
    await updates.Tick();
    Same("1.27.0130 is here|Downloading 1.27.0130|Downloading 1.27.0130|Preparing 1.27.0130…|1.27.0130 is ready|", steps);
    Same((true, 1900u), (updates.HasNewer, pc.Notes.Highest));
    await pc.After(60);
    Same("", pc.Did);
    // Somebody is connected, however long nobody touched this PC.
    (pc.Idle, pc.IsBusy) = (TimeSpan.FromHours(3), true);
    await pc.After(60);
    await updates.Press();
    Same("Waits until nobody is connected", updates.Words);
    Same(null, updates.Button);
    Same("", pc.Did);
    pc.IsBusy = false;
    await pc.After(2);
    Same("noted 1900, Opens, quit", pc.Did);
    // Ending the app starts nothing a second time.
    updates.Quits();
    await pc.After(60);
    Same("noted 1900, Opens, quit", pc.Did);

    pc = new() { Idle = TimeSpan.FromMinutes(10) };
    updates = pc.Make();
    await updates.Tick();
    await pc.After(60);
    Same("noted 1900, OpensQuietly, quit", pc.Did);

    pc = new();
    updates = pc.Make();
    await updates.Tick();
    updates.Quits();
    Same("noted 1900, StaysClosed", pc.Did);
});
await Test("somebody connects between the question and the start", async () =>
{
    var pc = new PretendPc { Idle = TimeSpan.FromHours(1) };
    var updates = pc.Make();
    await updates.Tick();
    // The first question is answered with no, and the next one with yes.
    pc.BusyAfter = 1;
    await pc.After(60);
    Same("", pc.Did);
    Same("1.27.0130 is ready", updates.Words);
});
await Test("a version that doesn't go in isn't tried for ever", async () =>
{
    var pc = new PretendPc { Idle = TimeSpan.FromHours(1) };
    var tries = 0;
    for (var hour = 0; hour < 24 * 10; hour++)
    {
        // The installer brings the old one back each time.
        var updates = pc.Make();
        await updates.Tick();
        await pc.After(60);
        if (pc.Did != "") tries++;
        pc.Did = "";
        pc.Now += 60 * 60;
    }
    Same(3, tries);
    // By hand always, and a newer one has its own tries.
    var again = pc.Make();
    await again.Press();
    Same("1.27.0130 is ready", again.Words);
    await again.Press();
    Same("noted 1900, Opens, quit", pc.Did);
    pc.Did = "";
    (pc.Build, pc.Now) = (1901, pc.Now + 60);
    again = pc.Make();
    await again.Tick();
    await pc.After(60);
    Same("noted 1901, OpensQuietly, quit", pc.Did);

    // Without the note nothing is started.
    pc = new() { Idle = TimeSpan.FromHours(1), CantSave = true };
    again = pc.Make();
    await again.Tick();
    await pc.After(60);
    Same(("noted 1900", "The update didn’t work", true), (pc.Did, again.Words, pc.IsThrownAway));
    // The installer doesn't start, or the file was changed meanwhile.
    pc = new() { Idle = TimeSpan.FromHours(1), StartsWith = UpdateTrouble.Unsafe };
    again = pc.Make();
    await again.Tick();
    await pc.After(60);
    Same(("noted 1900", "The update wasn’t safe, so Tiptop left it out", true), (pc.Did, again.Words, pc.IsThrownAway));
});
await Test("with the switch off it only says so", async () =>
{
    var pc = new PretendPc { IsOn = false, Idle = TimeSpan.FromHours(1) };
    var updates = pc.Make();
    await updates.Tick();
    Same(("1.27.0130 is here", "Update", 0), (updates.Words, updates.Button, pc.Loads));
    await updates.Press();
    Same("Restart Tiptop", updates.Button);
    await pc.After(60);
    updates.Quits();
    Same("", pc.Did);
    await updates.Press();
    Same("noted 1900, Opens, quit", pc.Did);
});
await Test("looks about once an hour, and only says so while a computer is open", async () =>
{
    var pc = new PretendPc { Build = 0 };
    var updates = pc.Make();
    for (var minute = 0; minute < 60 * 24; minute++) await pc.After(60);
    Same(true, pc.Looks is >= 24 and <= 33);
    Same("Up to date", updates.Words);
    var before = pc.Looks;
    await updates.Wake();
    await updates.Wake();
    Same(true, pc.Looks <= before + 1);
    (pc.IsBusy, pc.Build, pc.Idle) = (true, 1900, TimeSpan.FromHours(9));
    before = pc.Looks;
    for (var minute = 0; minute < 200; minute++) await pc.After(60);
    Same(true, pc.Looks - before is >= 3 and <= 5);
    Same((true, "1.27.0130 is here", "Update", 0, ""), (updates.HasNewer, updates.Words, updates.Button, pc.Loads, pc.Did));
    // Afterwards it loads soon.
    (pc.IsBusy, pc.Idle) = (false, TimeSpan.Zero);
    for (var minute = 0; minute < 10; minute++) await pc.After(60);
    Same(("1.27.0130 is ready", 1), (updates.Words, pc.Loads));
    before = pc.Looks;
    // Somebody put the clock back.
    (pc.IsBusy, pc.Now) = (false, 1000);
    await pc.After(60);
    Same(before + 1, pc.Looks);
});
await Test("one that was taken back while this PC slept doesn't go in", async () =>
{
    foreach (var (build, looksWith, did) in new (uint, UpdateTrouble?, string)[] { (0, null, ""), (1900, UpdateTrouble.Offline, ""), (1900, null, "noted 1900, OpensQuietly, quit") })
    {
        var pc = new PretendPc();
        var updates = pc.Make();
        await updates.Tick();
        Same("1.27.0130 is ready", updates.Words);
        (pc.Build, pc.LooksWith, pc.Idle) = (build, looksWith, TimeSpan.FromDays(2));
        // The first minute after two days. Whoever ends the app then gets nothing either.
        pc.Now += 2 * 24 * 60 * 60;
        updates.Quits();
        Same("", pc.Did);
        for (var minute = 0; minute < 30; minute++) await pc.After(60);
        Same(did, pc.Did);
    }
});
await Test("says what went wrong only to whoever asked", async () =>
{
    foreach (var (trouble, words) in new[] { (UpdateTrouble.Offline, "No internet"), (UpdateTrouble.Failed, "The update didn’t work"), (UpdateTrouble.Unsafe, "The update wasn’t safe, so Tiptop left it out") })
    {
        var pc = new PretendPc { LooksWith = trouble };
        var updates = pc.Make();
        await updates.Tick();
        Same(("", false), (updates.Words, updates.IsProblem));
        await updates.Press();
        Same((words, true, "Try again"), (updates.Words, updates.IsProblem, updates.Button));
        pc.LooksWith = null;
        pc.LoadsWith = trouble;
        await updates.Press();
        Same(words, updates.Words);
        Same(true, updates.HasNewer);
        pc.LoadsWith = null;
        await updates.Press();
        Same("1.27.0130 is ready", updates.Words);
    }
    // Offline is no reason to leave it for today, and a wrong file is.
    foreach (var (trouble, loads) in new[] { (UpdateTrouble.Offline, 2), (UpdateTrouble.Unsafe, 1) })
    {
        var pc = new PretendPc { LoadsWith = trouble };
        var updates = pc.Make();
        await updates.Tick();
        Same("1.27.0130 is here", updates.Words);
        await pc.After(60 * 60);
        Same(loads, pc.Loads);
    }
});
await Test("one that was called off or taken back doesn't go in", async () =>
{
    var pc = new PretendPc { Idle = TimeSpan.FromHours(1), Holds = new() };
    var updates = pc.Make();
    Same(false, updates.IsNewest);
    var loading = updates.Tick();
    Same(("Downloading 1.27.0130, 40%", "Cancel"), (updates.Words, updates.Button));
    await updates.Press();
    await loading;
    Same(("1.27.0130 is here", "Update", ""), (updates.Words, updates.Button, pc.Did));
    pc.Holds = null;
    await pc.After(60 * 60);
    Same(1, pc.Loads);

    pc = new();
    updates = pc.Make();
    await updates.Tick();
    Same("1.27.0130 is ready", updates.Words);
    (pc.Build, pc.Idle) = (0, TimeSpan.FromMinutes(1));
    await pc.After(60 * 60);
    Same((false, true, "Up to date"), (updates.HasNewer, pc.IsThrownAway, updates.Words));
    Same(true, updates.IsNewest);
    // A look that failed says nothing about it.
    pc.LooksWith = UpdateTrouble.Offline;
    await pc.After(60 * 60);
    Same(true, updates.IsNewest);
    pc.LooksWith = null;
    // A newer one takes the place of one that is ready.
    pc.Build = 1901;
    await pc.After(60 * 60);
    Same(false, updates.IsNewest);
    pc.Build = 1902;
    pc.IsThrownAway = false;
    await pc.After(60 * 60);
    Same((true, 1902u), (pc.IsThrownAway, pc.Notes.Highest));
});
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
await Test("Start your own: nobody leaves the page while it works", async () =>
{
    var (own, work) = (Own(), new TaskCompletionSource());
    var run = own.Run(() => null, () => work.Task);
    Same((false, OwnStep.Working), (own.CanLeave, own.Step(true)));
    work.SetResult();
    await run;
    Same((true, OwnStep.Unsure), (own.CanLeave, own.Step(true)));
});
await Test("Start your own: nobody leaves the page while the keys are changed", () =>
{
    var own = Own();
    own.Renews();
    Same((false, OwnStep.Working), (own.CanLeave, own.Step(false)));
    return Task.CompletedTask;
});
await Test("Start your own: it can be tried again unless it can't work", async () =>
{
    foreach (var trouble in Enum.GetValues<AccountTrouble>())
    {
        var own = Own();
        await own.Run(() => trouble, () => Task.CompletedTask);
        var isOver = trouble is AccountTrouble.MadeAccount or AccountTrouble.NoNewAccounts or AccountTrouble.NotDone;
        Same((trouble, isOver ? OwnStep.Over : OwnStep.Ask), (trouble, own.Step(false)));
        // After another account than before they can try again with the first one. The server says whether the link is there.
        own.Back();
        own.Open();
        Same((trouble, OwnStep.Ask), (trouble, own.Step(false)));
    }
});
await Test("Start your own: the page closes once this PC is somewhere else", () =>
{
    var own = Own();
    own.Follow(isWaiting: true, isActive: false);
    Same(true, own.IsOpen);
    own.Follow(isWaiting: false, isActive: false);
    Same(false, own.IsOpen);
    foreach (var isActive in (bool[])[false, true])
    {
        var next = AsNew();
        next.Follow(isWaiting: false, isActive: false);
        Same(true, next.IsOpen);
        next.Follow(!isActive, isActive);
        Same(false, next.IsOpen);
    }
    return Task.CompletedTask;
});
await Test("Start your own: with new keys the page stays until the sign-in was taken", async () =>
{
    async Task<bool> Stays(AccountTrouble? trouble, Action<StartingOwn> work)
    {
        var own = AsNew();
        await own.Run(() => trouble, () => { work(own); return Task.CompletedTask; });
        return own.IsOpen;
    }
    Same(true, await Stays(null, _ => { }));
    Same(true, await Stays(null, own => own.Answered()));
    // A no to Windows Hello, which starts the account: this PC has left the other one already.
    Same(false, await Stays(null, own => { own.Answered(); own.OwnerAsked(); }));
    Same(true, await Stays(AccountTrouble.Known, _ => { }));
    // The answer got lost, or the server had a fault.
    foreach (var trouble in Enum.GetValues<AccountTrouble>())
        Same((trouble, trouble is not (AccountTrouble.Known or AccountTrouble.Other)), (trouble, await Stays(trouble, own => own.Answered())));
});
await Test("Start your own: the press that changed the keys counts once", () =>
{
    var own = AsNew();
    Same((true, false, false), (own.TakeGoesOn(), own.TakeGoesOn(), Own().TakeGoesOn()));
    own.Back();
    Same((false, null), (own.IsOpen, own.AsNew));
    return Task.CompletedTask;
});
await Test("Start your own: it says what is lost before that happens, and never afterwards that nothing changed", async () =>
{
    var own = Own();
    Same(null, own.Words("Google", null, null));
    Same("This PC was already on that account. Continue with Apple once more.", own.Words("Apple", null, OwnLeft.NoPairs));
    Same("This PC was already on that account. If you continue, you have to pair your other devices again.", own.Words("Google", null, OwnLeft.PairsStay));
    Same("Continue with Google once more, then pair your other devices again.", own.Words("Google", null, OwnLeft.PairsGone));
    Same("Can’t reach it", own.Words("Google", "Can’t reach it", OwnLeft.PairsStay));
    foreach (var trouble in Enum.GetValues<AccountTrouble>())
    {
        var last = AsNew();
        await last.Run(() => trouble, () => Task.CompletedTask);
        Same((trouble, false), (trouble, last.Words("Google", "x", OwnLeft.PairsGone)!.Contains("othing")));
    }
    await own.Run(() => AccountTrouble.NoNewAccounts, () => Task.CompletedTask);
    Same("New accounts aren’t open yet. Nothing has changed.", own.Words("Google", "x", null));
});
await Test("Ways to sign in: one that was taken off stays in the list and says so", async () =>
{
    var (account, said) = (new PretendWays(), "");
    var ways = new WaysToSignIn(account, () => { }, words => said = words);
    Same(null, ways.Ways);
    await ways.Look();
    Same("google Made, apple On", Rows(ways));
    await ways.TakeOff("apple");
    Same("google Made, apple Off / Apple is off your account", $"{Rows(ways)} / {said}");
    account.CanAskWays = false;
    await ways.Look();
    Same(null, ways.Ways);
    account.CanAskWays = true;
    await ways.Look();
    Same("google Made, apple Off", Rows(ways));
});
await Test("Ways to sign in: one that can't be taken off stays, with the reason", async () =>
{
    foreach (var (ends, words) in ((AccountTrouble?, string?)[])[(AccountTrouble.MadeAccount, "Apple made this account, so it stays."), (AccountTrouble.Other, "That didn’t work. Try again."), (AccountTrouble.Known, "Offline"), (null, null)])
    {
        var account = new PretendWays { Ends = ends, IsNo = true };
        var ways = new WaysToSignIn(account, () => { }, _ => { });
        await ways.Look();
        await ways.TakeOff("apple");
        Same(words, ways.Problem);
        Same("google Made, apple On", Rows(ways));
        Same((null, null), (account.TroubleKind, ways.TakingOff));
    }
    // The answer got lost, and it is off.
    var lost = new PretendWays { Ends = AccountTrouble.Other };
    var there = new WaysToSignIn(lost, () => { }, _ => { });
    await there.Look();
    lost.Has = [new("google", true)];
    lost.IsNo = true;
    await there.TakeOff("apple");
    Same("google Made, apple Off", Rows(there));
    Same(null, there.Problem);
});
await Test("Ways to sign in: never an old answer, and nobody loses words they haven't read", async () =>
{
    var account = new PretendWays { TroubleKind = AccountTrouble.Other };
    var ways = new WaysToSignIn(account, () => { }, _ => { });
    await ways.Look();
    Same((null, AccountTrouble.Other), (ways.Ways, account.TroubleKind));
    account.ProblemSeen();
    await ways.Look();
    Same(2, ways.Ways?.Length);
    ways.Open();
    Same(null, ways.Ways);
    account.Has = [];
    await ways.Look();
    Same(null, ways.Ways);
});
await Test("Ways to sign in: a warning about the list of devices stays, whatever happens here", async () =>
{
    foreach (var isAway in (bool[])[false, true])
    {
        var account = new PretendWays { TroubleKind = AccountTrouble.Other, IsWarned = true, IsAway = isAway, IsNo = true };
        var ways = new WaysToSignIn(account, () => { }, _ => { });
        ways.Open();
        await ways.Look();
        Same(isAway, ways.Ways == null);
        await ways.TakeOff("apple");
        Same((null, AccountTrouble.Other), (ways.Problem, account.TroubleKind));
    }
});
await Test("Ways to sign in: both are always listed, first the one that made the account", () =>
{
    string Of(params SignInWay[] ways) => string.Join(", ", WaysToSignIn.Rows(ways).Select(row => $"{row.Provider} {row.Standing}"));
    Same("google Made, apple On", Of(new("apple", false), new("other", false), new("google", true)));
    Same("apple Made, google Off", Of(new SignInWay("apple", true)));
    Same("Devices added with it stay. Remove any you don’t know. From now on, sign in with Google on every device.", WaysToSignIn.Note([new("google", true)]));
    Same("Devices added with it stay. Remove any you don’t know.", WaysToSignIn.Note([]));
    return Task.CompletedTask;
});
await Test("Licences: names, licences and paragraphs, with either line ends", () =>
{
    foreach (var end in (string[])["\n", "\r\n"])
    {
        var pieces = LicenceText.Read("Hello.\n\n@@ a 1, b 2\nMIT\n\n(c) A\n(c) B\n\nWords.\n".Replace("\n", end));
        Same("Text Hello. 0|Name a 1, b 2 36|Licence MIT 4|Text (c) A\n(c) B 12|Text Words. 10", string.Join('|', pieces.Select(piece => $"{piece.Kind} {piece.Text} {piece.Above}")));
    }
    return Task.CompletedTask;
});
await Test("Shadow: under every shape, in every picture of its turn", () =>
{
    var pictures = Path.Combine(Here(), "../../mac/Resources/Devices");
    var floors = Floor.Read(File.ReadAllBytes(Path.Combine(pictures, "floor.json")), 16);
    using var screens = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(pictures, "screens.json")));
    Same(string.Join(' ', screens.RootElement.EnumerateObject().Select(shape => shape.Name).Order(StringComparer.Ordinal)), string.Join(' ', floors.Keys.Order(StringComparer.Ordinal)));
    Same(36, floors.Count);
    var tent = floors["laptop-tent"];
    Same("0.883 0.608", FormattableString.Invariant($"{Floor.Shadow(tent[0]):0.000} {Floor.Shadow(tent[15]):0.000}"));
    Same(0.895, Floor.Shadow(null));
    return Task.CompletedTask;
});
await Test("Turn: whatever faces you stands on the same line, and nothing jumps on the way", () =>
{
    var floors = Floor.Read(File.ReadAllBytes(Path.Combine(Here(), "../../mac/Resources/Devices/floor.json")), 16);
    foreach (var (shape, edges) in floors)
    {
        double[] stands = [.. edges.Select((edge, frame) => edge + Floor.Shift(edge, frame / 15.0))];
        Same($"{shape} rests where it did", stands[0] == edges[0] ? $"{shape} rests where it did" : $"{shape} moved");
        Same($"{shape} 0.880", FormattableString.Invariant($"{shape} {stands[15]:0.000}"));
        Same($"{shape} True", $"{shape} {stands.Zip(stands.Skip(1), (one, next) => Math.Abs(next - one)).Max() < 0.02}");
    }
    // Half way it has gone half of the way that is left.
    Same("0.040 -0.044", FormattableString.Invariant($"{Floor.Shift(0.8, 0.5):0.000} {Floor.Shift(0.968, 0.5):0.000}"));
    Same(0.0, Floor.Shift(null, 1));
    return Task.CompletedTask;
});
await Test("Shadow: what can't be read is left out, and nothing else", () =>
{
    var good = string.Join(',', Enumerable.Repeat("0.9", 16));
    var most = good[4..];
    foreach (var broken in (string[])["", "nothing", "null", "7", "[]", $"[{good}]", $$"""{"laptop-pro":[{{good}}]""", $$"""{"\ud800":[{{good}}]}"""])
        Same($"{broken}: 0", $"{broken}: {Floor.Read(Encoding.UTF8.GetBytes(broken), 16).Count}");
    foreach (var row in (string[])["1", "null", "{}", "[]", $"[{most}]", $"[{good},0.9]", $"[{most},1.2]", $"[{most},0]", $"[{most},-0.9]", $"[{most},1e999]", $"[{most},null]", $"[{most},\"0.9\"]"])
        Same($"{row}: laptop-slim", $"{row}: {string.Join(' ', Floor.Read(Encoding.UTF8.GetBytes($$"""{"laptop-pro":{{row}},"laptop-slim":[{{good}}]}"""), 16).Keys)}");
    Same(1, Floor.Read(Encoding.UTF8.GetBytes($$"""{"laptop-pro":[{{most}},1]}"""), 16).Count);
    return Task.CompletedTask;
});
await Test("Wallpapers: other computers are asked only while the app is in front", () =>
{
    const uint session = 0x2B1, power = 0x218;
    var (front, told) = (new Front(), new List<bool>());
    front.Changed += () => told.Add(front.Is);
    void Now(bool wanted, string when) => Same($"{when}: {wanted}", $"{when}: {front.Is}");
    Now(false, "at the start");
    front.Shown(true);
    front.Started(false);
    Now(false, "started behind other windows");
    front.Activated(true);
    Now(true, "in front");
    front.Activated(false);
    Now(false, "another window in front");
    front.Activated(true);
    front.Shown(false);
    Now(false, "minimised, and still the active one");
    front.Shown(true);
    Now(true, "back");
    foreach (var (message, away, back) in ((uint, nint, nint)[])[(session, 7, 8), (session, 2, 1), (session, 4, 3), (power, 4, 7), (power, 4, 18)])
    {
        front.Hear(message, away);
        Now(false, $"away {message} {away}");
        // Behind the lock screen it stays the active window, or becomes that again.
        front.Activated(false);
        front.Activated(true);
        Now(false, $"still away {message} {away}");
        front.Hear(message, back);
        Now(true, $"back {message} {back}");
    }
    front.Hear(session, 7);
    foreach (var (message, what) in ((uint, nint)[])[(power, 4), (power, 18), (power, 7), (session, 4), (session, 3), (session, 5), (0x10, 8)])
    {
        front.Hear(message, what);
        Now(false, $"locked, whatever else happens: {message} {what}");
    }
    front.Hear(session, 8);
    Now(true, "unlocked");
    // Windows may start the app again behind the lock screen, and the window is the active one there.
    Front Started(bool? isLocked)
    {
        var started = new Front();
        front = started;
        started.Shown(true);
        started.Started(isLocked);
        started.Activated(true);
        return started;
    }
    Started(false);
    Now(true, "started as usual");
    foreach (var isLocked in (bool?[])[true, null])
    {
        Started(isLocked);
        Now(false, $"started, locked: {isLocked}");
        front.Activated(false);
        front.Activated(true);
        Now(false, $"active again, locked: {isLocked}");
        front.Touched();
        Now(isLocked == null, $"touched, locked: {isLocked}");
        front.Hear(session, 7);
        front.Touched();
        Now(false, $"locked and touched, locked: {isLocked}");
        front.Hear(session, 8);
        Now(true, $"unlocked, locked: {isLocked}");
    }
    Started(null).Hear(session, 8);
    Now(true, "unlocked is an answer too");
    // Open is less: another window may be the active one. But it has to be seen, and nobody may have left.
    var opened = 0;
    front.Opened += () => opened++;
    Same(true, front.IsOpen);
    front.Activated(false);
    Same((false, true, 0), (front.Is, front.IsOpen, opened));
    front.Shown(false);
    Same((false, 1), (front.IsOpen, opened));
    front.Shown(true);
    foreach (var (message, gone, here) in ((uint, nint, nint)[])[(session, 7, 8), (power, 4, 18), (session, 2, 1)])
    {
        front.Hear(message, gone);
        Same(false, front.IsOpen);
        front.Hear(message, here);
        Same(true, front.IsOpen);
    }
    Same(8, opened);
    Same(false, Started(null).IsOpen);
    Same(true, told.Count % 2 == 1 && told.Select((now, i) => now == (i % 2 == 0)).All(isRight => isRight));
    return Task.CompletedTask;
});
foreach (var (name, work) in WeeklyReportTests.All) await Test($"Weekly report: {name}", () => { work(); return Task.CompletedTask; });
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
await Test("Zoom: its steps and words, what the wheel does, and how fast an edge pulls", () =>
{
    static string Steps(double from, Func<double, double?> next) { var all = new List<double>(); for (double? at = from; at is { } now; at = next(now)) all.Add(ZoomSteps.Percent(now)); return string.Join(' ', all); }
    Same("100 125 150 200 300 400 500", Steps(1, ZoomSteps.Closer));
    Same("500 400 300 200 150 125 100", Steps(5, ZoomSteps.Further));
    // Between two steps, and so close to one that it is that one.
    Same((2.0, 1.5), (ZoomSteps.Closer(1.65)!.Value, ZoomSteps.Further(1.65)!.Value));
    Same((2.0, 1.25), (ZoomSteps.Closer(1.497)!.Value, ZoomSteps.Further(1.497)!.Value));
    Same(("Fit", "Fit", "165\u00A0%"), (ZoomSteps.Words(1), ZoomSteps.Words(1.004), ZoomSteps.Words(1.65)));
    Same(("Zoom, fit", "Zoom, 165 percent"), (ZoomSteps.Spoken(1), ZoomSteps.Spoken(1.65)));

    // The Windows key; a pinch; Ctrl really held; Ctrl held and Windows doesn't know; nothing.
    Same("True True False False False", string.Join(' ', Zooming.IsMeant(true, false, true), Zooming.IsMeant(false, true, false), Zooming.IsMeant(false, true, true), Zooming.IsMeant(false, false, true), Zooming.IsMeant(false, false, false)));
    var zooming = new Zooming();
    static TimeSpan At(double seconds) => TimeSpan.FromSeconds(seconds);
    Same(110, ZoomSteps.Percent(zooming.Turn(1, 1, At(1))));
    Same(1.0, zooming.Turn(-1, 1.1, At(1.1)));
    Same(5.0, zooming.Turn(40, 1, At(5)));
    // The parts of a pinch are smaller than the way out of the whole picture. They add up, but not over a pause.
    var small = 1.0;
    for (var i = 0; i < 10; i++) small = zooming.Turn(0.2, small, At(10 + i * 0.02));
    Same(121, ZoomSteps.Percent(small));
    small = 1;
    for (var i = 0; i < 10; i++) small = zooming.Turn(0.2, small, At(20 + i));
    Same(1.0, small);

    Same("1200 1200 700 200 0 0 -700 -1200 -1200", string.Join(' ', ((double[])[-5, 0, 16, 31.999, 32, 400, 784, 800, 900]).Select(at => Math.Round(Zooming.Push(at, 800)))));
    Same(0.0, Zooming.Push(0, 40));
    return Task.CompletedTask;
});
await Test("The panel of the shortcuts: one row, the displays above, or rows of three", () =>
{
    static Desk[] Desks(int count, double width = 1600, double height = 1000) => [.. Enumerable.Range(1, count).Select(id => new Desk((uint)id, 0, 0, width, height))];
    static string All(IEnumerable<Spot> spots) => string.Join(' ', spots.Select(spot => $"{spot.Left:0},{spot.Top:0},{spot.Width:0}x{spot.Height:0}"));
    // As wide as the window without the 12 beside the panel and the 16 inside of it.
    static ShortcutPlan In(double window, Desk[] displays, double tile = 88) => ShortcutPlan.Of(displays, [.. displays.Length > 0 ? new[] { tile + 19 } : [], tile, tile, tile, tile, tile], [2, 2, 1], 104, window - 56);
    var one = In(820, []);
    Same("514x104", $"{one.Width}x{one.Height}");
    Same("0,0,88x104 92,0,88x104 213,0,88x104 305,0,88x104 426,0,88x104", All(one.Tiles));
    Same("196,8,1x88 409,8,1x88", All(one.Lines));
    var two = In(1100, Desks(2));
    Same("976x104", $"{two.Width:0}x{two.Height}");
    Same("0,6,147x92 159,6,147x92", All(two.Pictures));
    Same("322,0,107x104", All(two.Tiles[..1]));
    // Too narrow: the pictures above, everything in the middle.
    two = In(820, Desks(2));
    Same("514x241", $"{two.Width}x{two.Height}");
    Same("42,6,147x92", All(two.Pictures[..1]));
    Same("0,120,514x1", All(two.Lines[..1]));
    Same(137.0, two.Tiles[1].Top);
    Same(92.0, In(820, Desks(4)).Pictures[0].Height);
    Same(72.0, In(820, Desks(4, 1920, 1080)).Pictures[0].Height);
    var nine = In(820, Desks(9, 1920, 1080));
    Same((56.0, 2), (nine.Pictures[0].Height, nine.Pictures.Select(spot => spot.Top).Distinct().Count()));
    Same(true, nine.Pictures.Concat(nine.Tiles).All(spot => spot.Left >= 0 && spot.Right <= nine.Width + 0.01 && spot.Bottom <= nine.Height));
    // Large text.
    var large = In(820, Desks(2), tile: 200);
    Same("6 0", $"{large.Tiles.Length} {large.Lines.Length}");
    Same((108.0, 216.0), (large.Tiles[0].Top, large.Tiles[3].Top));
    // Whatever the other computer says about its displays.
    Same("92 184 48", string.Join(' ', ((Desk[])[new(1, 0, 0, 0, 0), new(2, 0, 0, 9000, 10), new(3, 0, 0, 10, 9000)]).Select(desk => In(1200, [desk]).Pictures[0].Width)));
    return Task.CompletedTask;
});
await Test("The wheel pressed on a zoomed picture: a click, or it moves the picture", () =>
{
    var drag = new WheelDrag();
    Same((0.0, 0.0), drag.To(50, 50));
    Same(false, drag.LetGo());
    drag.Press(100, 100, (0.5, 0.25));
    Same((0.0, 0.0), drag.To(104, 100));
    Same((0.5, 0.25), drag.Spot);
    Same(true, drag.LetGo());
    Same(false, drag.IsDown);
    // Moved, also back to where it began.
    drag.Press(100, 100, (0.5, 0.25));
    drag.To(102, 100);
    Same((5.0, -3.0), drag.To(105, 97));
    Same((-5.0, 3.0), drag.To(100, 100));
    Same(true, drag.Moves);
    Same(false, drag.LetGo());
    // Something came in between.
    drag.Press(100, 100, (0.5, 0.25));
    drag.Forget();
    Same((0.0, 0.0), drag.To(200, 200));
    Same(false, drag.LetGo());
    return Task.CompletedTask;
});
static string Acts(IEnumerable<Act> acts) => string.Join(", ", acts.Select(act => act.Does switch
{
    Does.Move or Does.Scroll => $"{act.Does} {act.X:0.#} {act.Y:0.#}",
    Does.Click => $"Click x{act.Count}",
    Does.Pinch => $"Pinch {act.Factor:0.#}",
    _ => $"{act.Does}",
} + (act.At is { } at ? $" at {at.X:0} {at.Y:0}" : "")));
await Test("Fingers on what they mean: click, right click, drag, scroll and zoom", () =>
{
    Place here = new(100, 100), other = new(160, 100);
    var pad = new TouchPad();
    string Tap(double time, Place place) => Acts([.. pad.Began([place], time), .. pad.Ended(true, 0, time + 0.1)]);
    Same("Click x1 at 100 100", Tap(0, here));
    Same("Click x2 at 105 100", Tap(0.3, new(105, 100)));
    Same("Click x1 at 160 100", Tap(0.6, other));
    Same("Click x1 at 160 100", Tap(3, other));
    pad.Began([here], 5);
    Same("RightClick at 100 100", Acts(pad.Held()));
    Same("", Acts([.. pad.Moved([other], 6), .. pad.Ended(true, 0, 7)]));
    pad.Began([here], 8);
    Same("", Acts(pad.Moved([new(106, 100)], 8.1)));
    Same("Hold at 100 100, Point at 120 100", Acts(pad.Moved([new(120, 100)], 8.2)));
    Same("", Acts([.. pad.Began([new(120, 100), other], 8.3), .. pad.Ended(false, 1, 8.4)]));
    Same("LetGo at 120 100", Acts(pad.Ended(true, 0, 8.5, isCancelled: true)));
    // Beside the picture nothing begins, but two fingers may.
    Same("", Acts([.. pad.Began([here], 10, isOnPicture: false), .. pad.Held(), .. pad.Moved([other], 10.1), .. pad.Ended(true, 0, 10.2)]));
    pad.Began([here], 12);
    pad.Began([here, other], 12.05);
    Same("StartScroll at 130 100", Acts(pad.Moved([new(100, 110), new(160, 110)], 12.1)));
    Same("Scroll 0 5", Acts(pad.Moved([new(100, 115), new(160, 115)], 12.2)));
    Same("EndScroll", Acts([.. pad.Ended(false, 1, 12.3), .. pad.Ended(true, 0, 12.4)]));
    return Task.CompletedTask;
});
await Test("Fingers that move a pointer: the same numbers as on the iPhone", () =>
{
    Same("1.5 1.5 2.25 3 3 1.5", string.Join(' ', ((double[])[0, 300, 900, 1500, 9000, double.NaN]).Select(MousePad.Gain)));
    Place here = new(100, 100);
    Place[] two = [here, new(160, 100)];
    var pad = new MousePad();
    string Tap(double time, double length = 0.1) => Acts([.. pad.Began([here], time), .. pad.Ended(true, 0, time + length)]);
    var way = 0.0;
    pad.Began([here], 0);
    for (var step = 1; step <= 50; step++) way += pad.Moved([new(100 + step, 100)], step * 0.02).Sum(act => act.X);
    Same(75.0, Math.Round(way, 6));
    Same("", Acts(pad.Ended(true, 0, 2)));
    Same("Click x1", Tap(3));
    Same("Click x2", Tap(3.3));
    Same("Click x3", Tap(3.6));
    Same("Click x1", Tap(4.2));
    Same("", Tap(6, 0.6));
    // A thumb rolls a little. The click is where the pointer was.
    Same("Move 7.5 4.5, Back, Click x1", Acts([.. pad.Began([here], 8), .. pad.Moved([new(105, 103)], 8.05), .. pad.Ended(true, 0, 8.1)]));
    Same("Hold", Acts([.. pad.Began([here], 9), .. pad.Held()]));
    Same("Move 15 0", Acts(pad.Moved([new(110, 100)], 10)));
    Same("LetGo", Acts([.. pad.Began([new(110, 100), here], 10.1), .. pad.Ended(false, 1, 10.2), .. pad.Ended(true, 0, 10.3)]));
    pad.Began([here], 12);
    pad.Moved([new(108, 100)], 12.3);
    Same("", Acts(pad.Held()));
    pad.Ended(true, 0, 12.4);

    void Down(double time) { pad.Began([here], time); pad.Began(two, time + 0.05); }
    Down(14);
    Same("RightClick", Acts([.. pad.Held(), .. pad.Ended(false, 1, 14.2), .. pad.Ended(true, 0, 14.25)]));
    Down(15);
    Same("", Acts(pad.Ended(true, 0, 16)));
    Down(17);
    Same("StartScroll, Scroll 0 5, EndScroll", Acts([.. pad.Moved([new(100, 110), new(160, 110)], 17.1), .. pad.Moved([new(100, 115), new(160, 115)], 17.2), .. pad.Ended(false, 1, 17.3)]));
    Same("", Acts([.. pad.Moved([new(180, 180)], 17.4), .. pad.Began([new(180, 180), here], 17.5), .. pad.Ended(true, 0, 17.6)]));
    Down(19);
    Same("Pinch 2 at 130 100", Acts([.. pad.Moved([new(80, 100), new(180, 100)], 19.1), .. pad.Moved([new(30, 100), new(230, 100)], 19.2), .. pad.Ended(true, 0, 19.3)]));
    // The finger that closed something stays down, and another one comes.
    pad.Forget();
    Same("", Acts([.. pad.Began(two, 21), .. pad.Moved([new(100, 150), new(160, 150)], 21.1), .. pad.Ended(true, 1, 21.2), .. pad.Ended(true, 0, 21.3)]));
    Same("Click x1", Tap(22));
    return Task.CompletedTask;
});
await Test("Fingers: whatever they do in whatever order, nothing stays pressed over there", () =>
{
    var random = new Random(1);
    for (var i = 0; i < 6000; i++)
    {
        Fingers pad = i % 2 == 0 ? new TouchPad() : new MousePad();
        var (fingers, time, isDown) = (new List<Place>(), 0.0, false);
        void Check(List<Act> acts)
        {
            foreach (var act in acts)
            {
                if (act.Does is Does.Hold or Does.Click or Does.RightClick) Same(false, isDown);
                if (act.Does == Does.LetGo) Same(true, isDown);
                if (act.Does is Does.Hold or Does.LetGo) isDown = act.Does == Does.Hold;
            }
            Same(pad.IsDragging, isDown);
        }
        for (var step = 0; step < 40; step++)
        {
            time += 0.005 + random.NextDouble() * 0.5;
            switch (random.Next(12))
            {
                case < 4: fingers.Add(new(random.Next(400), 100)); Check(pad.Began(fingers, time, random.Next(5) > 0)); break;
                case < 7 when fingers.Count > 0: fingers[0] = new(fingers[0].X + random.Next(-20, 20), 100); Check(pad.Moved(fingers, time)); break;
                case 7: Check(pad.Held()); break;
                case 8: pad.Forget(); isDown = false; Check([]); break;
                default:
                    if (fingers.Count == 0) break;
                    var one = random.Next(fingers.Count);
                    fingers.RemoveAt(one);
                    Check(pad.Ended(one == 0, fingers.Count, time, random.Next(2) == 0));
                    break;
            }
            if (fingers.Count == 0) Same(false, isDown);
        }
    }
    return Task.CompletedTask;
});
await Test("The pointer of a finger: always in sight, and it reaches every place", () =>
{
    Same((0.0, 384.0), Glass.Along(400, -300, 900, 16));
    Same((0.0, 376.0), Glass.Along(400, -300, 900, 24));
    Same((0.0, 400.0), Glass.Along(400, -800, 400.4, 16));
    Same((100.0, 300.0), Glass.Along(400, 100, 300, 16));
    Same((0.0, 0.0), Glass.Along(10, -50, 90, 16));
    // The picture three times as large as its room, in the middle.
    var glass = new Glass(800, 500, -800, -500, 1600, 1000);
    var pointer = new GlassPointer();
    pointer.ToMiddle(glass);
    Same(new Place(0.5, 0.5), pointer.There);
    pointer.Move(5000, 5000, glass);
    Same(true, glass.Tip(pointer.There).To(new(784, 476)) < 1e-6);
    var (pushX, pushY) = glass.Push(glass.Tip(pointer.There));
    Same((-1200.0, -1200.0), (Math.Round(pushX, 6), Math.Round(pushY, 6)));
    // Pushed until its end: then the tip gets to the very last point.
    var end = new Glass(800, 500, -1600, -1000, 800, 500);
    pointer.Put(new(784, 476), end);
    pointer.Move(50, 50, end);
    Same(true, pointer.There.To(new(1, 1)) < 1e-9);
    // A finger that rolled and was a tap after all.
    pointer.Put(new(400, 250), glass);
    var was = pointer.There;
    pointer.Began();
    pointer.Move(7, -3, glass);
    pointer.Back(glass);
    Same(true, pointer.There.To(was) < 1e-9);
    return Task.CompletedTask;
});
await Test("The round button: inside the corners, at its place, and a drag is no press", () =>
{
    Same("30 360 195 30 360", string.Join(' ', ((double[])[0, 1, 0.5, -3, 9]).Select(place => TopEdge.Middle(place, 36, 390))));
    Same(20.0, TopEdge.Middle(0, 36, 40));
    foreach (var place in (double[])[0, 0.2, 0.5, 0.93, 1]) Same(place, Math.Round(TopEdge.Place(TopEdge.Middle(place, 32, 1100), 32, 1100), 9));
    Same("0 1 0.5", string.Join(' ', TopEdge.Place(-50, 32, 1100), TopEdge.Place(5000, 32, 1100), TopEdge.Place(20, 36, 40)));
    Same("0 0.5 1", string.Join(' ', ((double[])[0.1, 0.6, 0.9]).Select(TopEdge.Step)));
    Same("- 0 0 0.5 0.5", string.Join(' ', ((double[])[0, 0.3, 0.5, 0.7, 1]).Select(place => TopEdge.Next(place, -1)?.ToString() ?? "-")));
    Same("0.5 0.5 1 1 -", string.Join(' ', ((double[])[0, 0.3, 0.5, 0.7, 1]).Select(place => TopEdge.Next(place, 1)?.ToString() ?? "-")));
    // What hangs below it: in its middle, 12 inside the window, and in one that is too narrow from the start.
    Same("400 12 788 12", string.Join(' ', TopEdge.Below(550, 300, 1100), TopEdge.Below(30, 300, 1100), TopEdge.Below(1070, 300, 1100), TopEdge.Below(100, 300, 200)));
    var press = new PressOrDrag(TopEdge.StillToTouch);
    Same(null, press.Moved(5, 5));
    Same(false, press.IsDrag);
    Same(8.0, press.Moved(8, 0)!.Value);
    Same(0.0, press.Moved(0, 0)!.Value);
    Same(true, press.IsDrag);
    var down = new PressOrDrag(TopEdge.StillWithMouse);
    Same(0.0, down.Moved(0, 40)!.Value);
    Same(true, down.IsDrag);
    return Task.CompletedTask;
});
await Test("Displays: as they stand on the desk, or in rows, and the way from one to the next", () =>
{
    var (laptop, left, upright) = (new Desk(7, 0, 0, 1440, 900), new Desk(3, -1920, -100, 1920, 1080), new Desk(9, 1440, -400, 1080, 1920));
    foreach (var list in (Desk[][])[[laptop, left], [laptop, left, upright], [laptop, new(4, 0, 900, 1440, 900)]])
    {
        var spots = DisplayShapes.Spots(list, 266, 96, 28);
        Same("0 0", $"{spots.Min(spot => spot.Left):0.##} {spots.Min(spot => spot.Top):0.##}");
        Same(true, spots.Max(spot => spot.Right) <= 266.01 && spots.Max(spot => spot.Bottom) <= 96.01);
    }
    var real = DisplayShapes.Spots([laptop, left], 266, 96, 28);
    Same(4.0, Math.Round(real[0].Left - real[1].Right, 6));
    Same(true, real[1].Top < real[0].Top);

    // One would be too small to press.
    var wall = DisplayShapes.Spots([.. Enumerable.Range(0, 7).Select(i => new Desk((uint)i + 1, i * 1920, 0, 1920, 1080))], 266, 96, 28);
    Same("52x52", string.Join(' ', wall.Select(spot => $"{spot.Width}x{spot.Height}").Distinct()));
    Same("4 3", string.Join(' ', wall.GroupBy(spot => spot.Top).Select(row => row.Count())));
    // The main one isn't always the first from the left.
    var row = DisplayShapes.Spots([laptop, new(3, -9000, 0, 9000, 400)], 266, 96, 28);
    Same("80 0 76", $"{row[0].Left} {row[1].Left} {row[1].Width}");
    Same(0, DisplayShapes.Spots([], 266, 96, 28).Length);

    Desk[] all = [laptop, left, upright];
    Same("3 9 7 7", string.Join(' ', ((uint?[])[7, 3, 9, 99]).Select(now => DisplayShapes.Next(all, now)!.Value.Id)));
    Same(null, DisplayShapes.Next([], 1));
    // Arrow keys go where one looks, not by the numbers.
    var three = DisplayShapes.Spots(all, 266, 96, 28);
    string Way(int x, int y) => string.Join(' ', Enumerable.Range(0, 3).Select(i => DisplayShapes.Neighbour(three, i, x, y)?.ToString() ?? "-"));
    Same("2 0 -", Way(1, 0));
    Same("1 - 0", Way(-1, 0));
    var stack = DisplayShapes.Spots([laptop, new(4, 0, 900, 1440, 900)], 266, 96, 28);
    Same("1 -", $"{DisplayShapes.Neighbour(stack, 0, 0, 1)} {DisplayShapes.Neighbour(stack, 0, 1, 0)?.ToString() ?? "-"}");
    Same("Display 1, main; Display 2", $"{DisplayShapes.Spoken(1)}; {DisplayShapes.Spoken(2)}");
    return Task.CompletedTask;
});
await Test("Displays: what is shown, waited for and said", () =>
{
    static Desk At(uint id) => new(id, (int)id * 1000, 0, 1000, 600);
    static Desk[] All(params uint[] ids) => [.. ids.Select(At)];
    static (SeenDisplays Seen, PretendClock Clock, List<string> Asked) Begun(Func<double>? quiet = null)
    {
        var (clock, asked) = (new PretendClock(), new List<string>());
        var seen = new SeenDisplays(() => asked.Add("let go"), id => { asked.Add($"{id}"); return id < 50; }, clock.After, quiet);
        seen.Listed(All(5, 6, 7));
        seen.Sees(5);
        return (seen, clock, asked);
    }
    static string? Words(SeenDisplays seen) => seen.What?.Words(byFinger: false);

    var (seen, clock, asked) = Begun();
    var switched = new List<int?>();
    seen.Switched += switched.Add;
    var chosen = 0;
    seen.Chose += () => chosen++;
    Same("5", $"{seen.Shown}");
    Same(0, switched.Count);
    seen.ChooseNumber(1);
    seen.ChooseNumber(4);
    seen.ChooseNumber(0);
    Same("", string.Join(' ', asked));
    Same(0, chosen);
    // First everything is let go, then it asks.
    seen.ChooseNumber(2);
    Same("let go 6", string.Join(' ', asked));
    Same(1, chosen);
    clock.Pass(0.9);
    Same(null, seen.SlowNumber);
    clock.Pass(0.2);
    Same(2, seen.SlowNumber);
    seen.Sees(6);
    Same("6  2", $"{seen.Shown} {seen.SlowNumber} {string.Join(' ', switched)}");
    clock.Pass(20);
    Same(null, Words(seen));

    // There may be more than there are digits.
    var (twelve, _, ways) = Begun();
    twelve.Listed(All([.. Enumerable.Range(1, 12).Select(id => (uint)id)]));
    twelve.ChooseNumber(12);
    Same("let go 12 12", $"{string.Join(' ', ways)} {twelve.Aim}");

    // Pressed again while it still changes, it goes one further, and after the last comes the first.
    asked.Clear();
    seen.Next();
    seen.Next();
    Same("let go 7 let go 5", string.Join(' ', asked));
    // Back to the one that is there: nothing is waited for.
    seen.Choose(6);
    clock.Pass(20);
    Same(null, Words(seen));

    // Nothing comes. The old one is asked for, so that the new one can't come late.
    asked.Clear();
    seen.Choose(7);
    clock.Pass(4.9);
    Same(null, Words(seen));
    clock.Pass(0.2);
    Same("Can’t show Display 3", Words(seen));
    Same("let go 7 6", string.Join(' ', asked));
    Same(null, seen.SlowNumber);
    // It comes after all.
    seen.Sees(7);
    Same("7 ", $"{seen.Shown} {Words(seen)}");
    // The list says that it can't.
    asked.Clear();
    seen.Choose(5);
    seen.Listed(All(5, 6, 7));
    Same("Can’t show Display 1", Words(seen));
    Same("let go 5 7", string.Join(' ', asked));
    clock.Pass(11);
    Same(null, Words(seen));

    // On a slow line it is on its way.
    var piece = 0.5;
    var (slow, clock2, _) = Begun(() => piece);
    slow.ChooseNumber(2);
    clock2.Pass(5.1);
    Same(null, Words(slow));
    piece = 9;
    clock2.Pass(4.6);
    Same("Can’t show Display 2", Words(slow));

    // The old picture moves, so there are always new pieces.
    piece = 0;
    slow.ChooseNumber(2);
    clock2.Pass(19.9);
    Same(null, Words(slow));
    clock2.Pass(0.2);
    Same("Can’t show Display 2", Words(slow));

    // Pressed twice, and the one in between comes on the way.
    var (twice, clock5, asked5) = Begun();
    twice.Next();
    twice.Next();
    twice.Sees(6);
    twice.Next();
    Same("let go 6 let go 7 let go 5", string.Join(' ', asked5));
    twice.Sees(5);
    twice.Next();
    twice.Next();
    twice.Sees(6);
    clock5.Pass(5.1);
    Same("Can’t show Display 3", Words(twice));
    // The one that is shown goes while another one is asked for: only that is said.
    twice.Choose(5);
    twice.Listed(All(5, 7));
    Same(null, Words(twice));
    twice.Sees(5);
    Same("Display 2 was disconnected", Words(twice));

    // Unplugged: the one that is seen, with the number it had, and another one.
    var (gone, clock3, _) = Begun();
    gone.ChooseNumber(2);
    gone.Sees(6);
    gone.Listed(All(5, 6));
    Same(null, Words(gone));
    gone.Listed(All(5));
    Same(0, gone.List.Count);
    Same(null, Words(gone));
    gone.Sees(5);
    Same("Display 2 was disconnected", Words(gone));
    clock3.Pass(4.1);
    Same(null, Words(gone));
    // Only for a moment.
    gone.Listed(All(5, 6));
    gone.Listed(All(6));
    gone.Listed(All(5, 6));
    gone.ChooseNumber(2);
    gone.Sees(6);
    Same(null, Words(gone));

    var (typing, clock4, _) = Begun();
    typing.ChooseNumber(2);
    typing.Sees(6);
    typing.TypedInVain();
    clock4.Pass(100);
    Same("Click where you want to type", Words(typing));
    Same("Tap where you want to type", typing.What!.Words(byFinger: true));
    typing.Clicked();
    Same(null, Words(typing));
    typing.TypedInVain();
    typing.Close();
    typing.TypedInVain();
    Same("Click where you want to type", Words(typing));
    typing.ChooseNumber(1);
    Same(null, Words(typing));
    typing.Sees(5);
    typing.TypedInVain();
    // All windows are on the one that is left.
    typing.Listed(All(5));
    Same(null, Words(typing));
    typing.TypedInVain();
    Same(null, Words(typing));

    // A computer that sent no list.
    var old = new SeenDisplays(() => { }, _ => true, new PretendClock().After);
    old.Sees(null);
    old.Next();
    old.ChooseNumber(1);
    Same("0  ", $"{old.List.Count} {old.Shown} {Words(old)}");
    return Task.CompletedTask;
});
await Test("A new version: when Windows fails right after its yes, the app stays, and the next look brings it", () =>
{
    var (isReady, doesStart, fails, now, note, started) = (true, true, 0, 1_000_000L, (string?)null, new List<string>());
    // Each question that Windows can fail at, once.
    T Asks<T>(int question, T answer) { if (fails != question) return answer; fails = 0; throw new InvalidOperationException("Element not found"); }
    var waiting = new WaitingVersion(() => Asks(1, isReady), () => Asks(2, ("Tiptop_x", "1.0.0.0")), () => Asks(3, note), text => note = text,
        family => { started.Add(family); return doesStart; }, () => now);
    foreach (var question in (int[])[1, 2, 3])
    {
        (fails, note) = (question, null);
        Same(false, waiting.Look());
        Same((0, null), (started.Count, note));
        now += 60;
        Same(true, waiting.Look());
        Same($"Tiptop_x 1.0.0.0 {now}", $"{string.Join(",", started)} {note}");
        started.Clear();
    }
    // It came back as the same version: not again before a day is over. An error in between changes nothing about that.
    now += 60;
    Same(false, waiting.Look());
    fails = 2;
    Same(false, waiting.Look());
    now += 24 * 60 * 60 - 61;
    Same(false, waiting.Look());
    now += 1;
    Same(true, waiting.Look());
    // The note of another version doesn't count, and one that nobody can read neither.
    foreach (var other in (string[])[$"0.9.0.0 {now}", "1.0.0.0", "1.0.0.0 soon"]) { note = other; Same(true, waiting.Look()); }
    // Windows doesn't start it again: it stays, and that was a try.
    (note, doesStart) = (null, false);
    Same(false, waiting.Look());
    Same($"1.0.0.0 {now}", note);
    (note, isReady) = (null, false);
    Same(false, waiting.Look());
    Same(null, note);
    return Task.CompletedTask;
});
await Test("Files: what waits on the other computer, and long names cut in the middle", () =>
{
    static bool All(string words) => true;
    static Func<string, bool> Upto(int most) => words => words.Length <= most;
    Same(("Get files", "from \u2068MacBook Air\u2069", "Get files from MacBook Air"), FileWords.Tile("MacBook Air", null, All));
    Same(("Get 1 file", "\u2068Report.pdf\u2069", "Get 1 file, Report.pdf"), FileWords.Tile("MacBook Air", (1, "Report.pdf"), All));
    Same(("Get 3 files", "\u2068Report.pdf\u2069 …", "Get 3 files, Report.pdf and 2 more"), FileWords.Tile("MacBook Air", (3, "Report.pdf"), All));
    Same("Save “Report.pdf”", FileWords.Save(1, "Report.pdf"));
    Same("Save “Report.pdf” and 2 more", FileWords.Save(3, "Report.pdf"));
    Same("Now copy the files on \u2068MacBook Air\u2069", FileWords.Hint("MacBook Air"));
    Same("Holid….mov", FileWords.Shorter("Holiday in Alexandria.mov", Upto(10)));
    Same("Save “\u2068Holid….mov\u2069”", FileWords.Save(1, "Holiday in Alexandria.mov", Upto(17)));
    Same("…", FileWords.Shorter("Holiday", Upto(0)));
    // A family is one sign, made of many.
    Same("👨‍👩‍👧…👨‍👩‍👧", FileWords.Shorter("👨‍👩‍👧👨‍👩‍👧👨‍👩‍👧", Upto(17)));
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
await Test("Slow connection: it comes and goes after three looks, and no answer is slow too", () =>
{
    // What it says after each look, a second apart.
    static string Says(params (int? Trip, int Silence)[] looks)
    {
        var slowness = new Slowness();
        return string.Concat(looks.Select(look => slowness.Look(look.Trip is { } trip ? TimeSpan.FromMilliseconds(trip) : null, TimeSpan.FromMilliseconds(look.Silence)) ? 'S' : '-'));
    }
    Same("--SSS-", Says((250, 0), (250, 0), (200, 0), (10, 0), (10, 0), (10, 0)));
    // One slow answer now and then says nothing, and one quick one doesn't end it.
    Same("-----", Says((250, 0), (250, 0), (199, 0), (250, 0), (250, 0)));
    Same("--SSSSS", Says((250, 0), (250, 0), (250, 0), (10, 0), (250, 0), (10, 0), (10, 0)));
    Same("----S", Says((null, 1000), (null, 2000), (null, 3000), (null, 4000), (null, 5000)));
    Same("--S", Says((10, 3000), (10, 4000), (10, 5000)));
    return Task.CompletedTask;
});
await Test("Home list: the same sums as on the Mac", () =>
{
    static string Of(HomeList list) => FormattableString.Invariant($"{list.Q:0.##} {list.Row:0.##} {list.Slot:0.##} {list.Device.Width:0.##}x{list.Device.Height:0.##} {list.Wide} {list.First:0.##} {list.Below} {list.Scrolls}");
    // Few computers have large rows, with 44 % of what is free above them.
    Same("1 104 128 112x76 560 216.96 16 False", Of(new(1100, 760, 3)));
    // In between all rows fit exactly.
    Same("0.15 87 107.6 91.6x62.4 560 48 16 False", Of(new(1100, 760, 8)));
    // The smallest window: only the fade says that there is an eighth.
    Same("0 84 104 88x60 560 48 48 True", Of(new(820, 632, 8)));
    // A long message makes room for itself, and nothing gets smaller.
    Same("1 104 128 112x76 560 202.88 16 False", Of(new(1100, 760, 3, 32)));
    Same("0 84 104 88x60 0 48 48 True", Of(new(40, 30, 3)));
    // A device of 2 x 2 in the upper left of a picture of 5 x 4 stands in the middle of its place.
    var pixels = new byte[5 * 4 * 4];
    foreach (var i in (int[])[0, 1, 5, 6]) pixels[i * 4 + 3] = 255;
    var device = Bounds.Of(pixels, 5, 4, null);
    Same(new Bounds(0, 0, 0.4, 0.5), device);
    Same(0.6, Bounds.Of(pixels, 5, 4, 0.6).Height);
    Same("121 89 190", FormattableString.Invariant($"{new HomeList(1100, 760, 3).Picture(device).X:0.##} {new HomeList(1100, 760, 3).Picture(device).Y:0.##} {new HomeList(1100, 760, 3).Picture(device).Width:0.##}"));
    return Task.CompletedTask;
});
await Test("what went wrong is said in a few words, at the right computer", () =>
{
    foreach (var problem in Enum.GetValues<OpeningProblem>())
    {
        var words = problem.Words();
        if (problem != OpeningProblem.NotProved && words.Split(' ').Length > 10) throw new Exception($"too long: {words}");
        Same(problem == OpeningProblem.Failed, words == "Something went wrong.");
        Same(problem is not (OpeningProblem.AlreadyKnown or OpeningProblem.NotSaved or OpeningProblem.Unused), problem.CanTryAgain());
    }
    Same("That computer couldn’t prove who it is, so it was not opened.", OpeningProblem.NotProved.Words());
    var trouble = new Trouble(OpeningProblem.NotRunning, "a", "Studio PC");
    Same(new Trouble("Tiptop isn’t running there. Open it.", "a", "Studio PC", true), trouble);
    Same("Studio PC. Tiptop isn’t running there. Open it.", trouble.Spoken);
    Same(false, trouble.IsLoose(["b", "a"]));
    Same(true, trouble.IsLoose(["b"]));
    Same(true, new Trouble("Couldn’t save this. Try again.").IsLoose(["a"]));
    return Task.CompletedTask;
});
await Test("the words about Windows Hello are there exactly as long as it asks", () =>
{
    Same(OpeningStep.Hello, OpeningSteps.After(isAsking: true, saidYes: false));
    Same(OpeningStep.Reaching, OpeningSteps.After(isAsking: false, saidYes: false));
    Same(OpeningStep.Hello, OpeningSteps.After(isAsking: true, saidYes: true));
    // A new computer: now somebody there has to say yes.
    Same(OpeningStep.TheirYes, OpeningSteps.After(isAsking: false, saidYes: true));
    Same("Now say yes there", OpeningSteps.Waiting(OpeningStep.TheirYes));
    Same("Connecting…", OpeningSteps.Waiting(OpeningStep.Reaching));
    return Task.CompletedTask;
});
await Test("the first start asks one thing after the other, and each only once", () =>
{
    var pc = new FirstStart(HasServer: true, IsSignedOut: true, IsOnAccount: false, HasComputers: false, IsOn: false, SkippedWelcome: false, WasAsked: false);
    Same<FirstPage?>(FirstPage.Welcome, pc.Page);
    // The other device still has to say yes.
    pc = pc with { IsSignedOut = false };
    Same<FirstPage?>(null, pc.Page);
    pc = pc with { IsOnAccount = true };
    Same<FirstPage?>(FirstPage.Question, pc.Page);
    Same<FirstPage?>(FirstPage.Question, (pc with { HasComputers = true }).Page);
    Same<FirstPage?>(null, (pc with { IsOn = true }).Page);
    // Every no counts, also after it was on and is off again.
    Same<FirstPage?>(null, (pc with { WasAsked = true }).Page);
    var outside = new FirstStart(true, true, false, false, false, false, false);
    Same<FirstPage?>(null, (outside with { SkippedWelcome = true }).Page);
    // Whoever uses it without an account sees nothing new.
    Same<FirstPage?>(null, (outside with { HasComputers = true }).Page);
    Same<FirstPage?>(null, (outside with { IsOn = true }).Page);
    Same<FirstPage?>(null, (outside with { HasServer = false }).Page);
    return Task.CompletedTask;
});
await Test("why this PC can't be opened is said without the words of Windows", () =>
{
    Same<string?>("Couldn’t start.", HostWords.Short("Couldn't start: Only one usage of each socket address: 10048"));
    Same<string?>("Only over the internet right now.", HostWords.Short("Only over the internet right now: address in use"));
    Same<string?>(null, HostWords.Short(null));
    return Task.CompletedTask;
});

// Notifications, with a pretend account and a pretend Windows.
(PretendAsking, PretendWindows, Notices) Noticed()
{
    var (account, windows) = (new PretendAsking(), new PretendWindows());
    return (account, windows, new(account, windows, () => { }) { Times = (30, 200, 40, 5, 60_000) });
}
await Test("a request notifies once, and the notification goes with it", () =>
{
    var (account, windows, notices) = Noticed();
    notices.Look();
    Same((0, 0), (windows.Shown, windows.Cleared));
    account.RequestId = "1";
    for (var i = 0; i < 5; i++) notices.Look();
    Same((1, 0), (windows.Shown, windows.Cleared));
    account.RequestId = null;
    notices.Look();
    notices.Look();
    Same((1, 1, 0), (windows.Shown, windows.Cleared, windows.Windows));
    return Task.CompletedTask;
});
await Test("in front there is only the card, and coming to the front takes the notification away", () =>
{
    var (account, windows, notices) = Noticed();
    (windows.IsInFront, account.RequestId) = (true, "1");
    notices.Look();
    // It was seen, so it doesn't notify afterwards.
    windows.IsInFront = false;
    notices.Look();
    Same(0, windows.Shown);
    account.RequestId = "2";
    notices.Look();
    Same((1, 0), (windows.Shown, windows.Cleared));
    windows.IsInFront = true;
    notices.Look();
    Same((1, 1), (windows.Shown, windows.Cleared));
    return Task.CompletedTask;
});
await Test("turned off in Windows or signed out, nothing comes", () =>
{
    var (account, windows, notices) = Noticed();
    (windows.IsAllowed, account.RequestId) = (false, "1");
    notices.Look();
    (windows.IsAllowed, account.IsActive, account.RequestId) = (true, false, "2");
    notices.Look();
    Same((0, 0), (windows.Shown, windows.Rang.Length));
    // Whoever leaves the account while one is there doesn't keep it.
    account.IsActive = true;
    notices.Look();
    account.IsActive = false;
    notices.Look();
    Same((1, 1), (windows.Shown, windows.Cleared));
    return Task.CompletedTask;
});
await Test("every new request notifies, and the same one only once", () =>
{
    var (account, windows, notices) = Noticed();
    foreach (var id in (string?[])["1", "2", null, "3", null, "3", "4"])
    {
        account.RequestId = id;
        notices.Look();
    }
    Same(4, windows.Shown);
    return Task.CompletedTask;
});
await Test("a flood stops at ten in ten minutes", () =>
{
    var (account, windows, _) = Noticed();
    // Each time as after a restart.
    for (var id = 1; id <= 12; id++)
    {
        account.RequestId = $"{id}";
        new Notices(account, windows, () => { }).Look();
    }
    Same(10, windows.Shown);
    const long minute = 60_000, begin = 1_000_000_000_000;
    long[] rang = [];
    bool Rings(long at) { var limit = new NoticeLimit(rang); var may = limit.Allows(at); rang = limit.Rang; return may; }
    // One a minute is never too much, for hours.
    Same(true, Enumerable.Range(0, 300).All(at => Rings(begin + at * minute)));
    // Ten at once. Then none until ten minutes are over, and ten again.
    var later = begin + 1000 * minute;
    Same(10, Enumerable.Range(0, 15).Count(_ => Rings(later)));
    Same((false, 10), (Rings(later + 10 * minute - 1), Enumerable.Range(0, 15).Count(_ => Rings(later + 10 * minute))));
    // A clock that was wrong.
    rang = [.. Enumerable.Repeat(begin + 9999 * minute, 10)];
    Same(true, Rings(begin));
    return Task.CompletedTask;
});
await Test("a click with nothing waiting says so", () => OneAfterTheOther(async () =>
{
    var (account, windows, notices) = Noticed();
    notices.Clicked();
    await Until(() => notices.Card == AfterClick.Nothing);
    Same((1, 1), (windows.Windows, account.Looks));
    notices.EndClick();
    Same<AfterClick?>(null, notices.Card);
}));
await Test("a click waits, and then says that this PC is offline", () => OneAfterTheOther(async () =>
{
    var (account, windows, notices) = Noticed();
    // Known from before the click, which says nothing about now.
    (account.Answers, account.LastLooked) = (false, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() - 1000);
    notices.Clicked();
    Same<AfterClick?>(null, notices.Card);
    await Until(() => notices.Card == AfterClick.Moment);
    await Until(() => notices.Card == AfterClick.Offline);
    Same(true, account.Looks > 1);
}));
await Test("after a click, a request takes the place of the card, and shows alone", () => OneAfterTheOther(async () =>
{
    var (account, windows, notices) = Noticed();
    account.Answers = false;
    notices.Clicked();
    await Until(() => notices.Card == AfterClick.Moment);
    account.RequestId = "1";
    notices.Look();
    Same<AfterClick?>(null, notices.Card);
    // It is there already when they click.
    account.Answers = true;
    notices.Clicked();
    await Task.Delay(300);
    Same<AfterClick?>(null, notices.Card);
    Same(0, windows.Shown);
}));
await Test("behind the lock screen nobody waits for a card, and one who cancelled gets none", () => OneAfterTheOther(async () =>
{
    var (account, windows, notices) = Noticed();
    account.Answers = false;
    notices.Clicked();
    windows.IsInFront = false;
    await Task.Delay(400);
    Same<AfterClick?>(null, notices.Card);
    windows.IsInFront = true;
    await Until(() => notices.Card == AfterClick.Moment);
    notices.EndClick();
    account.Answers = true;
    account.LookAgain();
    await Task.Delay(300);
    Same<AfterClick?>(null, notices.Card);
}));
await Test("whoever doesn't come after a click isn't waited for", () => OneAfterTheOther(async () =>
{
    var (account, windows, notices) = Noticed();
    account.Answers = false;
    notices.Times.AwayAfter = 200;
    notices.Clicked();
    await Until(() => notices.Card == AfterClick.Moment);
    windows.IsInFront = false;
    // The card goes too, or it would wait there for ever.
    await Until(() => notices.Card == null);
    (account.Answers, windows.IsInFront) = (true, true);
    account.LookAgain();
    await Task.Delay(300);
    Same<AfterClick?>(null, notices.Card);
}));
await Test("opening the window by itself shows no card", () => OneAfterTheOther(async () =>
{
    var (account, windows, notices) = Noticed();
    windows.IsInFront = true;
    notices.Look();
    await Task.Delay(100);
    Same<AfterClick?>(null, notices.Card);
    Same(0, account.Looks);
}));
return 0;

static string Here([CallerFilePath] string file = "") => Path.GetDirectoryName(file)!;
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
static StartingOwn Own()
{
    var own = new StartingOwn(() => { });
    own.Open();
    return own;
}
static StartingOwn AsNew() => new(() => { }, new("other", "google", HadPairs: false));
static string Rows(WaysToSignIn ways) => string.Join(", ", WaysToSignIn.Rows(ways.Ways!).Select(row => $"{row.Provider} {row.Standing}"));

/// As on the window's thread, where nothing comes in between.
static Task OneAfterTheOther(Func<Task> work) => Task.Factory.StartNew(work, CancellationToken.None, TaskCreationOptions.None, new ConcurrentExclusiveSchedulerPair().ExclusiveScheduler).Unwrap();
static async Task Until(Func<bool> check, [CallerArgumentExpression(nameof(check))] string what = "")
{
    for (var i = 0; !check(); i++) { if (i > 1000) throw new Exception($"never: {what}"); await Task.Delay(5); }
}

/// Time passes only when it is told to.
sealed class PretendClock
{
    readonly List<(double At, Action Work)> waiting = [];
    double now;
    public Action After(double seconds, Action work)
    {
        var one = (now + seconds, work);
        waiting.Add(one);
        return () => waiting.Remove(one);
    }
    public void Pass(double seconds)
    {
        var end = now + seconds;
        while (waiting.Where(one => one.At <= end).OrderBy(one => one.At).FirstOrDefault() is { Work: not null } next)
        {
            waiting.Remove(next);
            now = next.At;
            next.Work();
        }
        now = end;
    }
}

sealed class PretendAsking : INoticeAccount
{
    public bool IsActive { get; set; } = true;
    public string? RequestId { get; set; }
    public long? LastLooked { get; set; }
    public bool Answers = true;
    public int Looks;
    public void LookAgain() { Looks++; if (Answers) LastLooked = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(); }
}

sealed class PretendWindows : INoticeSystem
{
    public bool IsAllowed { get; set; } = true;
    public bool IsInFront { get; set; }
    public long[] Rang { get; set; } = [];
    public int Shown, Cleared, Windows, Pages;
    public void Show() => Shown++;
    public void Clear() => Cleared++;
    public void OpenWindow() { Windows++; IsInFront = true; }
    public void OpenSettings() => Pages++;
}

sealed class PretendWays : IWaysAccount
{
    public SignInWay[] Has = [new("apple", false), new("google", true)];
    public AccountTrouble? Ends;
    public bool IsNo;
    public bool CanAskWays { get; set; } = true;
    public AccountTrouble? TroubleKind { get; set; }
    public bool IsWarned { get; set; }
    public bool IsAway;
    public string? ProblemWords => TroubleKind == null ? null : "Offline";
    public void ProblemSeen() => TroubleKind = null;
    public Task<SignInWay[]?> SignIns() => Task.FromResult<SignInWay[]?>(IsAway ? null : Has);
    public Task<bool> TakeOffSignIn(string provider)
    {
        if (!IsWarned) TroubleKind = Ends;
        if (!IsNo) Has = [.. Has.Where(way => way.Provider != provider)];
        return Task.FromResult(!IsNo);
    }
}

/// A PC with pretend versions, where everything happens at once.
sealed class PretendPc : IVersions, INewer, ILoaded
{
    public long Now = 1_000_000;
    public TimeSpan Idle;
    public bool IsBusy, CantSave, IsThrownAway, IsOn = true;
    /// Somebody connects after so many questions.
    public int? BusyAfter;
    public UpdateTrouble? LooksWith, LoadsWith, StartsWith;
    public TaskCompletionSource? Holds;
    public int Looks, Loads;
    public string Did = "";
    public readonly UpdateNotes Notes = new();
    NewVersions? updates;

    public NewVersions Make() => updates = new(this, Notes, () => IsOn, () => IsBusy || BusyAfter is { } after && (BusyAfter = after - 1) < 0, () => Idle, () => false,
        () => { if (Notes.Tried != 0 && Notes.TriedAt == Now && LoadsWith == null && Holds == null) Do($"noted {Notes.Tried}"); return !CantSave; }, () => Do("quit"), act => act(), () => Now);
    public async Task After(int seconds) { Now += seconds; await updates!.Tick(); }
    void Do(string what) => Did += Did == "" ? what : ", " + what;

    public uint Build { get; set; } = 1900;
    public string Name => "1.27.0130";
    public Task<INewer?> Look(uint highest)
    {
        Looks++;
        return LooksWith is { } why ? Task.FromException<INewer?>(new UpdateFailed(why)) : Task.FromResult<INewer?>(Build == 0 ? null : new One(this, Build));
    }
    public async Task<ILoaded> Load(Action<int> percent)
    {
        Loads++;
        percent(40);
        if (Holds is { } holds) { await holds.Task; throw new UpdateFailed(UpdateTrouble.Failed); }
        if (LoadsWith is { } why) throw new UpdateFailed(why);
        percent(100);
        return this;
    }
    public void Stop() => Holds?.TrySetResult();
    public void Start(Afterwards after) { if (StartsWith is { } why) throw new UpdateFailed(why); Do(after.ToString()); }
    public void Dispose() => IsThrownAway = true;

    sealed record One(PretendPc Pc, uint Build) : INewer
    {
        public string Name => Pc.Name;
        public Task<ILoaded> Load(Action<int> percent) => Pc.Load(percent);
        public void Stop() => Pc.Stop();
    }
}
