using Microsoft.UI.Dispatching;
using Tiptop.Engine;
using Core = global::Tiptop.Engine.Tiptop;

namespace Tiptop;

/// A computer on the stage. `Runs`: null until it has said so, or the account has.
sealed record Device(string Id, string Name, string? Address, ushort Port, bool IsPaired, DeviceLook Look, HostSystem? Runs, bool IsRemote, bool IsOwnPair = false)
{
    /// On this network, or connected to the account's server.
    public bool IsReachable => Address != null || IsRemote;
    // IsOwnPair: paired without an account. Those on the account are removed in Settings.
}

/// Finds other computers and opens them. Every open asks for Windows Hello; nothing here remembers that you unlocked.
sealed class Viewer : Observable, NearbyEvents, HelloEvents
{
    public Device[] Devices { get; private set; } = [];
    /// The id of the computer being opened.
    public string? Opening { get; private set; }
    /// The one that is being opened or is open, as it was when it was pressed. It stays among `Devices` for that long, under that name.
    /// Only a new one changes its name, to the one it is saved under, once the person has said yes to that.
    public Device? Pressed { get; private set; }
    public OpeningStep Stage { get; private set; }
    public PinQuestion? Question { get; private set; }
    /// `Picked`: the name it was pressed under. `Host`: the one it gives itself, which it is saved under.
    public (string Picked, string Host, string Code)? CodeCheck { get; private set; }
    /// What went wrong last. It stays with its computer until something is opened again.
    public Trouble? Problem { get; private set; }
    public Trouble? ProblemOf(Device device) => Problem?.Id == device.Id ? Problem : null;
    /// One that has no computer on the screen to stand with.
    public Trouble? LooseProblem => Problem is { } problem && problem.IsLoose(Devices.Select(device => device.Id)) ? problem : null;
    public RemoteSession? Session { get; private set; }
    public AccountModel? Account;
    /// Only hears what happens here. Null where there is none.
    public WeeklyReport? Report;
    /// Every computer on this network, each time that changed.
    public event Action<Nearby[]>? Found;

    readonly WindowsPc pc;
    readonly Core core;
    readonly Settings settings;
    readonly string ownId;
    Nearby[] nearby = [];
    Attempt? attempt;
    TaskCompletionSource<PinAnswer>? pin;
    TaskCompletionSource<bool>? code;
    /// The person said that the codes are the same.
    bool saidYes;
    /// The person pressed Cancel. Also counts when the engine is done already and only this doesn't know yet.
    bool isGivenUp;
#if DEMO
    /// For the demo's checks: while the key is being made, and when the engine is done but nothing is shown yet.
    public Action? Preparing;
    /// So many milliseconds until the computer answers.
    public int Slow;
    public Action<Peer>? Finished;
    /// Just before a question is shown.
    public Action? Asking;
    /// For the pictures of the code: as if the computer gave itself this name.
    public string? Called;
#endif

    public Viewer(DispatcherQueue queue, WindowsPc pc, Core core, Settings settings) : base(queue)
    {
        (this.pc, this.core, this.settings, ownId) = (pc, core, settings, pc.OwnId());
        pc.WatchHello(this);
        Refresh();
    }

    public void Browse() => pc.Browse(this);
    public bool HasPin => core.HasPin();

    void NearbyEvents.Found(Nearby[] computers) => Queue.TryEnqueue(() => { nearby = computers; Refresh(); Found?.Invoke(computers); });

    void HelloEvents.Asking(bool isAsking) => Queue.TryEnqueue(() =>
    {
        // News from before the PIN question may come after it, and must not take it away.
        if (Opening == null || pin != null) return;
        if (!isAsking) Report?.Answered();
        Stage = OpeningSteps.After(isAsking, saidYes);
        Notify();
    });

    public void Refresh()
    {
        var online = (Account?.State.Devices ?? []).DistinctBy(device => device.Id).ToDictionary(device => device.Id);
        var near = nearby.DistinctBy(computer => computer.Id).ToDictionary(computer => computer.Id);
        var known = new HashSet<string> { ownId };
        var all = new List<Device>();
        foreach (var peer in core.Hosts())
        {
            var id = peer.Id();
            known.Add(id);
            var here = near.GetValueOrDefault(id);
            var now = online.GetValueOrDefault(id);
            // A computer on the account shows up once it may be opened, and stays while it is away.
            if (peer.FromAccount && here == null && now is { LastSeen: not null, IsHosting: false }) continue;
            all.Add(new(id, peer.Name, here?.Address, here?.Port ?? 0, true, Look(id, here?.Look ?? peer.Look), peer.System, now is { IsOnline: true, IsHosting: true }, !peer.FromAccount));
        }
        all.AddRange(near.Values.Where(one => !known.Contains(one.Id)).Select(one => new Device(one.Id, one.Name, one.Address, one.Port, false, Look(one.Id, one.Look), null, false)));
#if DEMO
        if (Demo.Has("--alone")) all.Clear();
#endif
        Device Named(Device one) => Pressed is { } pressed && pressed.Id == one.Id ? one with { Name = pressed.Name } : one;
        Device[] sorted = [.. Row.With(all, Pressed, Devices, one => one.Id).Select(Named).OrderBy(one => !one.IsPaired).ThenBy(one => one.Name, StringComparer.CurrentCulture).ThenBy(one => one.Id, StringComparer.Ordinal)];
        if (sorted.SequenceEqual(Devices)) return;
        Devices = sorted;
        Notify();
    }

    /// The style the person chose, or else the one that matches the kind of computer it says it is.
    DeviceLook Look(string id, string? hint) => DeviceLook.Read(settings.Looks.GetValueOrDefault(id)) ?? DeviceLook.Read(hint) ?? DeviceLook.Fallback;

    public DeviceLook LookOf(AccountDevice device) => Look(device.Id, device.Look);

    /// On the account it changes on all the owner's devices, and in Settings. Without one, only here.
    public async void Rename(Device device, string name)
    {
        Problem = null;
        try
        {
            if (device.IsOwnPair) { if (Peer(device) is { } peer) core.RenameHost(peer.Key, name); }
            else if (Account != null) { await Account.RenameDevice(device.Id, name); if (Words.For(Account.State.Problem) is { } words) Problem = new(words); }
        }
        catch (EngineException) { Problem = new(OpeningProblem.NotSaved.Words()); }
        Refresh();
        Notify();
    }

    public void SetLook(Device device, DeviceLook look)
    {
        settings.Looks[device.Id] = look.Id;
        settings.Save();
        Refresh();
    }

    public void Remove(Device device)
    {
        try { if (Peer(device) is { } peer) core.Forget(peer.Key); }
        catch (EngineException) { Problem = new(OpeningProblem.NotSaved.Words()); }
        settings.Looks.Remove(device.Id);
        settings.Save();
        Refresh();
        Notify();
    }

    public void ProblemSeen() { Problem = null; Notify(); }

    static Trouble Gone(Device device) => new(NameWords.Gone(device.Name), device.Id);

    Peer? Peer(Device device) => core.Hosts().FirstOrDefault(peer => peer.Id() == device.Id);

    public async void Open(Device device)
    {
        if (Opening != null || Session != null || !device.IsReachable || Account?.IsPreparing == true) return;
        // Settled now. Without its key, a paired computer isn't opened at all.
        var key = device.IsPaired ? Peer(device)?.Key : null;
        if (device.IsPaired && key == null)
        {
            Problem = Gone(device);
            Refresh();
            Notify();
            return;
        }
        if (device.IsPaired) Report?.Begins();
        // Why it didn't open, for the report. Null: the person called it off.
        OpeningProblem? reason = null;
        (Opening, Pressed, Stage, Problem, attempt) = (device.Id, device, OpeningStep.Reaching, null, new Attempt());
        (isGivenUp, saidYes) = (false, false);
        Refresh();
        Notify();
        var events = new Listener(Queue);
        try
        {
            // The first time on this PC, this makes the key, and Windows Hello asks for that too.
            await pc.Prepare();
#if DEMO
            Preparing?.Invoke();
            await Task.Delay(Slow);
#endif
            // By what was pressed. The engine never pairs with a known computer, and never opens a new one.
            var opened = device.IsPaired
                ? await pc.Open(key!, device.Address, device.Port, attempt, new Prompts(this), events)
                : await pc.Pair(device.Id, device.Address!, device.Port, attempt, new Prompts(this), events);
#if DEMO
            Finished?.Invoke(opened.Host());
#endif
            if (isGivenUp) opened.Leave();
            else
            {
                var session = new RemoteSession(Queue, opened, device.IsPaired ? device.Name : opened.Host().Name, settings, events);
                session.Pictured += () => Report?.ShowsPicture();
                session.Used += what => Report?.Uses(what);
                session.Ended += ended =>
                {
                    if (Session != session) return;
                    Report?.Ends(ended);
                    (Session, Pressed, Problem) = (null, null, ended is { } why ? new Trouble(why, device.Id, session.Name) : null);
                    Refresh();
                    Notify();
                };
                Session = session;
                Report?.LetIn(() => (opened.Host().System switch { HostSystem.Mac => WeeklyNote.System.Mac, HostSystem.Windows => WeeklyNote.System.Windows, _ => null }, opened.IsDirect()));
            }
        }
        // The person changed their mind; nothing to explain.
        catch (Exception error) when (isGivenUp || error is EngineException.Cancelled or EngineException.CodeRejected) { }
        // Removed after it was pressed.
        catch (EngineException.HostChanged) when (device.IsPaired && Peer(device) == null) { Problem = Gone(device); }
        // Without Windows Hello there is no key to open anything with.
        catch (EngineException.Platform error)
        {
            var isMissing = false;
            try { isMissing = !await AppModel.HasHello(); }
            catch (Exception) { }
            reason = isMissing ? OpeningProblem.CannotAsk : Words.Why(error);
            Problem = isMissing ? new Trouble(AppModel.SetUpHello, device.Id, device.Name, CanTryAgain: true) : new Trouble(Words.Why(error), device.Id, device.Name);
        }
        // It proved who it is and said it doesn't know this PC. Then pairing again is the only way in, so it shows up as new.
        // One on the account only has to hear of this PC.
        catch (EngineException.Denied error) when (error.reason == DenialReason.UnknownDevice && (!device.IsPaired || device.IsOwnPair))
        {
            reason = OpeningProblem.NotSignedInThere;
            Remove(device);
            Problem = Gone(device);
        }
        catch (Exception error) { reason = Words.Why(error); Problem = new(Words.Why(error), device.Id, device.Name); }
        (Opening, Question, CodeCheck, pin, code) = (null, null, null, null, null);
        attempt.Dispose();
        attempt = null;
        if (Session == null) { Pressed = null; Report?.Ends(reason); }
        Refresh();
        Notify();
    }

    public void Cancel()
    {
        isGivenUp = true;
        AnswerPin(new PinAnswer.Cancel());
        AnswerCode(false);
        attempt?.Cancel();
    }

    public void AnswerPin(PinAnswer answer)
    {
        if (pin == null) return;
        if (answer is PinAnswer.Pin) Report?.Answered();
        Stage = answer is PinAnswer.Pin ? OpeningStep.CheckingPin : OpeningStep.Reaching;
        Question = null;
        pin.TrySetResult(answer);
        pin = null;
        Notify();
    }

    public void AnswerCode(bool matches)
    {
        if (code == null) return;
        if (matches && CodeCheck is { } check && Pressed is { } pressed) Pressed = pressed with { Name = check.Host };
        saidYes = matches;
        CodeCheck = null;
        code.TrySetResult(matches);
        code = null;
        Refresh();
        Notify();
    }

    /// The engine asks on threads of its own. Its questions belong to one opening, and go away with it.
    sealed class Prompts(Viewer viewer) : ViewerPrompts
    {
        readonly Attempt? attempt = viewer.attempt;

        Task<T> Ask<T>(T no, Action<TaskCompletionSource<T>> show)
        {
            var answer = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
            var asked = viewer.Queue.TryEnqueue(() =>
            {
#if DEMO
                viewer.Asking?.Invoke();
#endif
                if (viewer.attempt != attempt || attempt == null || viewer.isGivenUp) { answer.TrySetResult(no); return; }
                show(answer);
                viewer.Notify();
            });
            if (!asked) answer.TrySetResult(no);
            return answer.Task;
        }

        public Task<PinAnswer> AskPin(string host, PinQuestion question) =>
            Ask<PinAnswer>(new PinAnswer.Cancel(), answer => (viewer.pin, viewer.Question, viewer.Stage) = (answer, question, OpeningStep.Pin));

        public Task<bool> ConfirmCode(string host, string code)
        {
#if DEMO
            host = viewer.Called ?? host;
#endif
            return Ask(false, answer => (viewer.code, viewer.CodeCheck) = (answer, (viewer.Pressed!.Name, host, code)));
        }
    }

    /// Hears about the session, also before there is something on the screen to tell.
    public sealed class Listener(DispatcherQueue queue) : SessionEvents
    {
        public RemoteSession? Session;
        bool isOver;
        string? early;
        (uint, uint, string) copied;
        Display[]? list;

        /// On the window's thread.
        public void Attach(RemoteSession session)
        {
            Session = session;
            if (early != null) session.Received(early);
            if (list != null) session.Listed(list);
            session.Files.Copied(copied.Item1, copied.Item2, copied.Item3);
            if (isOver) session.Lost();
        }

        void SessionEvents.Clipboard(string text) => queue.TryEnqueue(() => { if (Session == null) early = text; else Session.Received(text); });
        void SessionEvents.Displays(Display[] displays) => queue.TryEnqueue(() => { if (Session == null) list = displays; else Session.Listed(displays); });
        void SessionEvents.Preview(uint display, SmallPicture? picture) => queue.TryEnqueue(() => Session?.Pictures.Arrived(display, picture));
        void SessionEvents.FilesCopied(uint id, uint count, string name) => queue.TryEnqueue(() => { if (Session == null) copied = (id, count, name); else Session.Files.Copied(id, count, name); });
        void SessionEvents.FilesMoved(FileProgress progress) => queue.TryEnqueue(() => Session?.Files.Moved(progress));
        void SessionEvents.RoundTrip(double milliseconds) => queue.TryEnqueue(() => Session?.Measured(milliseconds));
        void SessionEvents.Ended() => queue.TryEnqueue(() => { if (Session == null) isOver = true; else Session.Lost(); });
    }
}
