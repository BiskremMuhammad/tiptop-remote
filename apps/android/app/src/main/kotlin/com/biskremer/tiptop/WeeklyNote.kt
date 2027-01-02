package com.biskremer.tiptop

import com.biskremer.tiptop.engine.HostSystem
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.min
import kotlin.math.roundToInt
import org.json.JSONObject

/**
 * How well Tiptop worked on this device in one week, as packages/protocol/NOTE.md has it. It names nobody. People read "report".
 * That a picture got less sharp can't be known here, so that field is never there. The same as `WeeklyNote.swift`.
 */
data class WeeklyNote(
    val week: String, val app: Version, val opened: Int, val worked: Int, val lost: Int, val failed: Map<Reason, Int>, val picture: Picture?, val minutes: Int, val days: Int, val line: Line?,
    val computers: Set<System>, /** Only what this app can tell. */ val used: Map<Use, Boolean>, val firstNote: Boolean, val firstInBlock: Boolean,
) {
    /** `word`: as it is sent. */
    interface Word { val word: String }
    enum class Version(override val word: String, val said: String) : Word { Newest("newest", "Newest"), Unknown("unknown", "Not known") }
    enum class Picture(override val word: String, val said: String) : Word {
        Under1("under1", "Under 1 second"), To2("1to2", "1 to 2 seconds"), To5("2to5", "2 to 5 seconds"), Over5("over5", "Over 5 seconds");
        companion object { fun of(seconds: Double) = if (seconds < 1) Under1 else if (seconds < 2) To2 else if (seconds < 5) To5 else Over5 }
    }
    enum class Line(override val word: String, val said: String) : Word { Home("home", "Mostly at home"), Internet("internet", "Mostly over the internet"), Both("both", "Both at home and over the internet") }
    enum class Reason(override val word: String, val said: String) : Word {
        NoAnswer("noAnswer", "no answer"), Line("line", "no internet"), NotAllowed("notAllowed", "not allowed there"), NoPicture("noPicture", "no picture"), Pin("pin", "PIN or fingerprint"), Version("version", "different versions"), Other("other", "something else")
    }
    /** Not dictation: words spoken into the on-screen keyboard come from it just like typed ones. */
    enum class Use(override val word: String, val said: String) : Word { Clipboard("clipboard", "clipboard"), Files("files", "files"), SecondDisplay("secondDisplay", "second display"), KeyMapping("keyMapping", "key mapping"), Zoom("zoom", "zoom") }
    enum class System(override val word: String, val said: String) : Word {
        Mac("mac", "Mac"), Windows("windows", "Windows");
        companion object { fun of(system: HostSystem?) = when (system) { HostSystem.MAC -> Mac; HostSystem.WINDOWS -> Windows; HostSystem.LINUX, null -> null } }
    }

    /** What is missing stays missing: never null. */
    fun json(): JSONObject = JSONObject().put("note", 1).put("week", week).put("kind", "android").put("app", app.word).put("opened", opened).put("worked", worked).put("lost", lost)
        .put("failed", JSONObject().also { all -> for (one in Reason.entries) all.put(one.word, failed[one] ?: 0) })
        .put("minutes", minutes).put("days", days)
        .put("computers", JSONObject().also { all -> for (one in System.entries) all.put(one.word, one in computers) })
        .put("used", JSONObject().also { all -> for ((one, was) in used) all.put(one.word, was) })
        .put("firstNote", firstNote).put("firstInBlock", firstInBlock)
        .also { all -> picture?.let { all.put("picture", it.word) }; line?.let { all.put("line", it.word) } }

    // MARK: For people

    data class Row(val name: String, val value: String)

    /** All of it, in words. What isn't in the report has no row. */
    val rows: List<Row> get() = listOfNotNull(
        Row("Week", weekWords), Row("Opened a computer", times(opened)), Row("Worked", times(worked)),
        Row("Why others failed", list(Reason.entries.mapNotNull { one -> failed[one]?.takeIf { it > 0 }?.let { "${one.said} $it" } })),
        Row("Connection lost", times(lost)), picture?.let { Row("Until the picture", it.said) }, Row("Days used", "$days"), Row("First week in four", yes(firstInBlock)), Row("Time connected", time(minutes)),
        Row("This device", "Android"), Row("Opened", list(System.entries.filter { it in computers }.map { it.said })), line?.let { Row("Where", it.said) },
        Row("Used", list(Use.entries.filter { used[it] == true }.map { it.said })), Row("Version", app.said), Row("First report", yes(firstNote)),
    )

    private fun times(many: Int) = if (many == 1) "1 time" else "$many times"
    private fun yes(it: Boolean) = if (it) "Yes" else "No"
    private fun list(words: List<String>) = words.joinToString(", ").ifEmpty { "None" }.replaceFirstChar { it.uppercaseChar() }
    private fun time(minutes: Int): String {
        val hours = minutes / 60
        val rest = minutes % 60
        return listOfNotNull(if (hours == 0) null else if (hours == 1) "1 hour" else "$hours hours", if (rest > 0 || hours == 0) "$rest minutes" else null).joinToString(" ")
    }
    private val weekWords get() = LocalDate.parse(week).let { "${DAY.format(it)} to ${DAY.format(it.plusDays(6))}" }

    companion object {
        /** "4 January", in English as the rest of the app. */
        private val DAY = DateTimeFormatter.ofPattern("d MMMM", Locale.UK)
        /** On this device's calendar. */
        fun day(time: Long): String = DAY.format(Instant.ofEpochMilli(time).atZone(ZoneId.systemDefault()))

        /** Fails when something in it isn't right. */
        fun from(json: JSONObject): WeeklyNote {
            val failed = json.getJSONObject("failed")
            val computers = json.getJSONObject("computers")
            val used = json.getJSONObject("used")
            return WeeklyNote(
                json.getString("week"), json.word("app", Version.entries)!!, json.getInt("opened"), json.getInt("worked"), json.getInt("lost"), Reason.entries.associateWith { failed.getInt(it.word) },
                json.word("picture", Picture.entries), json.getInt("minutes"), json.getInt("days"), json.word("line", Line.entries), System.entries.filter { computers.getBoolean(it.word) }.toSet(),
                Use.entries.filter { used.has(it.word) }.associateWith { used.getBoolean(it.word) }, json.getBoolean("firstNote"), json.getBoolean("firstInBlock"),
            )
        }
        private fun <T : Word> JSONObject.word(name: String, all: List<T>) = if (has(name)) all.first { it.word == getString(name) } else null

        /** Null: it isn't counted. Without an `else`, so that a new case has to get its place. */
        fun reason(problem: OpeningProblem): Reason? = when (problem) {
            OpeningProblem.NoAnswer, OpeningProblem.NotRunning -> Reason.NoAnswer
            OpeningProblem.NoInternet, OpeningProblem.EndedTooSoon -> Reason.Line
            // Before the first picture. After it they are `lost`.
            OpeningProblem.Ended, OpeningProblem.StoppedAnswering -> Reason.Line
            OpeningProblem.SaidNo, OpeningProblem.NotSignedInThere -> Reason.NotAllowed
            OpeningProblem.NoPicture, OpeningProblem.PictureNotAllowed -> Reason.NoPicture
            OpeningProblem.PinChanged, OpeningProblem.NoPinThere, OpeningProblem.PinLocked, OpeningProblem.CannotAsk -> Reason.Pin
            OpeningProblem.OtherVersion -> Reason.Version
            OpeningProblem.TooManyTries, OpeningProblem.NotProved, OpeningProblem.OtherOne, OpeningProblem.KeyRefused, OpeningProblem.TookTooLong, OpeningProblem.Broken, OpeningProblem.OwnKey, OpeningProblem.NotSaved, OpeningProblem.Failed -> Reason.Other
            OpeningProblem.OtherAnswered, OpeningProblem.AlreadyKnown, OpeningProblem.NotAdding, OpeningProblem.Unused -> null
        }
    }
}

/** Whole weeks in UTC, Monday to Sunday, in milliseconds. 0 is the first one that there are reports for. */
internal object NoteWeek {
    const val DAY = 24 * 60 * 60 * 1000L
    /** Monday 4 January 2027. */
    private const val FIRST = 1_799_020_800_000L

    fun number(time: Long) = Math.floorDiv(time - FIRST, 7 * DAY).toInt()
    fun start(week: Int) = FIRST + week * 7 * DAY
    /** 0 to 6. Never sent, only how many there were. */
    fun day(time: Long) = ((time - start(number(time))) / DAY).toInt()
    /** Four weeks. */
    fun block(week: Int) = Math.floorDiv(week, 4)
    fun name(week: Int): String = Instant.ofEpochMilli(start(week)).atZone(ZoneOffset.UTC).toLocalDate().toString()
}

/** What is counted in one week. Stays on this device until the report is made from it. */
internal data class NoteCount(
    val opened: Int = 0, val worked: Int = 0, val lost: Int = 0, val failed: Map<WeeklyNote.Reason, Int> = emptyMap(), val pictures: Map<WeeklyNote.Picture, Int> = emptyMap(), val seconds: Double = 0.0,
    val days: Set<Int> = emptySet(), val home: Int = 0, val internet: Int = 0, val computers: Set<WeeklyNote.System> = emptySet(), val used: Set<WeeklyNote.Use> = emptySet(),
) {
    /** The one with the most openings. If two have the same number, the slower one. */
    private val picture get() = WeeklyNote.Picture.entries.filter { (pictures[it] ?: 0) > 0 }.sortedDescending().maxByOrNull { pictures.getValue(it) }
    private val line get() = if (home + internet == 0) null else if (home > internet) WeeklyNote.Line.Home else if (home < internet) WeeklyNote.Line.Internet else WeeklyNote.Line.Both

    fun note(week: Int, app: WeeklyNote.Version, firstNote: Boolean, firstInBlock: Boolean) = WeeklyNote(
        NoteWeek.name(week), app, opened, worked, lost, WeeklyNote.Reason.entries.associateWith { failed[it] ?: 0 }, picture, min(MOST_MINUTES, (seconds / 300).roundToInt() * 5), days.size, line,
        computers, WeeklyNote.Use.entries.associateWith { it in used }, firstNote, firstInBlock && opened > 0,
    )

    fun json(): JSONObject = JSONObject().put("opened", opened).put("worked", worked).put("lost", lost).put("failed", numbers(failed)).put("pictures", numbers(pictures)).put("seconds", seconds)
        .put("days", days.joinToString("")).put("home", home).put("internet", internet).put("computers", computers.joinToString(" ") { it.word }).put("used", used.joinToString(" ") { it.word })

    companion object {
        /** After so many openings nothing more is counted. */
        const val MOST = 100
        private const val MOST_MINUTES = 3000

        fun from(json: JSONObject) = NoteCount(
            json.getInt("opened"), json.getInt("worked"), json.getInt("lost"), json.getJSONObject("failed").let { numbers(it, WeeklyNote.Reason.entries) }, json.getJSONObject("pictures").let { numbers(it, WeeklyNote.Picture.entries) }, json.getDouble("seconds"),
            json.getString("days").map { it.digitToInt() }.toSet(), json.getInt("home"), json.getInt("internet"), words(json.getString("computers"), WeeklyNote.System.entries), words(json.getString("used"), WeeklyNote.Use.entries),
        )
        private fun numbers(all: Map<out WeeklyNote.Word, Int>) = JSONObject().also { json -> for ((one, many) in all) json.put(one.word, many) }
        private fun <T : WeeklyNote.Word> numbers(json: JSONObject, all: List<T>) = all.filter { json.has(it.word) }.associateWith { json.getInt(it.word) }
        private fun <T : WeeklyNote.Word> words(text: String, all: List<T>) = text.split(" ").let { words -> all.filter { it.word in words }.toSet() }
    }
}
