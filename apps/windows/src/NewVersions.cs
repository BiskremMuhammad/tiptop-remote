namespace Tiptop;

/// Why a new version didn't come.
enum UpdateTrouble { Offline, Failed, Unsafe }
sealed class UpdateFailed(UpdateTrouble why) : Exception { public UpdateTrouble Why => why; }
enum Afterwards { Opens, OpensQuietly, StaysClosed }

/// What the engine does for `NewVersions`. All of it throws `UpdateFailed` only.
interface IVersions { Task<INewer?> Look(uint highest); }
interface INewer
{
    string Name { get; }
    uint Build { get; }
    /// `percent` may come on any thread.
    Task<ILoaded> Load(Action<int> percent);
    void Stop();
}
interface ILoaded : IDisposable { void Start(Afterwards after); }

/// What is kept about it after a restart.
sealed class UpdateNotes
{
    /// The highest build that was ever found. Nothing older counts after that.
    public uint Highest { get; set; }
    /// This one was tried, or somebody called it off.
    public uint Tried { get; set; }
    public long TriedAt { get; set; }
    public int Times { get; set; }
}

enum UpdateStep { Quiet, Checking, UpToDate, Found, Downloading, Preparing, Ready, Offline, Failed, Unsafe }

/// New versions of a copy that no store brings. The same rules as on a Mac: it looks about once an hour, and puts one in when nobody is connected
/// and nobody is at this PC. While somebody is connected it looks too and says that there is one, but by itself it loads nothing. The signature, the file and "never an older one" are the engine's. Everything here is on the window's thread.
/// `isBusy`: somebody uses a computer through this app, or is in the middle of something. `idle`: nobody touched this PC for so long. `save`: keeps
/// the notes. `quit`: ends the app. `then`: does something on the window's thread. `seconds`: the time.
sealed class NewVersions(IVersions versions, UpdateNotes notes, Func<bool> byItself, Func<bool> isBusy, Func<TimeSpan> idle, Func<bool> isInFront, Func<bool> save, Action quit, Action<Action> then, Func<long> seconds)
{
    const long Hour = 60 * 60, Day = 24 * Hour, Pause = 10 * 60;
    public static readonly TimeSpan Away = TimeSpan.FromMinutes(10);

    INewer? found;
    ILoaded? loaded;
    bool isLooking, isLoading, isStopped, isStarted;
    /// It found one by itself while somebody was connected, and loads it afterwards.
    bool isLeft;
    /// When it may look again by itself, when it last did, and when it last heard what the newest one is.
    long next, looked = -Pause, heardAt, upToDateAt;

    public event Action? Changed;
    public UpdateStep Step { get; private set; }
    public int Percent { get; private set; }
    /// "Restart Tiptop" was pressed while somebody was connected.
    public bool IsWaiting { get; private set; }
    /// There is a newer one, and it isn't in yet. For the dot.
    public bool HasNewer => found != null;
    /// The last look found nothing newer. False before the first one. One that failed says nothing, so it stays as it was.
    public bool IsNewest { get; private set; }

    public string Words => IsWaiting ? "Waits until nobody is connected" : StepWords;
    /// Also while it waits, for the menu near the clock.
    public string StepWords => Step switch
    {
        UpdateStep.Checking => "Checking…",
        UpdateStep.UpToDate => "Up to date",
        UpdateStep.Found => $"{found?.Name} is here",
        UpdateStep.Downloading => $"Downloading {found?.Name}, {Percent}%",
        UpdateStep.Preparing => $"Preparing {found?.Name}…",
        UpdateStep.Ready => $"{found?.Name} is ready",
        UpdateStep.Offline => "No internet",
        UpdateStep.Failed => "The update didn’t work",
        UpdateStep.Unsafe => "The update wasn’t safe, so Tiptop left it out",
        _ => "",
    };
    /// The same without the percent, so that a screen reader says each step once.
    public string Said => Step == UpdateStep.Downloading && !IsWaiting ? $"Downloading {found?.Name}" : Words;
    public bool IsProblem => !IsWaiting && Step is UpdateStep.Offline or UpdateStep.Failed or UpdateStep.Unsafe;
    /// Null: it turns, and nothing can be pressed.
    public string? Button => IsWaiting ? null : Step switch
    {
        UpdateStep.Checking or UpdateStep.Preparing => null,
        UpdateStep.Found => "Update",
        UpdateStep.Downloading => "Cancel",
        UpdateStep.Ready => "Restart Tiptop",
        UpdateStep.Offline or UpdateStep.Failed or UpdateStep.Unsafe => "Try again",
        _ => "Check for updates",
    };

    void Show(UpdateStep step)
    {
        if (Step == step) return;
        Step = step;
        Changed?.Invoke();
    }

    /// The button in Help.
    public Task Press()
    {
        switch (Step)
        {
            case UpdateStep.Downloading:
                isStopped = true;
                found?.Stop();
                return Task.CompletedTask;
            case UpdateStep.Ready:
                if (!isBusy()) { PutIn(Afterwards.Opens); return Task.CompletedTask; }
                IsWaiting = true;
                Changed?.Invoke();
                return Task.CompletedTask;
            case UpdateStep.Found: return Load(true);
            case UpdateStep.Offline or UpdateStep.Failed or UpdateStep.Unsafe when found != null: return Load(true);
            case UpdateStep.Checking or UpdateStep.Preparing: return Task.CompletedTask;
            default: return Look(true);
        }
    }

    /// Once a minute, and every two seconds while it waits.
    public async Task Tick()
    {
        if (Step == UpdateStep.UpToDate && seconds() - upToDateAt >= Hour) Show(UpdateStep.Quiet);
        if (isStarted) return;
        var isFree = !isBusy();
        if (isFree && loaded != null)
        {
            if (IsWaiting) { PutIn(Afterwards.Opens); return; }
            if (byItself() && !WasTried && idle() >= Away)
            {
                if (IsFresh) PutIn(isInFront() ? Afterwards.Opens : Afterwards.OpensQuietly);
                else await Look(false);
                return;
            }
        }
        // Or somebody put the clock back.
        if (isFree && isLeft || seconds() >= next || seconds() < looked) await Look(false);
    }

    /// This PC may have slept for days, and the one that is ready may have been taken back since. So by itself only what was the newest within the last hour goes in.
    bool IsFresh => seconds() - heardAt is >= 0 and < Hour;

    /// The window came to the front, or this PC woke up.
    public Task Wake() => Look(false);

    /// The person ends the app. Then nothing is cut off by it.
    public void Quits() { if (loaded != null && byItself() && !WasTried && IsFresh) PutIn(Afterwards.StaysClosed, isEnding: true); }

    async Task Look(bool byHand)
    {
        if (isLooking || isLoading || !byHand && seconds() - looked is >= 0 and < Pause) return;
        (isLooking, isLeft) = (true, false);
        looked = seconds();
        next = looked + Random.Shared.NextInt64(45 * 60, Hour);
        // A short look shows nothing in between.
        var isOver = new CancellationTokenSource();
        if (byHand) _ = Task.Delay(1000, isOver.Token).ContinueWith(_ => then(() => { if (!isOver.IsCancellationRequested) Show(UpdateStep.Checking); }), TaskContinuationOptions.OnlyOnRanToCompletion);
        try
        {
            var newest = await versions.Look(notes.Highest);
            isOver.Cancel();
            heardAt = seconds();
            IsNewest = newest == null;
            if (newest == null)
            {
                // Also when the one that was here was taken back.
                Forget();
                upToDateAt = seconds();
                Show(UpdateStep.UpToDate);
                return;
            }
            if (found?.Build == newest.Build && loaded != null) { Show(UpdateStep.Ready); return; }
            Forget();
            found = newest;
            if (newest.Build > notes.Highest) { notes.Highest = newest.Build; save(); }
            Step = UpdateStep.Found;
            Changed?.Invoke();
        }
        catch (UpdateFailed failed)
        {
            isOver.Cancel();
            // Nobody asked, so nothing is said, and the next look is soon enough.
            if (byHand) Show(Problem(failed));
            return;
        }
        finally { isLooking = false; }
        if (!byItself() || !byHand && WasTried) return;
        isLeft = !byHand && isBusy();
        if (!isLeft) await Load(byHand);
    }

    async Task Load(bool byHand)
    {
        if (isLoading || found is not { } one) return;
        (isLoading, isStopped, Percent) = (true, false, 0);
        // Somebody wants it now, whatever happened before.
        if (byHand && notes.Tried == one.Build) notes.Tried = 0;
        Step = UpdateStep.Downloading;
        Changed?.Invoke();
        try
        {
            var got = await one.Load(percent => then(() => Heard(percent)));
            if (isStopped) { got.Dispose(); throw new UpdateFailed(UpdateTrouble.Failed); }
            loaded = got;
            Show(UpdateStep.Ready);
        }
        catch (UpdateFailed failed)
        {
            // A network that comes and goes is no reason to leave it.
            if (isStopped || failed.Why != UpdateTrouble.Offline) Note(one.Build);
            Show(isStopped || !byHand ? UpdateStep.Found : Problem(failed));
        }
        finally { isLoading = false; }
    }

    void Heard(int percent)
    {
        if (!isLoading || Step != UpdateStep.Downloading) return;
        Percent = percent;
        if (percent >= 100) Step = UpdateStep.Preparing;
        Changed?.Invoke();
    }

    /// Starts the installer and ends the app.
    void PutIn(Afterwards after, bool isEnding = false)
    {
        // Somebody may have connected since the question.
        if (isStarted || loaded is not { } ready || found is not { } one || !isEnding && isBusy()) return;
        // Without the note it would try a version that doesn't go in all day.
        if (!Note(one.Build)) { Fail(UpdateStep.Failed); return; }
        try { ready.Start(after); }
        catch (UpdateFailed failed) { Fail(Problem(failed)); return; }
        isStarted = true;
        if (!isEnding) quit();
    }

    void Fail(UpdateStep step)
    {
        loaded?.Dispose();
        (loaded, IsWaiting) = (null, false);
        Show(step);
    }

    void Forget()
    {
        loaded?.Dispose();
        (found, loaded, IsWaiting) = (null, null, false);
    }

    static UpdateStep Problem(UpdateFailed failed) => failed.Why switch { UpdateTrouble.Offline => UpdateStep.Offline, UpdateTrouble.Unsafe => UpdateStep.Unsafe, _ => UpdateStep.Failed };

    /// By itself the same one is tried once a day, and three times at most.
    bool WasTried => found?.Build == notes.Tried && (notes.Times >= 3 || seconds() - notes.TriedAt is >= 0 and < Day);

    bool Note(uint build)
    {
        notes.Times = notes.Tried == build ? notes.Times + 1 : 1;
        (notes.Tried, notes.TriedAt) = (build, seconds());
        return save();
    }
}
