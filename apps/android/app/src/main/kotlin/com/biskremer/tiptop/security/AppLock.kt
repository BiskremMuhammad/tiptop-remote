package com.biskremer.tiptop.security

import com.biskremer.tiptop.engine.PinQuestion
import com.biskremer.tiptop.engine.Verdict

/**
 * The rules of the app's lock, without any screen. The same as `AppLock` on the iPhone. It says what may be seen, and when to ask.
 *
 * - It is locked from the start, and again each time the app is no longer visible. That is also when an open computer is closed.
 * - Only not being in front, as in the list of recent apps, covers the app and doesn't lock it. With a computer open there is no exception.
 * - Every lock has its own number, and an answer counts only for the question it was given to. A yes that comes late does nothing.
 * - Only a page of our own question hides the app while it is answered. Such a yes waits up to 3 seconds for the app to be in front.
 * - Its answer may also never come. After 3 seconds in front there is a button, and a tap on it drops that question for a new one.
 * - Whatever goes wrong, it stays locked.
 *
 * It opens the app and nothing else. Opening a computer asks for itself, every time.
 *
 * `now`: milliseconds that also count while the device sleeps, and that nobody can set.
 */
class AppLock(private val now: () -> Long) {
    sealed interface Page {
        /** The app itself. */
        data object Open : Page
        /** Not locked, but nothing may be seen. */
        data object Covered : Page
        /** Locked, and the system asks or is about to. */
        data object Asking : Page
        /** Locked, and it waits for a tap. */
        data object Choices : Page
        data class Pin(val question: PinQuestion) : Page
        /** The device has no screen lock, so nobody can show that they are the owner. */
        data object Impossible : Page
    }
    enum class Answer { Yes, Cancelled, UsePin, TakenAway, Failed, Impossible }
    /** What an answer belongs to. */
    class Ticket internal constructor(internal val lock: Int)
    private enum class Phase { Front, Behind, Away }

    var isLocked = true; private set
    private var phase = Phase.Behind
    val isInFront get() = phase == Phase.Front
    /** What shows while it is locked. */
    private var page: Page = Page.Asking
    private var lock = 1
    private var open: Ticket? = null
    /** Android may show the open question on a page of its own, which looks as if the app was left. */
    private var hasOwnPage = false
    /** The app was hidden by that page, or by something else at the same time. */
    private var wasHidden = false
    private var frontAt = 0L
    /** It was overdue once. A look at the recent apps doesn't start the wait again. */
    private var isLost = false
    /** The app is back, and has been for a while, but the answer isn't. */
    private val isOverdue get() = open != null && wasHidden && phase == Phase.Front && (isLost || now() - frontAt >= PATIENCE)
    /** When a yes came from such a page, before the app was visible again. */
    private var yesAt: Long? = null
    /** It asks by itself once for each lock, and once more if the system took the question away. */
    private var asksItself = true
    private var askedAgain = false

    /** `ownQuestion`: the system asks because the app wanted it. The app stays visible under that, unless it is locked or shows another computer. */
    fun shows(ownQuestion: Boolean, computerIsOpen: Boolean): Page =
        if (isLocked) (if (isOverdue) Page.Choices else page) else if (phase == Phase.Front || (phase == Phase.Behind && ownQuestion && !computerIsOpen)) Page.Open else Page.Covered

    // MARK: Where the app is

    /** Whether this unlocked it, with a yes that waited. */
    fun toFront(): Boolean {
        // Android may say it twice. The wait for an answer doesn't begin again.
        if (phase == Phase.Front) return false
        phase = Phase.Front
        frontAt = now()
        val age = frontAt - (yesAt ?: return false)
        yesAt = null
        if (age in 0..YES_LASTS) return unlock()
        askOnceMore()
        return false
    }
    fun visible() { if (phase == Phase.Away) phase = Phase.Behind }
    fun behind() { hides(); phase = Phase.Behind }
    private fun hides() {
        if (isOverdue) isLost = true
        if (open != null && hasOwnPage) wasHidden = true
    }

    /** Whether this is a new lock. It isn't under a page of our own question: it is locked already, and a new one would ask for ever. */
    fun left(): Boolean {
        if (phase == Phase.Away) return false
        hides()
        phase = Phase.Away
        if (isLocked && open != null && hasOwnPage && !isLost) return false
        lock += 1
        isLocked = true
        page = Page.Asking
        open = null
        yesAt = null
        asksItself = true
        askedAgain = false
        return true
    }

    // MARK: Asking

    /** Call after everything that happens. Null when it isn't time to ask. */
    fun askByItself() = if (asksItself) begin() else null

    /** Someone tapped for it. An overdue question is over then, whatever answer still comes. */
    fun ask(): Ticket? {
        if (isOverdue) open = null
        return begin()
    }
    private fun begin() = question()?.also { asksItself = false; page = Page.Asking }

    /** This question may now get a page of its own. False if it is over. */
    fun getsOwnPage(ticket: Ticket): Boolean { if (ticket === open) hasOwnPage = true; return ticket === open }

    /** Whether that is possible now. */
    fun usePin(): Boolean {
        if (isOverdue) open = null
        if (!isLocked || open != null) return false
        asksItself = false
        page = Page.Pin(PinQuestion.First)
        return true
    }

    /** A PIN was typed. */
    fun checkPin(): Ticket? = if (page is Page.Pin) question() else null

    private fun question(): Ticket? {
        if (!isLocked || phase != Phase.Front || open != null) return null
        hasOwnPage = false
        wasHidden = false
        isLost = false
        return Ticket(lock).also { open = it }
    }

    // MARK: Answers

    /** Whether this unlocked it. */
    fun answered(ticket: Ticket, answer: Answer): Boolean {
        if (!take(ticket)) return false
        // Nothing counts while nobody sees the app. Only a yes from a page of its own is kept until then.
        if (phase == Phase.Away) {
            if (answer == Answer.Yes && hasOwnPage) yesAt = now() else askOnceMore()
            return false
        }
        when (answer) {
            Answer.Yes -> return unlock()
            Answer.UsePin -> page = Page.Pin(PinQuestion.First)
            Answer.Impossible -> page = Page.Impossible
            Answer.Cancelled, Answer.Failed -> page = Page.Choices
            Answer.TakenAway -> askOnceMore()
        }
        return false
    }

    /** Whether this unlocked it. */
    fun answered(ticket: Ticket, verdict: Verdict): Boolean {
        if (!take(ticket) || phase == Phase.Away) return false
        when (verdict) {
            Verdict.Right -> return unlock()
            is Verdict.Wrong -> page = Page.Pin(PinQuestion.Wrong(verdict.left))
            Verdict.Locked -> page = Page.Choices
        }
        return false
    }

    private fun take(ticket: Ticket): Boolean {
        if (!isLocked || ticket !== open || ticket.lock != lock) return false
        open = null
        return true
    }

    /** Never for ever. */
    private fun askOnceMore() { if (askedAgain) page = Page.Choices else { askedAgain = true; asksItself = true } }

    private fun unlock(): Boolean {
        isLocked = false
        page = Page.Asking
        return true
    }

    companion object {
        private const val YES_LASTS = 3_000L
        const val PATIENCE = 3_000L
    }
}
