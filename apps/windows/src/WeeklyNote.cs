using System.Collections.Immutable;
using System.Globalization;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace Tiptop;

/// How well Tiptop worked on this PC in one week, as packages/protocol/NOTE.md has it. It names nobody. People read "report".
/// That a picture got less sharp, or that words were spoken, can't be known here, so those fields are never there. The same as `WeeklyNote.swift`.
sealed record WeeklyNote(int Week, WeeklyNote.Version App, NoteCount Count, WeeklyNote.Picture? Usual, int Minutes, int Days, WeeklyNote.Line? Way, bool IsFirst, bool IsFirstInBlock)
{
    public enum Version { Newest, Unknown }
    public enum Picture { Under1, To2, To5, Over5 }
    public enum Line { Home, Internet, Both }
    public enum Reason { NoAnswer, Line, NotAllowed, NoPicture, Pin, Version, Other }
    public enum Use { Clipboard, Files, SecondDisplay, KeyMapping, Zoom }
    public enum System { Mac, Windows }

    /// `Sent`: as it is sent. `Said`: as people read it.
    readonly record struct Word<T>(T One, string Sent, string Said);
    static readonly Word<Version>[] versions = [new(Version.Newest, "newest", "Newest"), new(Version.Unknown, "unknown", "Not known")];
    static readonly Word<Picture>[] pictures = [new(Picture.Under1, "under1", "Under 1 second"), new(Picture.To2, "1to2", "1 to 2 seconds"), new(Picture.To5, "2to5", "2 to 5 seconds"), new(Picture.Over5, "over5", "Over 5 seconds")];
    static readonly Word<Line>[] lines = [new(Line.Home, "home", "Mostly at home"), new(Line.Internet, "internet", "Mostly over the internet"), new(Line.Both, "both", "Both at home and over the internet")];
    static readonly Word<Reason>[] reasons =
    [
        new(Reason.NoAnswer, "noAnswer", "no answer"), new(Reason.Line, "line", "no internet"), new(Reason.NotAllowed, "notAllowed", "not allowed there"), new(Reason.NoPicture, "noPicture", "no picture"),
        new(Reason.Pin, "pin", "PIN or fingerprint"), new(Reason.Version, "version", "different versions"), new(Reason.Other, "other", "something else"),
    ];
    static readonly Word<Use>[] uses = [new(Use.Clipboard, "clipboard", "clipboard"), new(Use.Files, "files", "files"), new(Use.SecondDisplay, "secondDisplay", "second display"), new(Use.KeyMapping, "keyMapping", "key mapping"), new(Use.Zoom, "zoom", "zoom")];
    static readonly Word<System>[] systems = [new(System.Mac, "mac", "Mac"), new(System.Windows, "windows", "Windows")];
    static Word<T> Of<T>(Word<T>[] all, T one) => all.Single(word => Equals(word.One, one));

    public static Picture After(double seconds) => seconds < 1 ? Picture.Under1 : seconds < 2 ? Picture.To2 : seconds < 5 ? Picture.To5 : Picture.Over5;

    /// What goes out. What is missing stays missing: never null.
    public string Json()
    {
        static JsonObject All<T>(Word<T>[] words, Func<T, JsonNode> value) => new(words.Select(word => KeyValuePair.Create(word.Sent, (JsonNode?)value(word.One))));
        var all = new JsonObject
        {
            ["note"] = 1, ["week"] = NoteWeek.Name(Week), ["kind"] = "windows", ["app"] = Of(versions, App).Sent, ["opened"] = Count.Opened, ["worked"] = Count.Worked, ["lost"] = Count.Lost,
            ["failed"] = All(reasons, one => Count.Failed.GetValueOrDefault(one)), ["minutes"] = Minutes, ["days"] = Days,
            ["computers"] = All(systems, one => Count.Computers.Contains(one)), ["used"] = All(uses, one => Count.Used.Contains(one)), ["firstNote"] = IsFirst, ["firstInBlock"] = IsFirstInBlock,
        };
        if (Usual is { } picture) all["picture"] = Of(pictures, picture).Sent;
        if (Way is { } line) all["line"] = Of(lines, line).Sent;
        return all.ToJsonString();
    }

    // MARK: For people

    /// All of it, in words. What isn't in the report has no row.
    [JsonIgnore]
    public (string Name, string Value)[] Rows
    {
        get
        {
            (string, string)?[] all =
            [
                ("Week", $"{Day(NoteWeek.Date(Week))} to {Day(NoteWeek.Date(Week).AddDays(6))}"), ("Opened a computer", Times(Count.Opened)), ("Worked", Times(Count.Worked)),
                ("Why others failed", List(reasons.Where(word => Count.Failed.GetValueOrDefault(word.One) > 0).Select(word => $"{word.Said} {Count.Failed[word.One]}"))),
                ("Connection lost", Times(Count.Lost)), Usual is { } picture ? ("Until the picture", Of(pictures, picture).Said) : null, ("Days used", $"{Days}"), ("First week in four", Yes(IsFirstInBlock)),
                ("Time connected", Time(Minutes)), ("This device", "Windows"), ("Opened", List(systems.Where(word => Count.Computers.Contains(word.One)).Select(word => word.Said))),
                Way is { } line ? ("Where", Of(lines, line).Said) : null, ("Used", List(uses.Where(word => Count.Used.Contains(word.One)).Select(word => word.Said))), ("Version", Of(versions, App).Said), ("First report", Yes(IsFirst)),
            ];
            return [.. all.OfType<(string, string)>()];
        }
    }

    static string Times(int many) => many == 1 ? "1 time" : $"{many} times";
    static string Yes(bool it) => it ? "Yes" : "No";
    static string List(IEnumerable<string> words) => string.Join(", ", words) is { Length: > 0 } all ? char.ToUpperInvariant(all[0]) + all[1..] : "None";
    static string Time(int minutes)
    {
        var (hours, rest) = (minutes / 60, minutes % 60);
        var some = hours == 0 ? "" : hours == 1 ? "1 hour" : $"{hours} hours";
        return rest == 0 && hours > 0 ? some : $"{some} {rest} minutes".TrimStart();
    }
    /// "4 January", in English as the rest of the app.
    static string Day(DateTime date) => date.ToString("d MMMM", CultureInfo.InvariantCulture);
    /// On this PC's calendar.
    public static string Day(long time) => Day(DateTimeOffset.FromUnixTimeMilliseconds(time).LocalDateTime);

    /// Null: it isn't counted. A new case has to get its place here: a test goes through all of them.
    public static Reason? Why(OpeningProblem problem) => problem switch
    {
        OpeningProblem.NoAnswer or OpeningProblem.NotRunning => Reason.NoAnswer,
        OpeningProblem.NoInternet or OpeningProblem.EndedTooSoon => Reason.Line,
        // Before the first picture. After it they are `Lost`.
        OpeningProblem.Ended or OpeningProblem.StoppedAnswering => Reason.Line,
        OpeningProblem.SaidNo or OpeningProblem.NotSignedInThere => Reason.NotAllowed,
        OpeningProblem.NoPicture or OpeningProblem.PictureNotAllowed => Reason.NoPicture,
        OpeningProblem.PinChanged or OpeningProblem.NoPinThere or OpeningProblem.PinLocked or OpeningProblem.CannotAsk => Reason.Pin,
        OpeningProblem.OtherVersion => Reason.Version,
        OpeningProblem.TooManyTries or OpeningProblem.NotProved or OpeningProblem.OtherOne or OpeningProblem.KeyRefused or OpeningProblem.TookTooLong or OpeningProblem.Broken or OpeningProblem.OwnKey or OpeningProblem.NotSaved or OpeningProblem.Failed => Reason.Other,
        OpeningProblem.OtherAnswered or OpeningProblem.AlreadyKnown or OpeningProblem.NotAdding or OpeningProblem.Unused => null,
        _ => throw new ArgumentOutOfRangeException(nameof(problem), problem, "It has no place in NOTE.md"),
    };
}

/// Whole weeks in UTC, Monday to Sunday, in milliseconds. 0 is the first one that there are reports for.
static class NoteWeek
{
    public const long Day = 24 * 60 * 60 * 1000L;
    /// Monday 4 January 2027.
    const long First = 1_799_020_800_000;

    public static int Number(long time) => (int)Math.Floor((time - First) / (7.0 * Day));
    public static long Start(int week) => First + week * 7 * Day;
    /// 0 to 6. Never sent, only how many there were.
    public static int DayOf(long time) => (int)((time - Start(Number(time))) / Day);
    /// Four weeks.
    public static int Block(int week) => (int)Math.Floor(week / 4.0);
    public static DateTime Date(int week) => DateTimeOffset.FromUnixTimeMilliseconds(Start(week)).UtcDateTime;
    public static string Name(int week) => Date(week).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
}

/// What is counted in one week. Stays on this PC until the report is made from it.
sealed record NoteCount
{
    /// After so many openings nothing more is counted.
    public const int Most = 100;
    const int MostMinutes = 3000;

    public int Opened { get; init; }
    public int Worked { get; init; }
    public int Lost { get; init; }
    public ImmutableDictionary<WeeklyNote.Reason, int> Failed { get; init; } = ImmutableDictionary<WeeklyNote.Reason, int>.Empty;
    public ImmutableDictionary<WeeklyNote.Picture, int> Pictures { get; init; } = ImmutableDictionary<WeeklyNote.Picture, int>.Empty;
    public double Seconds { get; init; }
    public ImmutableHashSet<int> Days { get; init; } = [];
    public int Home { get; init; }
    public int Internet { get; init; }
    public ImmutableHashSet<WeeklyNote.System> Computers { get; init; } = [];
    public ImmutableHashSet<WeeklyNote.Use> Used { get; init; } = [];

    /// The one with the most openings. If two have the same number, the slower one.
    WeeklyNote.Picture? Picture => Pictures.Where(one => one.Value > 0).OrderByDescending(one => one.Value).ThenByDescending(one => one.Key).Select(one => (WeeklyNote.Picture?)one.Key).FirstOrDefault();
    WeeklyNote.Line? Line => Home + Internet == 0 ? null : Home > Internet ? WeeklyNote.Line.Home : Home < Internet ? WeeklyNote.Line.Internet : WeeklyNote.Line.Both;

    /// What isn't in the report doesn't stay beside it either.
    public WeeklyNote Note(int week, WeeklyNote.Version app, bool isFirst, bool isFirstInBlock) =>
        new(week, app, this with { Pictures = new NoteCount().Pictures, Seconds = 0, Days = [], Home = 0, Internet = 0 }, Picture, (int)Math.Min(MostMinutes, Math.Floor(Seconds / 300 + 0.5) * 5), Days.Count, Line, isFirst, isFirstInBlock && Opened > 0);
}
