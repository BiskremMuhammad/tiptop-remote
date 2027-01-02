package com.biskremer.tiptop

import com.biskremer.tiptop.WeeklyNote.Picture
import com.biskremer.tiptop.WeeklyNote.Reason
import com.biskremer.tiptop.WeeklyNote.Use
import com.biskremer.tiptop.engine.HostSystem
import com.biskremer.tiptop.screen.Computer
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

private const val HOUR = 60 * 60 * 1000L
private const val DAY = 24 * HOUR

/** A device with a time of its own. Nothing here reaches a server. */
@OptIn(ExperimentalCoroutinesApi::class)
internal class ReportDevice {
    private val parent: File = Files.createTempDirectory("report").toFile().apply { deleteOnExit() }
    val folder = parent.resolve("report")
    val kept = mutableMapOf<String, Any>()
    var now = NoteWeek.start(0) + HOUR
    var clock = 0.0
    var version = WeeklyNote.Version.Newest
    /** What `random` answers, between its two ends. */
    var chance = 0.5
    /** Everything it needs fails from now on. */
    var breaks = false
    val raw = mutableListOf<String>()
    /** A note is on its way until then. */
    var way: CompletableDeferred<Unit>? = null
    val sent get() = raw.map { WeeklyNote.from(JSONObject(it)) }
    private val scope = TestScope(UnconfinedTestDispatcher())
    private val memory = object : WeeklyReport.Memory {
        override var wasAsked
            get() = kept["wasAsked"] == true
            set(value) { check(!breaks); kept["wasAsked"] = value }
        override var opened
            get() = kept["opened"] as Int? ?: 0
            set(value) { check(!breaks); if (value == 0) kept -= "opened" else kept["opened"] = value }
        override var isOn
            get() = kept["isOn"] == true
            set(value) { check(!breaks); if (value) kept["isOn"] = true else kept -= "isOn" }
    }
    var report = start()

    fun start(sends: Boolean = true) = WeeklyReport(
        folder, memory, scope, { version }, if (sends) { note -> way?.await(); raw += note } else null, { check(!breaks); now }, { check(!breaks); clock }, { from, to -> from + (to - from) * chance },
    ).apply { resume() }
    fun pass(seconds: Double) { now += (seconds * 1000).toLong(); clock += seconds }
    /** Opens one, stays for `minutes` and leaves. */
    fun open(minutes: Double = 10.0, wait: Double = 1.5, system: HostSystem? = HostSystem.MAC, isDirect: Boolean = true, uses: List<Use> = emptyList(), ends: OpeningProblem? = null) {
        report.begins()
        pass(20.0)
        report.answered()
        report.letIn { Computer.Way(system, isDirect) }
        pass(wait)
        report.showsPicture()
        uses.forEach(report::uses)
        pass(minutes * 60)
        report.ends(ends)
    }
    fun fail(problem: OpeningProblem?) { report.begins(); report.ends(problem) }
    /** On to the moment in the week after `week` at which its report goes out. */
    fun goOut(week: Int) {
        now = NoteWeek.start(week + 1)
        report.look()
        now = NoteWeek.start(week + 1) + DAY - 60_000
        report.look()
        now += 60_000
        report.look()
    }
    /** The app stays open, and looks once a minute. */
    fun stay(minutes: Int) = repeat(minutes) { pass(60.0); report.look() }
}

/** NOTE.md: what is counted, what goes out and when, and that nothing does without a yes. The same as `WeeklyReportTests.swift`. */
class WeeklyReportTest {
    private fun on() = ReportDevice().apply { report.set(true) }

    // MARK: The question

    @Test fun `the question comes once, after the third opening`() {
        val device = ReportDevice()
        device.fail(OpeningProblem.NoAnswer); device.fail(null)
        device.open(); device.open()
        assertFalse(device.report.isDue)
        device.report.ask()
        assertFalse(device.report.isAsking)
        device.open()
        assertTrue(device.report.isDue && device.start().isDue)
        device.report.ask()
        assertTrue(device.report.isAsking && !device.report.isDue && !device.report.isOn)
        // Also when the app ends before there is an answer.
        assertTrue(!device.start().isDue && !device.start().isOn)
    }

    @Test fun `a no is for good and keeps nothing`() {
        val device = ReportDevice()
        repeat(3) { device.open() }
        assertFalse(device.folder.exists())
        device.report.ask()
        device.report.answer(false)
        assertTrue(!device.report.isAsking && !device.report.isOn)
        repeat(5) { device.open() }
        assertTrue(!device.report.isDue && !device.start().isDue)
        device.goOut(0)
        assertTrue(device.raw.isEmpty() && !device.folder.exists())
        assertEquals(mapOf<String, Any>("wasAsked" to true), device.kept)
    }

    @Test fun `whoever turns it on in Settings is not asked`() {
        val device = on()
        repeat(4) { device.open() }
        assertTrue(device.report.isOn && !device.report.isDue)
        device.report.set(false)
        repeat(4) { device.open() }
        assertFalse(device.report.isDue)
    }

    // MARK: Counting

    @Test fun `it counts from the yes on`() {
        val device = ReportDevice()
        repeat(3) { device.open() }
        device.report.ask(); device.report.answer(true)
        device.open(25.0, uses = listOf(Use.Clipboard, Use.Zoom))
        device.pass(DAY / 1000.0)
        device.open(30.0, system = HostSystem.WINDOWS, isDirect = false)
        device.open(30.0, 0.3, HostSystem.WINDOWS, ends = OpeningProblem.StoppedAnswering)
        for (problem in listOf(OpeningProblem.NoAnswer, OpeningProblem.PinLocked, null, OpeningProblem.Unused)) device.fail(problem)
        device.goOut(0)
        val note = device.sent.single()
        assertEquals(
            WeeklyNote(
                "2027-01-04", WeeklyNote.Version.Newest, 5, 3, 1, Reason.entries.associateWith { if (it == Reason.NoAnswer || it == Reason.Pin) 1 else 0 }, Picture.To2, 85, 2, WeeklyNote.Line.Home,
                setOf(WeeklyNote.System.Mac, WeeklyNote.System.Windows), Use.entries.associateWith { it == Use.Clipboard || it == Use.Zoom }, firstNote = true, firstInBlock = true,
            ), note,
        )
        assertEquals(note, device.report.last?.note); assertEquals(device.report.last, device.start().last)
    }

    @Test fun `the time begins with the last answer`() {
        val device = on()
        device.report.begins()
        // A wrong PIN first.
        device.report.answered(); device.pass(30.0); device.report.answered(); device.pass(0.5)
        device.report.showsPicture(); device.report.ends(null)
        device.goOut(0)
        assertEquals(Picture.Under1, device.sent.single().picture)
    }

    @Test fun `a tie is the slower one and both`() {
        val note = NoteCount(opened = 4, worked = 4, pictures = mapOf(Picture.Under1 to 2, Picture.To5 to 2), days = setOf(1), home = 2, internet = 2).note(0, WeeklyNote.Version.Unknown, firstNote = false, firstInBlock = false)
        assertEquals(Picture.To5, note.picture); assertEquals(WeeklyNote.Line.Both, note.line)
        assertEquals(listOf(Picture.Under1, Picture.To2, Picture.To5, Picture.Over5), listOf(0.99, 1.0, 2.0, 5.0).map(Picture::of))
    }

    /** The table in NOTE.md. */
    @Test fun `every problem has its place`() {
        val places = OpeningProblem.entries.groupBy(WeeklyNote::reason).mapValues { it.value.toSet() }
        val wanted = mapOf(
            Reason.NoAnswer to setOf(OpeningProblem.NoAnswer, OpeningProblem.NotRunning), Reason.Line to setOf(OpeningProblem.NoInternet, OpeningProblem.EndedTooSoon, OpeningProblem.Ended, OpeningProblem.StoppedAnswering), Reason.NotAllowed to setOf(OpeningProblem.SaidNo, OpeningProblem.NotSignedInThere), Reason.NoPicture to setOf(OpeningProblem.NoPicture, OpeningProblem.PictureNotAllowed),
            Reason.Pin to setOf(OpeningProblem.PinChanged, OpeningProblem.NoPinThere, OpeningProblem.PinLocked, OpeningProblem.CannotAsk), Reason.Version to setOf(OpeningProblem.OtherVersion), Reason.Other to setOf(OpeningProblem.TooManyTries, OpeningProblem.NotProved, OpeningProblem.OtherOne, OpeningProblem.KeyRefused, OpeningProblem.TookTooLong, OpeningProblem.Broken, OpeningProblem.OwnKey, OpeningProblem.NotSaved, OpeningProblem.Failed),
            null to setOf(OpeningProblem.OtherAnswered, OpeningProblem.AlreadyKnown, OpeningProblem.NotAdding, OpeningProblem.Unused),
        )
        assertEquals(wanted, places)
    }

    @Test fun `lost is only after the picture, and never by closing it here`() {
        val device = on()
        for (end in listOf(OpeningProblem.Ended, null, OpeningProblem.Unused, OpeningProblem.NoPicture)) device.open(ends = end)
        device.fail(OpeningProblem.Ended)
        device.goOut(0)
        device.sent.single().run { assertEquals(listOf(4, 1, 5, 1, 0), listOf(worked, lost, opened, failed[Reason.Line], failed[Reason.NoPicture])) }
    }

    @Test fun `it stops after a hundred, and the time has an end`() {
        val device = on()
        repeat(99) { device.open(31.0) }
        device.fail(OpeningProblem.NoAnswer)
        device.open(500.0, system = HostSystem.WINDOWS); device.fail(OpeningProblem.NoAnswer)
        device.goOut(0)
        device.sent.single().run { assertEquals(listOf(100, 99, 1, 3000), listOf(opened, worked, failed[Reason.NoAnswer], minutes)); assertEquals(setOf(WeeklyNote.System.Mac), computers) }
    }

    @Test fun `an opening belongs to the week it began in`() {
        val device = on()
        device.now = NoteWeek.start(1) - 10_000
        device.report.begins(); device.pass(20.0); device.report.showsPicture(); device.pass(600.0)
        // It still runs when the report goes out. Up to then it counts, and the rest is lost.
        device.clock += 3000
        device.goOut(0)
        device.pass(6000.0)
        device.report.look(); device.report.ends(OpeningProblem.Ended)
        device.goOut(1)
        val notes = device.sent
        assertEquals(listOf(1, 0), notes.map { it.worked }); assertEquals(listOf(60, 0), notes.map { it.minutes }); assertEquals(1, notes[0].days); assertEquals(0, notes[1].lost)
    }

    // MARK: Sending

    private fun assertSame(wanted: JSONObject, note: JSONObject) = assertEquals(wanted.plain(), note.plain())
    private fun JSONObject.plain(): Map<String, Any> = keys().asSequence().associateWith { name -> get(name).let { if (it is JSONObject) it.plain() else it } }

    /** The example is without uses, which this app always tells. */
    @Test fun `a week without an opening is sent too, and has no nulls`() {
        val device = on()
        device.version = WeeklyNote.Version.Unknown
        device.goOut(0)
        val wanted = examples().getJSONArray("taken").getJSONObject(1).getString("note").let(::JSONObject)
        wanted.put("used", JSONObject("""{"clipboard":false,"files":false,"secondDisplay":false,"keyMapping":false,"zoom":false}"""))
        assertSame(wanted, JSONObject(device.raw.single()))
    }

    private fun examples() = JSONObject(File("../../../packages/protocol/vectors/note-v1.json").readText())

    /** This app never says `rougher` or `dictation`. */
    @Test fun `it has the form of the examples`() {
        val wanted = JSONObject(examples().getJSONArray("taken").getJSONObject(0).getString("note")).put("kind", "android").apply { remove("rougher"); getJSONObject("used").remove("dictation") }
        val note = NoteCount(9, 7, 1, mapOf(Reason.NoAnswer to 1, Reason.Pin to 1), mapOf(Picture.To2 to 7), 85 * 60.0, setOf(0, 1, 2, 5), 7, 0, setOf(WeeklyNote.System.Mac), setOf(Use.Clipboard, Use.Zoom))
            .note(0, WeeklyNote.Version.Newest, wanted.getBoolean("firstNote"), wanted.getBoolean("firstInBlock"))
        assertSame(wanted, note.json())
        val weeks = examples().getJSONArray("weeks")
        for (place in 0 until weeks.length()) weeks.getJSONObject(place).run { assertEquals(getString("week"), NoteWeek.name(NoteWeek.number(getLong("at") * 1000) - 1)) }
    }

    @Test fun `it goes out once, at its moment, and is marked before`() {
        val device = on()
        device.open()
        device.now = NoteWeek.start(1); device.report.look()
        device.now = NoteWeek.start(1) + 23 * HOUR; device.report.look()
        assertTrue(device.raw.isEmpty())
        // The app ends while it is on its way: it was sent.
        device.way = CompletableDeferred()
        device.goOut(0)
        assertTrue(device.raw.isEmpty()); assertNotNull(device.report.last)
        device.report.pause(); device.way = null
        device.report = device.start()
        assertNotNull(device.report.last)
        repeat(5) { device.pass(3600.0); device.report.look() }
        assertTrue(device.raw.isEmpty())
        device.goOut(1)
        assertEquals(listOf("2027-01-11"), device.sent.map { it.week })
    }

    @Test fun `with the app closed then, it goes out soon after it opens`() {
        val device = on()
        device.open()
        device.now = NoteWeek.start(1) + 5 * DAY
        device.report = device.start()
        device.report.look(); device.stay(5)
        assertTrue(device.raw.isEmpty())
        device.stay(1)
        assertEquals(1, device.raw.size)
    }

    /** A phone's app is open for a minute or two at a time, and may be stopped in between. */
    @Test fun `open only for moments, it goes out all the same`() {
        val device = on()
        device.now = NoteWeek.start(1) + 3 * DAY
        // 330 seconds are to wait.
        var rounds = 0
        while (device.raw.isEmpty() && rounds < 12) {
            if (rounds % 2 == 0) device.report = device.start() else { device.report.pause(); device.now += 2 * HOUR; device.report.resume() }
            device.report.look()
            device.stay(2)
            rounds++
        }
        assertEquals(1, device.raw.size); assertEquals(3, rounds)
    }

    /** Its moment is in a minute, and the app is left. */
    private fun almost() = on().apply {
        now = NoteWeek.start(1); report.look()
        now = NoteWeek.start(1) + DAY - 60_000; report.look()
    }

    @Test fun `the moment passes while somebody is away for two minutes`() {
        val device = almost()
        device.report.pause(); device.pass(120.0); device.report.resume()
        device.report.look(); device.stay(5)
        assertTrue(device.raw.isEmpty())
        device.stay(1)
        assertEquals(1, device.raw.size)
    }

    @Test fun `a moment right after coming back waits for a minute`() {
        val device = almost()
        device.report.pause(); device.pass(50.0); device.report.resume()
        device.pass(59.0); device.report.look()
        assertTrue(device.raw.isEmpty())
        device.pass(1.0); device.report.look()
        assertEquals(1, device.raw.size)
    }

    @Test fun `with three seconds left it waits for a minute all the same`() {
        for (isStartedAgain in listOf(false, true)) {
            val device = on()
            device.chance = 3.0 / 540
            device.now = NoteWeek.start(1) + 3 * DAY
            // 63 seconds, and 60 of them go by.
            device.report.look(); device.stay(1)
            device.report.pause(); device.now += HOUR
            if (isStartedAgain) device.report = device.start() else device.report.resume()
            device.report.look(); device.pass(59.0); device.report.look()
            assertTrue(device.raw.isEmpty())
            device.pass(1.0); device.report.look()
            assertEquals(1, device.raw.size)
        }
    }

    @Test fun `nothing goes out in the background`() {
        val device = almost()
        device.report.begins(); device.report.showsPicture()
        device.report.pause()
        device.stay(30)
        device.report.ends(null)
        // Nor when the app stood still and nobody said so.
        val other = almost()
        other.pass(150.0); other.report.look()
        assertTrue(device.raw.isEmpty() && other.raw.isEmpty())
    }

    @Test fun `after the following week it is thrown away`() {
        val device = on()
        device.open()
        device.now = NoteWeek.start(2) + 60_000
        device.report.look()
        device.goOut(1)
        assertEquals(listOf("2027-01-11" to 0), device.sent.map { it.week to it.opened })
    }

    @Test fun `nothing before the first week`() {
        val device = ReportDevice()
        device.now = NoteWeek.start(0) - 3 * DAY
        device.report.set(true)
        device.open()
        device.goOut(-1)
        assertTrue(device.raw.isEmpty())
        device.goOut(0)
        assertEquals(listOf(0), device.sent.map { it.opened })
    }

    @Test fun `the first week of four is said once`() {
        val device = on()
        for (week in 0..5) {
            device.now = NoteWeek.start(week) + 4 * DAY
            if (week != 0) device.open()
            device.goOut(week)
        }
        assertEquals(listOf(false, true, false, false, true, false), device.sent.map { it.firstInBlock })
        assertEquals(listOf(true, false, false, false, false, false), device.sent.map { it.firstNote })
    }

    @Test fun `switched off, everything is gone and nothing goes out`() {
        val device = on()
        device.open()
        device.goOut(0)
        assertNotNull(device.report.last)
        device.report.begins(); device.report.showsPicture()
        device.report.set(false)
        device.report.ends(OpeningProblem.Ended)
        assertNull(device.report.last); assertFalse(device.folder.exists())
        device.goOut(1)
        assertEquals(1, device.raw.size)
        // On again, it begins from nothing.
        device.report.set(true)
        assertNull(device.report.last)
    }

    @Test fun `switched off or left while it is on its way, it doesn't arrive`() {
        for (end in listOf<(WeeklyReport) -> Unit>({ it.set(false) }, { it.pause() })) {
            val device = on()
            val way = CompletableDeferred<Unit>().also { device.way = it }
            device.goOut(0)
            end(device.report)
            way.complete(Unit)
            assertTrue(device.raw.isEmpty())
        }
    }

    @Test fun `a yes needs both, the setting and the file`() {
        val device = on()
        device.open()
        device.folder.deleteRecursively()
        assertTrue(device.start().run { !isOn && !isDue })
        val other = on()
        other.kept -= "isOn"
        assertFalse(other.start().isOn); assertFalse(other.folder.exists())
        val broken = on()
        broken.folder.resolve("week.json").writeText("{")
        assertFalse(broken.start().isOn); assertFalse(broken.folder.exists())
    }

    @Test fun `where it can't be marked as sent, it doesn't go out`() {
        val device = on()
        device.folder.deleteRecursively(); device.folder.writeText("no folder")
        device.goOut(0); device.stay(5)
        assertTrue(device.raw.isEmpty())
    }

    @Test fun `a copy that never sends says so`() {
        val device = ReportDevice()
        device.report = device.start(sends = false)
        device.report.set(true)
        device.open()
        device.now = NoteWeek.start(1) + 3 * DAY; device.report.look(); device.stay(12)
        assertNull(device.report.last)
    }

    @Test fun `a fault stays in here`() {
        val device = on()
        device.report.letIn { error("gone") }
        device.breaks = true
        device.open(); device.report.look(); device.report.pause(); device.report.resume()
        device.breaks = false
        device.open()
        assertEquals(1, JSONObject(device.folder.resolve("week.json").readText()).getJSONObject("weeks").getJSONObject("0").getInt("worked"))
    }

    // MARK: What people read

    @Test fun `the last report shows all of it`() {
        val note = NoteCount(12, 9, 0, mapOf(Reason.NoAnswer to 2, Reason.Line to 1), mapOf(Picture.To2 to 9), 85 * 60.0, setOf(0, 1, 2, 3), 9, 0, setOf(WeeklyNote.System.Mac), setOf(Use.Clipboard, Use.Zoom))
            .note(0, WeeklyNote.Version.Newest, firstNote = false, firstInBlock = false)
        assertEquals(
            listOf(
                "Week: 4 January to 10 January", "Opened a computer: 12 times", "Worked: 9 times", "Why others failed: No answer 2, no internet 1", "Connection lost: 0 times", "Until the picture: 1 to 2 seconds",
                "Days used: 4", "First week in four: No", "Time connected: 1 hour 25 minutes", "This device: Android", "Opened: Mac", "Where: Mostly at home", "Used: Clipboard, zoom", "Version: Newest", "First report: No",
            ), note.rows.map { "${it.name}: ${it.value}" },
        )
        val empty = NoteCount().note(0, WeeklyNote.Version.Unknown, firstNote = true, firstInBlock = false).rows
        assertTrue(empty.none { it.name == "Until the picture" || it.name == "Where" }); assertTrue(WeeklyNote.Row("Time connected", "0 minutes") in empty)
    }
}
