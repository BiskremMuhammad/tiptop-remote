using System.Collections.Immutable;
using System.Runtime.CompilerServices;
using System.Text.Json.Nodes;
using Tiptop;
using static Tiptop.WeeklyNote;

/// A PC with a time of its own. Nothing here reaches a server.
sealed class ReportPc
{
    const long Hour = 60 * 60 * 1000;
    readonly string parent = Directory.CreateTempSubdirectory("report").FullName;
    public string Memory => Path.Combine(parent, "report.json");
    public string Folder => Path.Combine(parent, "Report");
    public string Week => Path.Combine(Folder, "week.json");
    public long Now = NoteWeek.Start(0) + Hour;
    public double Clock;
    public WeeklyNote.Version Version = WeeklyNote.Version.Newest;
    /// What `random` answers, between its two ends.
    public double Chance = 0.5;
    /// Everything it needs fails from now on.
    public bool Breaks;
    /// Written as the engine gets them.
    public readonly List<string> Raw = [];
    public int Timers;
    public WeeklyReport Report;
    public ReportPc() => Report = Start();
    public JsonObject[] Sent => [.. Raw.Select(one => JsonNode.Parse(one)!.AsObject())];
    public string Kept => File.Exists(Memory) ? File.ReadAllText(Memory) : "";

    public WeeklyReport Start(bool sends = true)
    {
        T Or<T>(T what) => Breaks ? throw new IOException("gone") : what;
        var report = new WeeklyReport(Memory, Folder, () => Version, sends ? note => { Raw.Add(note); return Task.FromException(new IOException("no answer")); } : null,
            (from, to) => { File.Move(from, to, overwrite: true); return true; }, _ => { Timers++; return () => Timers--; }, () => Or(Now), () => Or(Clock), (from, to) => from + (to - from) * Chance);
        report.Resume();
        return report;
    }
    public void Pass(double seconds) { Now += (long)(seconds * 1000); Clock += seconds; }
    /// Opens one, stays for `minutes` and leaves.
    public void Open(double minutes = 10, double wait = 1.5, WeeklyNote.System? system = WeeklyNote.System.Mac, bool isDirect = true, Use[]? uses = null, OpeningProblem? ends = null)
    {
        Report.Begins();
        Pass(20);
        Report.Answered();
        Report.LetIn(() => (system, isDirect));
        Pass(wait);
        Report.ShowsPicture();
        foreach (var use in uses ?? []) Report.Uses(use);
        Pass(minutes * 60);
        Report.Ends(ends);
    }
    public void Fail(OpeningProblem? problem) { Report.Begins(); Report.Ends(problem); }
    /// On to the moment in the week after `week` at which its report goes out.
    public void GoOut(int week)
    {
        foreach (var at in (long[])[0, NoteWeek.Day - 60_000, NoteWeek.Day]) { Now = NoteWeek.Start(week + 1) + at; Report.Look(); }
    }
    /// The app stays open, and looks once a minute.
    public void Stay(int minutes) { for (var i = 0; i < minutes; i++) { Pass(60); Report.Look(); } }
    public void Times(int many, Action work) { for (var i = 0; i < many; i++) work(); }
    public static ReportPc On() { var pc = new ReportPc(); pc.Report.Set(true); return pc; }
}

/// NOTE.md: what is counted, what goes out and when, and that nothing does without a yes. The same as `WeeklyReportTests.swift`.
static class WeeklyReportTests
{
    const long Day = NoteWeek.Day;

    static void Same<T>(T wanted, T got, [CallerArgumentExpression(nameof(got))] string what = "") { if (!Equals(wanted, got)) throw new Exception($"{what}: wanted {wanted}, got {got}"); }
    static void Must(bool isSo, [CallerArgumentExpression(nameof(isSo))] string what = "") { if (!isSo) throw new Exception(what); }
    static void SameJson(JsonNode wanted, JsonNode got) { if (!JsonNode.DeepEquals(wanted, got)) throw new Exception($"wanted {wanted.ToJsonString()}, got {got.ToJsonString()}"); }
    static int Number(JsonObject note, string name) => note[name]!.GetValue<int>();
    static string Text(JsonObject note, string name) => note[name]!.GetValue<string>();
    static JsonObject Examples([CallerFilePath] string here = "") => JsonNode.Parse(File.ReadAllText(Path.Combine(Path.GetDirectoryName(here)!, "../../../packages/protocol/vectors/note-v1.json")))!.AsObject();
    const string Asked = """{"WasAsked":true}""";

    public static readonly (string Name, Action Work)[] All =
    [
        ("the question comes once, after the third opening", () =>
        {
            var pc = new ReportPc();
            pc.Fail(OpeningProblem.NoAnswer); pc.Fail(null);
            pc.Open(); pc.Open();
            Must(!pc.Report.IsDue);
            pc.Report.Ask();
            Must(!pc.Report.IsAsking);
            Same("""{"Opened":2}""", pc.Kept);
            pc.Open();
            Must(pc.Report.IsDue && pc.Start().IsDue);
            pc.Report.Ask();
            Must(pc.Report is { IsAsking: true, IsDue: false, IsOn: false });
            // Also when the app ends before there is an answer.
            Must(pc.Start() is { IsDue: false, IsOn: false });
            Same(0, pc.Timers);
        }),
        ("a no is for good and keeps nothing", () =>
        {
            var pc = new ReportPc();
            pc.Times(3, () => pc.Open());
            Must(!Directory.Exists(pc.Folder));
            pc.Report.Ask(); pc.Report.Answer(false);
            Must(pc.Report is { IsAsking: false, IsOn: false });
            pc.Times(5, () => pc.Open());
            Must(!pc.Report.IsDue && !pc.Start().IsDue);
            pc.GoOut(0);
            Must(pc.Raw.Count == 0 && !Directory.Exists(pc.Folder));
            Same(Asked, pc.Kept);
        }),
        ("whoever turns it on in Settings is not asked", () =>
        {
            var pc = ReportPc.On();
            pc.Times(4, () => pc.Open());
            Must(pc.Report is { IsOn: true, IsDue: false });
            pc.Report.Set(false);
            pc.Times(4, () => pc.Open());
            Must(!pc.Report.IsDue);
            Same(Asked, pc.Kept);
        }),
        ("what the app shows is told when it changes, and only then", () =>
        {
            var pc = new ReportPc();
            var told = 0;
            pc.Report.Changed += () => { told++; throw new InvalidOperationException("a fault on the screen stays there"); };
            pc.Open(); pc.Open();
            Same(0, told);
            pc.Open();
            Same(1, told);
            pc.Report.Ask(); Same(2, told);
            pc.Report.Answer(true);
            Must(pc.Report.IsOn && told is 3 or 4);
            told = 0;
            pc.Open(); pc.Stay(3);
            Same(0, told);
            pc.GoOut(0);
            Same(1, told);
        }),
        ("it counts from the yes on", () =>
        {
            var pc = new ReportPc();
            pc.Times(3, () => pc.Open());
            pc.Report.Ask(); pc.Report.Answer(true);
            pc.Open(25, uses: [Use.Clipboard, Use.Zoom]);
            pc.Pass(Day / 1000.0);
            pc.Open(30, system: WeeklyNote.System.Windows, isDirect: false);
            pc.Open(30, 0.3, WeeklyNote.System.Windows, ends: OpeningProblem.StoppedAnswering);
            foreach (var problem in (OpeningProblem?[])[OpeningProblem.NoAnswer, OpeningProblem.PinLocked, null, OpeningProblem.Unused]) pc.Fail(problem);
            pc.GoOut(0);
            SameJson(JsonNode.Parse("""
                {"note":1,"week":"2027-01-04","kind":"windows","app":"newest","opened":5,"worked":3,"lost":1,"failed":{"noAnswer":1,"line":0,"notAllowed":0,"noPicture":0,"pin":1,"version":0,"other":0},"picture":"1to2","minutes":85,"days":2,
                "line":"home","computers":{"mac":true,"windows":true},"used":{"clipboard":true,"files":false,"secondDisplay":false,"keyMapping":false,"zoom":true},"firstNote":true,"firstInBlock":true}
                """)!, pc.Sent.Single());
            SameJson(pc.Sent.Single(), JsonNode.Parse(pc.Report.Newest!.Note.Json())!);
            // After a restart it says the same.
            var again = pc.Start().Newest!;
            Same(pc.Raw.Single(), again.Note.Json());
            Same(string.Join('|', pc.Report.Newest.Note.Rows), string.Join('|', again.Note.Rows));
            Same(pc.Report.Newest.On, again.On);
        }),
        ("the time begins with the last answer", () =>
        {
            var pc = ReportPc.On();
            pc.Report.Begins();
            // A wrong PIN first.
            pc.Report.Answered(); pc.Pass(30); pc.Report.Answered(); pc.Pass(0.5);
            pc.Report.ShowsPicture(); pc.Report.Ends(null);
            pc.GoOut(0);
            Same("under1", Text(pc.Sent.Single(), "picture"));
        }),
        ("a tie is the slower one and both", () =>
        {
            var note = new NoteCount { Opened = 4, Worked = 4, Pictures = new NoteCount().Pictures.Add(Picture.Under1, 2).Add(Picture.To5, 2), Days = [1], Home = 2, Internet = 2 }.Note(0, WeeklyNote.Version.Unknown, false, false);
            Same((Picture.To5, Line.Both), (note.Usual!.Value, note.Way!.Value));
            Same("Under1 To2 To5 Over5", string.Join(' ', ((double[])[0.99, 1, 2, 5]).Select(After)));
        }),
        ("every problem has its place in the table of NOTE.md", () =>
        {
            var places = string.Join("; ", Enum.GetValues<OpeningProblem>().GroupBy(Why).OrderBy(one => one.Key?.ToString(), StringComparer.Ordinal).Select(one => $"{one.Key}: {string.Join(' ', one.Select(problem => $"{problem}").Order(StringComparer.Ordinal))}"));
            Same(": AlreadyKnown NotAdding OtherAnswered Unused; Line: Ended EndedTooSoon NoInternet StoppedAnswering; NoAnswer: NoAnswer NotRunning; NoPicture: NoPicture PictureNotAllowed; NotAllowed: NotSignedInThere SaidNo; "
                + "Other: Broken Failed KeyRefused NotProved NotSaved OtherOne OwnKey TooManyTries TookTooLong; Pin: CannotAsk NoPinThere PinChanged PinLocked; Version: OtherVersion", places);
        }),
        ("lost is only after the picture, and never by closing it here", () =>
        {
            var pc = ReportPc.On();
            foreach (var end in (OpeningProblem?[])[OpeningProblem.Ended, null, OpeningProblem.Unused, OpeningProblem.NoPicture]) pc.Open(ends: end);
            pc.Fail(OpeningProblem.Ended);
            pc.GoOut(0);
            var note = pc.Sent.Single();
            Same((4, 1, 5, 1, 0), (Number(note, "worked"), Number(note, "lost"), Number(note, "opened"), Number(note["failed"]!.AsObject(), "line"), Number(note["failed"]!.AsObject(), "noPicture")));
        }),
        ("it stops after a hundred, and the time has an end", () =>
        {
            var pc = ReportPc.On();
            pc.Times(99, () => pc.Open(31));
            pc.Fail(OpeningProblem.NoAnswer);
            pc.Open(500, system: WeeklyNote.System.Windows); pc.Fail(OpeningProblem.NoAnswer);
            pc.GoOut(0);
            var note = pc.Sent.Single();
            Same((100, 99, 1, 3000), (Number(note, "opened"), Number(note, "worked"), Number(note["failed"]!.AsObject(), "noAnswer"), Number(note, "minutes")));
            Same("""{"mac":true,"windows":false}""", note["computers"]!.ToJsonString());
        }),
        ("an opening belongs to the week it began in", () =>
        {
            var pc = ReportPc.On();
            pc.Now = NoteWeek.Start(1) - 10_000;
            pc.Report.Begins(); pc.Pass(20); pc.Report.ShowsPicture(); pc.Pass(600);
            // It still runs when the report goes out. Up to then it counts, and the rest is lost.
            pc.Clock += 3000;
            pc.GoOut(0);
            pc.Pass(6000);
            pc.Report.Look(); pc.Report.Ends(OpeningProblem.Ended);
            pc.GoOut(1);
            Same("1 60 1 0, 0 0 0 0", string.Join(", ", pc.Sent.Select(note => string.Join(' ', ((string[])["worked", "minutes", "days", "lost"]).Select(name => Number(note, name))))));
        }),
        ("a week without an opening is sent too, and has no nulls", () =>
        {
            var pc = ReportPc.On();
            pc.Version = WeeklyNote.Version.Unknown;
            pc.GoOut(0);
            // The example is without uses, which this app always tells.
            var wanted = JsonNode.Parse(Examples()["taken"]![1]!["note"]!.GetValue<string>())!;
            wanted["kind"] = "windows";
            wanted["used"] = JsonNode.Parse("""{"clipboard":false,"files":false,"secondDisplay":false,"keyMapping":false,"zoom":false}""");
            SameJson(wanted, pc.Sent.Single());
            Must(!pc.Raw.Single().Contains("null"));
        }),
        ("it has the form of the examples", () =>
        {
            // This app never says `rougher` or `dictation`.
            var wanted = JsonNode.Parse(Examples()["taken"]![0]!["note"]!.GetValue<string>())!.AsObject();
            wanted["kind"] = "windows";
            wanted.Remove("rougher"); wanted["used"]!.AsObject().Remove("dictation");
            var count = new NoteCount
            {
                Opened = 9, Worked = 7, Lost = 1, Failed = new NoteCount().Failed.Add(Reason.NoAnswer, 1).Add(Reason.Pin, 1), Pictures = new NoteCount().Pictures.Add(Picture.To2, 7), Seconds = 85 * 60, Days = [0, 1, 2, 5], Home = 7,
                Computers = [WeeklyNote.System.Mac], Used = [Use.Clipboard, Use.Zoom],
            };
            var note = count.Note(0, WeeklyNote.Version.Newest, wanted["firstNote"]!.GetValue<bool>(), wanted["firstInBlock"]!.GetValue<bool>());
            SameJson(wanted, JsonNode.Parse(note.Json())!);
            Must(global::System.Text.Encoding.UTF8.GetByteCount(note.Json()) <= 1024);
            foreach (var week in Examples()["weeks"]!.AsArray()) Same(week!["week"]!.GetValue<string>(), NoteWeek.Name(NoteWeek.Number(week["at"]!.GetValue<long>() * 1000) - 1));
        }),
        ("it goes out once, at its moment, and is marked before", () =>
        {
            var pc = ReportPc.On();
            pc.Open();
            foreach (var hours in (int[])[0, 23]) { pc.Now = NoteWeek.Start(1) + hours * 60 * 60 * 1000L; pc.Report.Look(); }
            Same(0, pc.Raw.Count);
            // Its way ends without an answer: it was sent all the same.
            pc.GoOut(0);
            Same(1, pc.Raw.Count);
            Must(File.ReadAllText(pc.Week).Contains("\"Sent\":0"));
            pc.Report = pc.Start();
            Must(pc.Report.Newest != null);
            pc.Times(5, () => { pc.Pass(3600); pc.Report.Look(); });
            Same(1, pc.Raw.Count);
            pc.GoOut(1);
            Same("2027-01-04 2027-01-11", string.Join(' ', pc.Sent.Select(note => Text(note, "week"))));
        }),
        ("with the app closed then, it goes out soon after it opens", () =>
        {
            var pc = ReportPc.On();
            pc.Open();
            pc.Now = NoteWeek.Start(1) + 5 * Day;
            pc.Report = pc.Start();
            pc.Report.Look(); pc.Stay(5);
            Same(0, pc.Raw.Count);
            pc.Stay(1);
            Same(1, pc.Raw.Count);
        }),
        ("open only for moments, it goes out all the same", () =>
        {
            var pc = ReportPc.On();
            pc.Now = NoteWeek.Start(1) + 3 * Day;
            // 330 seconds are to wait.
            var rounds = 0;
            for (; pc.Raw.Count == 0 && rounds < 12; rounds++)
            {
                if (rounds % 2 == 0) pc.Report = pc.Start(); else { pc.Report.Pause(); pc.Now += 2 * 60 * 60 * 1000; pc.Report.Resume(); }
                pc.Report.Look();
                pc.Stay(2);
            }
            Same((1, 3), (pc.Raw.Count, rounds));
        }),
        ("the moment passes while somebody is away for two minutes", () =>
        {
            var pc = Almost();
            pc.Report.Pause(); pc.Pass(120); pc.Report.Resume();
            pc.Report.Look(); pc.Stay(5);
            Same(0, pc.Raw.Count);
            pc.Stay(1);
            Same(1, pc.Raw.Count);
        }),
        ("a moment right after coming back waits for a minute", () =>
        {
            var pc = Almost();
            pc.Report.Pause(); pc.Pass(50); pc.Report.Resume();
            pc.Pass(59); pc.Report.Look();
            Same(0, pc.Raw.Count);
            pc.Pass(1); pc.Report.Look();
            Same(1, pc.Raw.Count);
        }),
        ("with three seconds left it waits for a minute all the same", () =>
        {
            foreach (var isStartedAgain in (bool[])[false, true])
            {
                var pc = ReportPc.On();
                pc.Chance = 3.0 / 540;
                pc.Now = NoteWeek.Start(1) + 3 * Day;
                // 63 seconds, and 60 of them go by.
                pc.Report.Look(); pc.Stay(1);
                pc.Report.Pause(); pc.Now += 60 * 60 * 1000;
                if (isStartedAgain) pc.Report = pc.Start(); else pc.Report.Resume();
                pc.Report.Look(); pc.Pass(59); pc.Report.Look();
                Same(0, pc.Raw.Count);
                pc.Pass(1); pc.Report.Look();
                Same(1, pc.Raw.Count);
            }
        }),
        ("nothing goes out in the background", () =>
        {
            var pc = Almost();
            pc.Report.Begins(); pc.Report.ShowsPicture();
            Same(1, pc.Timers);
            pc.Report.Pause();
            Same(0, pc.Timers);
            pc.Stay(30);
            pc.Report.Ends(null);
            // Nor when the PC slept and nobody said so.
            var other = Almost();
            other.Pass(150); other.Report.Look();
            Same((0, 0), (pc.Raw.Count, other.Raw.Count));
        }),
        ("after the following week it is thrown away", () =>
        {
            var pc = ReportPc.On();
            pc.Open();
            pc.Now = NoteWeek.Start(2) + 60_000;
            pc.Report.Look();
            pc.GoOut(1);
            Same(("2027-01-11", 0), (Text(pc.Sent.Single(), "week"), Number(pc.Sent.Single(), "opened")));
        }),
        ("nothing before the first week", () =>
        {
            var pc = new ReportPc { Now = NoteWeek.Start(0) - 3 * Day };
            pc.Report.Set(true);
            pc.Open();
            pc.GoOut(-1);
            Same(0, pc.Raw.Count);
            pc.GoOut(0);
            Same(0, Number(pc.Sent.Single(), "opened"));
        }),
        ("the first week of four is said once", () =>
        {
            var pc = ReportPc.On();
            for (var week = 0; week < 6; week++)
            {
                pc.Now = NoteWeek.Start(week) + 4 * Day;
                if (week != 0) pc.Open();
                // Also over a restart.
                pc.Report = pc.Start();
                pc.GoOut(week);
            }
            Same("False True False False True False", string.Join(' ', pc.Sent.Select(note => note["firstInBlock"]!.GetValue<bool>())));
            Same("True False False False False False", string.Join(' ', pc.Sent.Select(note => note["firstNote"]!.GetValue<bool>())));
        }),
        ("switched off, everything is gone and nothing goes out", () =>
        {
            var pc = ReportPc.On();
            pc.Open();
            pc.GoOut(0);
            Must(pc.Report.Newest != null);
            pc.Report.Begins(); pc.Report.ShowsPicture();
            pc.Report.Set(false);
            pc.Report.Ends(OpeningProblem.Ended);
            Must(pc.Report.Newest == null && !Directory.Exists(pc.Folder) && pc.Timers == 0);
            Same(Asked, pc.Kept);
            pc.GoOut(1);
            Same(1, pc.Raw.Count);
            // On again, it begins from nothing.
            pc.Report.Set(true);
            Must(pc.Report.Newest == null);
        }),
        ("a yes needs both, the memory and the folder", () =>
        {
            var pc = ReportPc.On();
            pc.Open();
            Directory.Delete(pc.Folder, recursive: true);
            Must(pc.Start() is { IsOn: false, IsDue: false });
            var other = ReportPc.On();
            File.WriteAllText(other.Memory, Asked);
            Must(!other.Start().IsOn && !Directory.Exists(other.Folder));
            foreach (var damaged in (string[])["{", "{}", "null", """{"Since":0,"Weeks":null}""", """{"Since":0,"Weeks":{},"Shown":{"Note":null,"On":1}}"""])
            {
                var broken = ReportPc.On();
                File.WriteAllText(broken.Week, damaged);
                Must(!broken.Start().IsOn && !Directory.Exists(broken.Folder), damaged);
            }
            // Nobody knows what was answered. Then it was a no.
            var lost = ReportPc.On();
            File.WriteAllText(lost.Memory, "{");
            Must(lost.Start() is { IsOn: false, IsDue: false } && !Directory.Exists(lost.Folder));
        }),
        ("where it can't be marked as sent, it doesn't go out", () =>
        {
            var pc = ReportPc.On();
            Directory.Delete(pc.Folder, recursive: true); File.WriteAllText(pc.Folder, "no folder");
            pc.GoOut(0); pc.Stay(5);
            Same(0, pc.Raw.Count);
            // And where nothing can be kept, it can't be turned on.
            var other = new ReportPc();
            File.WriteAllText(other.Folder, "no folder");
            other.Report.Set(true);
            Must(!other.Report.IsOn);
        }),
        ("a copy that never sends says so", () =>
        {
            var pc = new ReportPc();
            pc.Report = pc.Start(sends: false);
            pc.Report.Set(true);
            pc.Open();
            pc.Now = NoteWeek.Start(1) + 3 * Day; pc.Report.Look(); pc.Stay(12);
            Must(pc.Report.Newest == null && pc.Raw.Count == 0);
        }),
        ("a fault stays in here", () =>
        {
            var pc = ReportPc.On();
            pc.Report.LetIn(() => throw new IOException("gone"));
            pc.Breaks = true;
            pc.Open(); pc.Report.Look(); pc.Report.Pause(); pc.Report.Resume();
            pc.Breaks = false;
            pc.Open();
            Same(1, JsonNode.Parse(File.ReadAllText(pc.Week))!["Weeks"]!["0"]!["Worked"]!.GetValue<int>());
        }),
        ("the last report shows all of it", () =>
        {
            var note = new NoteCount
            {
                Opened = 12, Worked = 9, Failed = new NoteCount().Failed.Add(Reason.NoAnswer, 2).Add(Reason.Line, 1), Pictures = new NoteCount().Pictures.Add(Picture.To2, 9), Seconds = 85 * 60, Days = [0, 1, 2, 3], Home = 9,
                Computers = [WeeklyNote.System.Mac], Used = [Use.Clipboard, Use.Zoom],
            }.Note(0, WeeklyNote.Version.Newest, false, false);
            Same("Week: 4 January to 10 January; Opened a computer: 12 times; Worked: 9 times; Why others failed: No answer 2, no internet 1; Connection lost: 0 times; Until the picture: 1 to 2 seconds; Days used: 4; First week in four: No; "
                + "Time connected: 1 hour 25 minutes; This device: Windows; Opened: Mac; Where: Mostly at home; Used: Clipboard, zoom; Version: Newest; First report: No", string.Join("; ", note.Rows.Select(row => $"{row.Name}: {row.Value}")));
            var empty = new NoteCount().Note(0, WeeklyNote.Version.Unknown, true, false).Rows;
            Must(empty.Contains(("Time connected", "0 minutes")) && !empty.Any(row => row.Name is "Until the picture" or "Where"));
            Must(new NoteCount { Seconds = 7200 }.Note(0, WeeklyNote.Version.Unknown, true, false).Rows.Contains(("Time connected", "2 hours")));
        }),
    ];

    /// Its moment is in a minute.
    static ReportPc Almost()
    {
        var pc = ReportPc.On();
        foreach (var at in (long[])[0, Day - 60_000]) { pc.Now = NoteWeek.Start(1) + at; pc.Report.Look(); }
        return pc;
    }
}
