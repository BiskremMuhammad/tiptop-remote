package com.biskremer.tiptop

import android.annotation.SuppressLint
import android.content.Context
import android.content.SharedPreferences
import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.biskremer.tiptop.engine.sendNote
import com.biskremer.tiptop.screen.Computer
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import kotlin.math.abs
import kotlin.math.max
import kotlin.random.Random
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * Asks once whether this device may say once a week how well Tiptop works, and after a yes counts that and sends it. The rules are in NOTE.md, and the same as in `WeeklyReport.swift`.
 *
 * Before a yes only one number is kept, 0 to 3: how often a computer was opened. After a no, only that it was asked.
 * It only hears what happened with an opening. It decides nothing about one, nothing waits for it, and whatever goes wrong in here stays in here.
 * On the main thread. It begins as if the app was away: nothing is sent before `resume`.
 *
 * `folder`: for this alone, and in no backup. `send`: null in debug copies, which never send. Then nothing is called sent either. `now`: in milliseconds. `clock`: seconds that don't pass while the device sleeps.
 */
class WeeklyReport internal constructor(
    private val folder: File, private val memory: Memory, private val scope: CoroutineScope, private val version: () -> WeeklyNote.Version, private val send: (suspend (String) -> Unit)?,
    private val now: () -> Long = System::currentTimeMillis, private val clock: () -> Double = { SystemClock.uptimeMillis() / 1000.0 }, private val random: (Double, Double) -> Double = { from, to -> Random.nextDouble(from, to) },
) {
    /** What is there without a yes. */
    interface Memory {
        var wasAsked: Boolean
        /** 0 to 3, and only until the question. */
        var opened: Int
        var isOn: Boolean
    }
    /** What was sent last, for the person to see. `on`: when. */
    data class Sent(val note: WeeklyNote, val on: Long)

    /** Everything after a yes. In a file of its own, which no backup has, and gone as a whole with a no. */
    private data class Saved(
        /** In which week it was turned on. */
        val since: Int, val weeks: Map<Int, NoteCount> = emptyMap(),
        /** The last week that was sent. Written down before it is. */
        val sent: Int? = null,
        /** The last block of four weeks whose first week with an opening was sent. */
        val block: Int? = null, val last: Sent? = null,
        /** When the report about that week goes out. */
        val plan: Plan? = null,
    )
    /**
     * `left`: its moment passed while nobody had the app open, and so many seconds of it being open are still to wait. They go on the next time, because on a phone it is often open for less than a minute or two.
     */
    private data class Plan(val week: Int, val at: Long, val left: Double? = null)

    private var saved by mutableStateOf<Saved?>(null)
    val isOn get() = saved != null
    val last get() = saved?.last
    private var wasAsked by mutableStateOf(memory.wasAsked)
    private var openings by mutableIntStateOf(memory.opened)
    /** The question is on the screen. */
    var isAsking by mutableStateOf(false); private set
    /** The question may come as soon as nothing else is going on. Once in the life of this copy of the app. */
    val isDue get() = !wasAsked && openings >= ENOUGH

    /** The one that opens or is open. Only one can be. */
    private class Current(val began: Long, var isCounted: Boolean) {
        /** The fingerprint or the PIN was done then. */
        var answered: Double? = null
        var system: WeeklyNote.System? = null
        var isDirect = true
        var hasPicture = false
        /** Until then its time is counted. */
        var banked = 0.0
    }
    private var current: Current? = null
    private var timer: Job? = null
    private var sending: Job? = null
    /** The app was opened or came back then. Null while it is away, and then nothing is ever sent. */
    private var since: Long? = null
    private var looked = 0L
    private val file get() = File(folder, "week.json")

    init {
        // Both have to say yes. So a yes never comes back with a backup, on this device or another one.
        quietly { if (memory.isOn) saved = read(JSONObject(file.readText())) }
        if (saved == null) quietly(::forget)
    }

    private inline fun quietly(work: () -> Unit) { try { work() } catch (_: Exception) {} }

    // MARK: The answer

    /** The question comes up. From now on it was asked, whatever happens to it. */
    fun ask() {
        if (!isDue || isAsking) return
        noteAsked()
        isAsking = true
    }
    fun answer(yes: Boolean) {
        if (!isAsking) return
        isAsking = false
        set(yes)
    }

    /** The switch in Settings. */
    fun set(on: Boolean) {
        noteAsked()
        if (on == isOn) return
        if (!on) return forget()
        val fresh = Saved(NoteWeek.number(now()))
        // Where nothing can be kept, nothing can be counted.
        if (!keep(fresh)) return
        memory.isOn = true
        saved = fresh
        tick()
    }

    private fun noteAsked() {
        if (!wasAsked) { wasAsked = true; memory.wasAsked = true }
        openings = 0
        memory.opened = 0
    }

    private fun forget() {
        timer?.cancel()
        sending?.cancel()
        saved = null
        current?.isCounted = false
        // This alone is a no already, should the file stay.
        memory.isOn = false
        folder.deleteRecursively()
    }

    /** `surely`: it is on the disk when this comes back, also if the device loses its power then. */
    private fun keep(new: Saved, surely: Boolean = false) = try {
        folder.mkdirs()
        val next = File(folder, "next.json")
        FileOutputStream(next).use { it.write(write(new).toString().toByteArray()); if (surely) it.fd.sync() }
        next.renameTo(file)
    } catch (_: IOException) { false }

    // MARK: What happens with an opening

    /** A computer of the owner's own was pressed. Not for pairing. */
    fun begins(): Unit = quietly {
        val began = now()
        current = Current(began, saved?.let { (it.weeks[NoteWeek.number(began)]?.opened ?: 0) < NoteCount.MOST } == true)
    }
    /** The person's fingerprint or PIN is done. The last time counts. */
    fun answered(): Unit = quietly { current?.answered = clock() }
    /** It let this device in. */
    fun letIn(way: () -> Computer.Way): Unit = quietly { current?.let { one -> way().let { one.system = WeeklyNote.System.of(it.system); one.isDirect = it.isDirect } } }

    /** Its first picture is on the screen. So the opening worked. */
    fun showsPicture(): Unit = quietly {
        val one = current
        if (one == null || one.hasPicture) return
        val time = clock()
        one.hasPicture = true
        one.banked = time
        if (!wasAsked && openings < ENOUGH) { openings += 1; memory.opened = openings }
        count { week ->
            val picture = one.answered?.let { WeeklyNote.Picture.of(time - it) }
            week.copy(
                opened = week.opened + 1, worked = week.worked + 1, pictures = if (picture == null) week.pictures else week.pictures.oneMore(picture),
                home = week.home + if (one.isDirect) 1 else 0, internet = week.internet + if (one.isDirect) 0 else 1, days = week.days + NoteWeek.day(one.began), computers = week.computers + setOfNotNull(one.system),
            )
        }
    }

    /** Something was used in the open computer. */
    fun uses(what: WeeklyNote.Use): Unit = quietly {
        val one = current
        if (one == null || !one.hasPicture || !one.isCounted || saved?.weeks?.get(NoteWeek.number(one.began))?.used?.contains(what) != false) return
        count { it.copy(used = it.used + what) }
    }

    /** It didn't open, or is closed again. Null: the person here did that, or there is nothing to say about it. */
    fun ends(problem: OpeningProblem?): Unit = quietly {
        val one = current ?: return
        try {
            val reason = problem?.let(WeeklyNote::reason)
            if (one.hasPicture) {
                val time = time()
                val isLost = problem == OpeningProblem.Ended || problem == OpeningProblem.StoppedAnswering
                count { it.copy(seconds = it.seconds + time, lost = it.lost + if (isLost) 1 else 0) }
            } else if (reason != null) count { it.copy(opened = it.opened + 1, failed = it.failed.oneMore(reason)) }
        } finally { current = null }
    }

    private fun <T> Map<T, Int>.oneMore(what: T) = this + (what to (this[what] ?: 0) + 1)

    /** Since it was counted last. */
    private fun time(): Double {
        val one = current?.takeIf { it.hasPicture } ?: return 0.0
        val time = clock()
        return max(0.0, time - one.banked).also { one.banked = time }
    }

    /** All of an opening belongs to the week it began in. Once that was sent, the rest is lost. */
    private fun count(change: (NoteCount) -> NoteCount) {
        val one = current ?: return
        val before = saved ?: return
        val week = NoteWeek.number(one.began)
        if (!one.isCounted || week < 0 || week <= (before.sent ?: -1) || week < NoteWeek.number(now()) - 1) return
        change(before.copy(weeks = before.weeks + (week to change(before.weeks[week] ?: NoteCount()))))
    }
    private fun change(next: Saved) { saved = next; keep(next) }

    // MARK: Sending

    /** Right when the app opens or comes back, the same internet address also signs in to the account. Nobody may be able to match the two. */
    private fun soon(plan: Plan): Plan {
        val left = max(QUIET, plan.left ?: random(QUIET, 10 * QUIET))
        return Plan(plan.week, now() + (left * 1000).toLong(), left)
    }

    /** The app was left. */
    fun pause(): Unit = quietly {
        if (since == null) return
        since = null
        timer?.cancel()
        // What was on its way at this very moment is lost rather than sent from the background.
        sending?.cancel()
        bank()
        val next = saved ?: return
        val plan = next.plan ?: return
        if (plan.left != null) change(next.copy(plan = plan.copy(left = max(0.0, (plan.at - now()) / 1000.0))))
    }
    /** It is on the screen again. Does nothing without a `pause` before. */
    fun resume(): Unit = quietly {
        if (since != null) return
        begin()
        if (isOn) tick()
    }
    /** From now on the app is open. What is left goes on, and a moment that passed meanwhile becomes a later one. */
    private fun begin() {
        val now = now()
        since = now
        looked = now
        val next = saved ?: return
        val plan = next.plan ?: return
        if (plan.left != null || plan.at <= now) saved = next.copy(plan = soon(plan))
    }

    private fun tick() {
        timer?.cancel()
        if (since != null) timer = scope.launch { while (true) { delay(60_000); look() } }
    }

    /** So that little is missing when the app ends without a word. */
    private fun bank() { if (current?.hasPicture == true) time().let { time -> count { it.copy(seconds = it.seconds + time) } } }

    /** Once a minute while it is on and the app is open. */
    internal fun look(): Unit = quietly {
        if (!isOn || since == null) return
        // It stood still, and nobody said so.
        if (abs(now() - looked) > 2 * 60_000) begin()
        val now = now()
        looked = now
        bank()
        val before = saved ?: return
        val over = NoteWeek.number(now) - 1
        // Too late for these.
        var next = before.copy(weeks = before.weeks.filterKeys { it >= over })
        if (send != null && over >= max(0, next.since) && over > (next.sent ?: -1)) {
            val plan = next.plan
            if (plan == null || plan.week != over) {
                val moment = NoteWeek.start(over + 1) + (random(0.0, 2 * NoteWeek.DAY / 1000.0 - 1) * 1000).toLong()
                next = next.copy(plan = Plan(over, moment).let { if (moment > now) it else soon(it) })
            } else if (plan.at > now) { if (plan.left != null) next = next.copy(plan = plan.copy(left = (plan.at - now) / 1000.0)) }
            else if (now - (since ?: now) >= QUIET * 1000) return send(send, over, next)
        }
        if (next != before) change(next)
    }

    private fun send(send: suspend (String) -> Unit, week: Int, before: Saved) {
        val block = NoteWeek.block(week)
        val note = (before.weeks[week] ?: NoteCount()).note(week, version(), firstNote = before.sent == null, firstInBlock = before.block != block)
        val next = before.copy(weeks = before.weeks - week, sent = week, plan = null, last = Sent(note, now()), block = if (note.firstInBlock) block else before.block)
        // First written down as sent, and never tried again. If that can't be written down, it doesn't go out.
        val text = note.json().toString()
        if (!keep(next, surely = true)) return
        saved = next
        sending = scope.launch { quietly { send(text) } }
    }

    // MARK: The file

    private fun write(all: Saved) = JSONObject().put("since", all.since).put("weeks", JSONObject().also { weeks -> for ((week, count) in all.weeks) weeks.put("$week", count.json()) }).also { json ->
        all.sent?.let { json.put("sent", it) }
        all.block?.let { json.put("block", it) }
        all.last?.let { json.put("last", it.note.json()).put("lastOn", it.on) }
        all.plan?.let { plan -> json.put("plan", plan.week).put("planAt", plan.at); plan.left?.let { json.put("planLeft", it) } }
    }
    private fun read(json: JSONObject) = Saved(
        json.getInt("since"), json.getJSONObject("weeks").let { weeks -> weeks.keys().asSequence().associate { it.toInt() to NoteCount.from(weeks.getJSONObject(it)) } },
        if (json.has("sent")) json.getInt("sent") else null, if (json.has("block")) json.getInt("block") else null,
        if (json.has("last")) Sent(WeeklyNote.from(json.getJSONObject("last")), json.getLong("lastOn")) else null,
        if (json.has("plan")) Plan(json.getInt("plan"), json.getLong("planAt"), if (json.has("planLeft")) json.getDouble("planLeft") else null) else null,
    )

    /** Written at once: an answer must not get lost when the app ends. */
    @SuppressLint("ApplySharedPref", "UseKtx")
    internal class Kept(private val saved: SharedPreferences) : Memory {
        override var wasAsked
            get() = saved.getBoolean("wasAsked", false)
            set(value) = put { putBoolean("wasAsked", value) }
        // A zero and a no aren't kept, so that after a no there is nothing but that it was asked.
        override var opened
            get() = saved.getInt("opened", 0)
            set(value) = put { if (value == 0) remove("opened") else putInt("opened", value) }
        override var isOn
            get() = saved.getBoolean("isOn", false)
            set(value) = put { if (value) putBoolean("isOn", true) else remove("isOn") }
        private fun put(change: SharedPreferences.Editor.() -> Unit) { saved.edit().apply(change).commit() }
    }

    companion object {
        /** So many openings before the question. */
        internal const val ENOUGH = 3
        /** In seconds. */
        private const val QUIET = 60.0

        /** Null without an account server. */
        fun real(context: Context, scope: CoroutineScope, version: () -> WeeklyNote.Version): WeeklyReport? {
            val server = BuildConfig.SERVER.ifEmpty { return null }
            val send: (suspend (String) -> Unit)? = if (BuildConfig.DEBUG) null else { note -> sendNote(server, note) }
            return WeeklyReport(context.noBackupFilesDir.resolve("report"), Kept(context.getSharedPreferences("report", Context.MODE_PRIVATE)), scope, version, send)
        }
    }
}
