using System.Collections.Immutable;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Tiptop;

/// Asks once whether this PC may say once a week how well Tiptop works, and after a yes counts that and sends it. The rules are in NOTE.md, and the same as in `WeeklyReport.swift`.
///
/// Before a yes only one number is kept, 0 to 3: how often a computer was opened. After a no, only that it was asked.
/// It only hears what happened with an opening. It decides nothing about one, nothing waits for it, and whatever goes wrong in here stays in here.
/// On the window's thread. It begins as if the app was away: nothing is sent before `Resume`.
///
/// `memory`: the file with what is there without a yes. `folder`: for everything after one, and for that alone. `send`: null in copies that nobody released, which never send. Then
/// nothing is called sent either. `replace`: puts a file in the place of another one. `everyMinute`: does something again and again, and gives back how to stop that.
/// `now`: in milliseconds. `clock`: seconds that don't pass while the PC sleeps. `random`: between two numbers.
sealed class WeeklyReport
{
    /// So many openings before the question.
    public const int Enough = 3;
    /// In seconds.
    const double Quiet = 60;

    /// A zero and a no aren't written, so that after a no there is nothing but that it was asked.
    sealed record Memory(bool WasAsked = false, int Opened = 0, bool IsOn = false);
    /// What was sent last, for the person to see. `On`: when.
    public sealed record Last(WeeklyNote Note, long On);
    /// When the report about that week goes out. `Left`: its moment passed while nobody had the app open, and so many seconds of it being open are still to wait. They go on the next time.
    sealed record Plan(int Week, long At, double? Left = null);
    /// Everything after a yes. In a folder of its own, and gone as a whole with a no.
    /// `Since`: in which week it was turned on. `Sent`: the last week that was sent, written down before it is. `Block`: the last block of four weeks whose first week with an opening was sent.
    sealed record Saved(int Since, ImmutableDictionary<int, NoteCount> Weeks, int? Sent = null, int? Block = null, Last? Shown = null, Plan? Next = null);

    /// The one that opens or is open. Only one can be.
    sealed class Current(long began, bool isCounted)
    {
        public readonly long Began = began;
        public bool IsCounted = isCounted;
        /// Windows Hello or the PIN was done then.
        public double? Answered;
        public WeeklyNote.System? System;
        public bool IsDirect = true, HasPicture;
        /// Until then its time is counted.
        public double Banked;
    }

    static readonly JsonSerializerOptions form = new()
    {
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingDefault, RespectNullableAnnotations = true, RespectRequiredConstructorParameters = true, Converters = { new JsonStringEnumConverter(allowIntegerValues: false) },
    };
    /// Here a zero counts, such as the first week, and so does what isn't there. Without all of it a file counts as damaged.
    static readonly JsonSerializerOptions whole = new(form) { DefaultIgnoreCondition = JsonIgnoreCondition.Never };

    readonly string memoryFile, folder;
    readonly Func<WeeklyNote.Version> version;
    readonly Func<string, Task>? send;
    readonly Func<string, string, bool> replace;
    readonly Func<Action, Action> everyMinute;
    readonly Func<long> now;
    readonly Func<double> clock;
    readonly Func<double, double, double> random;

    Memory memory = new();
    Saved? saved;
    Current? current;
    Action? timer;
    /// The app was opened or came back then. Null while it is away, and then nothing is ever sent.
    long? since;
    long looked;
    (bool, Last?, bool, bool) told;

    public bool IsOn => saved != null;
    public Last? Newest => saved?.Shown;
    /// The question is on the screen.
    public bool IsAsking { get; private set; }
    /// The question may come as soon as nothing else is going on. Once in the life of this copy of the app.
    public bool IsDue => !memory.WasAsked && memory.Opened >= Enough;
    /// One of these four became another.
    public event Action? Changed;

    string File => Path.Combine(folder, "week.json");

    public WeeklyReport(string memory, string folder, Func<WeeklyNote.Version> version, Func<string, Task>? send, Func<string, string, bool> replace, Func<Action, Action> everyMinute, Func<long> now, Func<double> clock, Func<double, double, double>? random = null)
    {
        (memoryFile, this.folder, this.version, this.send, this.replace, this.everyMinute, this.now, this.clock) = (memory, folder, version, send, replace, everyMinute, now, clock);
        this.random = random ?? ((from, to) => from + (to - from) * Random.Shared.NextDouble());
        // Without an answer to read, such as in a damaged file, it is as if there was a no: better never asked than asked twice.
        try { if (System.IO.File.Exists(memoryFile)) this.memory = JsonSerializer.Deserialize<Memory>(System.IO.File.ReadAllBytes(memoryFile), form) ?? throw new JsonException(); }
        catch (Exception) { this.memory = new(WasAsked: true); }
        // Both have to say yes.
        if (this.memory.IsOn) Quietly(() => saved = Read());
        if (saved == null) Quietly(Forget);
        told = Now;
    }

    void Quietly(Action work)
    {
        try { work(); } catch (Exception) { }
        Tell();
    }

    (bool, Last?, bool, bool) Now => (IsOn, Newest, IsAsking, IsDue);
    void Tell()
    {
        if (told == Now) return;
        told = Now;
        try { Changed?.Invoke(); } catch (Exception) { }
    }

    // MARK: The answer

    /// The question comes up. From now on it was asked, whatever happens to it.
    public void Ask() => Quietly(() =>
    {
        if (!IsDue || IsAsking) return;
        Remember(new(WasAsked: true, IsOn: IsOn));
        IsAsking = true;
    });
    public void Answer(bool yes)
    {
        if (!IsAsking) return;
        IsAsking = false;
        Set(yes);
    }

    /// The switch in Settings.
    public void Set(bool on) => Quietly(() =>
    {
        if (!memory.WasAsked || memory.Opened > 0) Remember(new(WasAsked: true, IsOn: IsOn));
        if (on == IsOn) return;
        if (!on) { Forget(); return; }
        var fresh = new Saved(NoteWeek.Number(now()), ImmutableDictionary<int, NoteCount>.Empty);
        // Where nothing can be kept, nothing can be counted.
        if (!Keep(fresh, isSure: true)) return;
        if (!Remember(memory with { IsOn = true })) { Forget(); return; }
        saved = fresh;
        Tick();
    });

    void Forget()
    {
        timer?.Invoke();
        (timer, saved) = (null, null);
        if (current != null) current.IsCounted = false;
        // This alone is a no already, should the folder stay. And without the folder there is no yes either.
        if (memory.IsOn) Remember(memory with { IsOn = false });
        if (Directory.Exists(folder)) Directory.Delete(folder, recursive: true);
    }

    bool Remember(Memory next)
    {
        memory = next;
        return Write(memoryFile, next, form, isSure: true);
    }
    bool Keep(Saved next, bool isSure = false) => Write(File, next, whole, isSure);

    /// `isSure`: it is on the disk when this comes back, also if the PC loses its power then.
    bool Write<T>(string file, T what, JsonSerializerOptions form, bool isSure)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            var next = file + ".new";
            using (var stream = System.IO.File.Create(next))
            {
                JsonSerializer.Serialize(stream, what, form);
                if (isSure) stream.Flush(flushToDisk: true);
            }
            return replace(next, file);
        }
        catch (Exception) { return false; }
    }

    Saved? Read()
    {
        var read = JsonSerializer.Deserialize<Saved>(System.IO.File.ReadAllBytes(File), whole);
        // What can't be shown is damaged, and must not be found out by the page that shows it.
        if (read?.Shown is { } last) _ = (last.Note.Rows, last.Note.Json(), WeeklyNote.Day(last.On));
        return read;
    }

    // MARK: What happens with an opening

    /// A computer of the owner's own was pressed. Not for pairing.
    public void Begins() => Quietly(() =>
    {
        current = null;
        var began = now();
        current = new(began, saved is { } all && (all.Weeks.GetValueOrDefault(NoteWeek.Number(began))?.Opened ?? 0) < NoteCount.Most);
    });
    /// Windows Hello or the PIN is done. The last time counts.
    public void Answered() => Quietly(() => { if (current is { } one) one.Answered = clock(); });
    /// It let this PC in.
    public void LetIn(Func<(WeeklyNote.System? System, bool IsDirect)> way) => Quietly(() => { if (current is { } one) (one.System, one.IsDirect) = way(); });

    /// Its first picture is on the screen. So the opening worked.
    public void ShowsPicture() => Quietly(() =>
    {
        if (current is not { HasPicture: false } one) return;
        var time = clock();
        (one.HasPicture, one.Banked) = (true, time);
        if (!memory.WasAsked && memory.Opened < Enough) Remember(memory with { Opened = memory.Opened + 1 });
        Count(week => week with
        {
            Opened = week.Opened + 1, Worked = week.Worked + 1, Pictures = one.Answered is { } from ? OneMore(week.Pictures, WeeklyNote.After(time - from)) : week.Pictures,
            Home = week.Home + (one.IsDirect ? 1 : 0), Internet = week.Internet + (one.IsDirect ? 0 : 1), Days = week.Days.Add(NoteWeek.DayOf(one.Began)), Computers = one.System is { } system ? week.Computers.Add(system) : week.Computers,
        });
    });

    /// Something was used in the open computer.
    public void Uses(WeeklyNote.Use what) => Quietly(() =>
    {
        if (current is { HasPicture: true, IsCounted: true } one && saved?.Weeks.GetValueOrDefault(NoteWeek.Number(one.Began))?.Used.Contains(what) == false) Count(week => week with { Used = week.Used.Add(what) });
    });

    /// It didn't open, or is closed again. Null: the person here did that, or there is nothing to say about it.
    public void Ends(OpeningProblem? problem) => Quietly(() =>
    {
        if (current is not { } one) return;
        try
        {
            if (one.HasPicture)
            {
                var (time, isLost) = (Time(), problem is OpeningProblem.Ended or OpeningProblem.StoppedAnswering);
                Count(week => week with { Seconds = week.Seconds + time, Lost = week.Lost + (isLost ? 1 : 0) });
            }
            else if (problem is { } what && WeeklyNote.Why(what) is { } reason) Count(week => week with { Opened = week.Opened + 1, Failed = OneMore(week.Failed, reason) });
        }
        finally { current = null; }
    });

    static ImmutableDictionary<T, int> OneMore<T>(ImmutableDictionary<T, int> all, T what) where T : notnull => all.SetItem(what, all.GetValueOrDefault(what) + 1);

    /// Since it was counted last.
    double Time()
    {
        if (current is not { HasPicture: true } one) return 0;
        var time = clock();
        var passed = Math.Max(0, time - one.Banked);
        one.Banked = time;
        return passed;
    }

    /// All of an opening belongs to the week it began in. Once that was sent, the rest is lost.
    void Count(Func<NoteCount, NoteCount> change)
    {
        if (current is not { IsCounted: true } one || saved is not { } before) return;
        var week = NoteWeek.Number(one.Began);
        if (week < 0 || week <= (before.Sent ?? -1) || week < NoteWeek.Number(now()) - 1) return;
        Change(before with { Weeks = before.Weeks.SetItem(week, change(before.Weeks.GetValueOrDefault(week) ?? new())) });
    }
    void Change(Saved next) { saved = next; Keep(next); }

    // MARK: Sending

    /// Right when the app opens or comes back, the same internet address also signs in to the account. Nobody may be able to match the two.
    Plan Soon(Plan plan)
    {
        var left = Math.Max(Quiet, plan.Left ?? random(Quiet, 10 * Quiet));
        return new(plan.Week, now() + (long)(left * 1000), left);
    }

    /// The app was left.
    public void Pause() => Quietly(() =>
    {
        if (since == null) return;
        since = null;
        timer?.Invoke();
        timer = null;
        Bank();
        if (saved is { Next: { Left: not null } plan } next) Change(next with { Next = plan with { Left = Math.Max(0, (plan.At - now()) / 1000.0) } });
    });
    /// It is on the screen again. Does nothing without a `Pause` before.
    public void Resume() => Quietly(() =>
    {
        if (since != null) return;
        Begin();
        if (IsOn) Tick();
    });
    /// From now on the app is open. What is left goes on, and a moment that passed meanwhile becomes a later one.
    void Begin()
    {
        var time = now();
        (since, looked) = (time, time);
        if (saved is { Next: { } plan } next && (plan.Left != null || plan.At <= time)) saved = next with { Next = Soon(plan) };
    }

    void Tick()
    {
        timer?.Invoke();
        timer = since != null ? everyMinute(Look) : null;
    }

    /// So that little is missing when the app ends without a word.
    void Bank()
    {
        if (current is not { HasPicture: true }) return;
        var time = Time();
        Count(week => week with { Seconds = week.Seconds + time });
    }

    /// Once a minute while it is on and the app is open.
    public void Look() => Quietly(() =>
    {
        if (!IsOn || since == null) return;
        // It stood still, and nobody said so.
        if (Math.Abs(now() - looked) > 2 * 60_000) Begin();
        var time = now();
        looked = time;
        Bank();
        if (saved is not { } before) return;
        var over = NoteWeek.Number(time) - 1;
        // Too late for these.
        var old = before.Weeks.Keys.Where(week => week < over).ToArray();
        var next = old.Length == 0 ? before : before with { Weeks = before.Weeks.RemoveRange(old) };
        if (send != null && over >= Math.Max(0, next.Since) && over > (next.Sent ?? -1))
        {
            if (next.Next is not { } plan || plan.Week != over)
            {
                var moment = new Plan(over, NoteWeek.Start(over + 1) + (long)(random(0, 2 * NoteWeek.Day / 1000.0 - 1) * 1000));
                next = next with { Next = moment.At > time ? moment : Soon(moment) };
            }
            else if (plan.At > time) { if (plan.Left != null) next = next with { Next = plan with { Left = (plan.At - time) / 1000.0 } }; }
            else if (time - since >= Quiet * 1000) { Send(send, over, next); return; }
        }
        if (next != before) Change(next);
    });

    void Send(Func<string, Task> send, int week, Saved before)
    {
        var block = NoteWeek.Block(week);
        var note = (before.Weeks.GetValueOrDefault(week) ?? new()).Note(week, version(), isFirst: before.Sent == null, isFirstInBlock: before.Block != block);
        var next = before with { Weeks = before.Weeks.Remove(week), Sent = week, Next = null, Shown = new(note, now()), Block = note.IsFirstInBlock ? block : before.Block };
        // First written down as sent, and never tried again. If that can't be written down, it doesn't go out.
        var text = note.Json();
        if (!Keep(next, isSure: true)) return;
        saved = next;
        _ = Go();
        async Task Go() { try { await send(text); } catch (Exception) { } }
    }

#if DEMO
    /// For the pictures: as if this went out on the Monday after that week.
    public void PretendSent(int week, NoteCount count) => Quietly(() =>
    {
        Set(true);
        Change(saved! with { Sent = week, Shown = new(count.Note(week, WeeklyNote.Version.Newest, isFirst: false, isFirstInBlock: false), NoteWeek.Start(week + 1) + NoteWeek.Day / 2) });
    });
#endif
}
