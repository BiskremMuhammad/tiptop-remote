package com.biskremer.tiptop.security

import com.biskremer.tiptop.engine.Verdict
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/** The owner's PIN, checked on this phone alone. */
interface PhonePin {
    val hasPin: Boolean
    /** Too many wrong ones. */
    val isPinLocked: Boolean
    /** Slow. The try counts before it is checked, and whatever goes wrong is a no. */
    suspend fun isThePin(typed: String): Verdict
    /** Only right after the fingerprint, the face or the device's own PIN. */
    suspend fun forgivePin()
}

/** Carries out what [AppLock] decides. On the main thread. */
class LockKeeper(private val scope: CoroutineScope, private val questions: OwnQuestions, private val phone: Phone, now: () -> Long) {
    interface Phone {
        /** The app has started, or it said why it can't. Before that nobody knows whether there is a PIN. */
        val isReady: Boolean
        val pin: PhonePin?
        val computerIsOpen: Boolean
        /** Only true for the demo in a debug build. */
        val isOff: Boolean
        /** The system asks. Call `ownPage` before it may do that on a page of its own; when that says no, the question is over. */
        suspend fun ask(offersPin: Boolean, ownPage: () -> Boolean): AppLock.Answer
    }
    /** What lies over the app. */
    class Look(val page: AppLock.Page, val canUsePin: Boolean, val pinIsUsedUp: Boolean)

    private val lock = AppLock(now)
    private val isOpen = MutableStateFlow(false)
    /** How often somebody closed the question. */
    private val noes = MutableStateFlow(0)
    private var asking: Job? = null
    val isInUse get() = isUsed
    val isLocked get() = lock.isLocked && !phone.isOff
    /** Draws it, or takes it away when the page is Open. */
    var show: (Look) -> Unit = {}
        set(value) { field = value; update() }

    // The app is a moment from being in front again. If it isn't by then, someone is in the list of recent apps.
    init { questions.ended = { scope.launch { delay(500); update() } } }

    /** Whether somebody uses the app: it is in front, and the owner opened it. Told at once, each time that changes. */
    var used: (Boolean) -> Unit = {}
        set(value) { if (isUsed) field.invoke(false); field = value; if (isUsed) value(true) }
    @Volatile private var isUsed = false
        set(value) { if (value != field) { field = value; used(value) } }

    fun toFront() {
        val isUnlocked = lock.toFront()
        update()
        if (isUnlocked) scope.launch { ownerWasHere() }
        // For an answer that never comes. A little more, because the two clocks don't tick together.
        if (isLocked) scope.launch { delay(AppLock.PATIENCE + 100); update() }
    }
    fun visible() { lock.visible(); update() }
    fun behind() { lock.behind(); update() }
    /** The app locks exactly when it closes the open computer. */
    fun left() {
        questions.forget()
        if (lock.left()) asking?.cancel()
        update()
    }

    /** For everything that must not happen behind the lock. */
    suspend fun untilUnlocked() { isOpen.first { it } }
    /** The same, but false as soon as somebody closes the question. */
    suspend fun isUnlockedNow(): Boolean {
        val before = noes.value
        return combine(isOpen, noes) { open, now -> open to (now != before) }.first { (open, no) -> open || no }.first
    }

    // If an old question is still open, nobody waits for its answer any more.
    fun unlock() { lock.ask()?.let { asking?.cancel(); ask(it) }; update() }
    fun usePin() { if (canUsePin && lock.usePin()) asking?.cancel(); update() }
    fun typed(pin: String) {
        val store = phone.pin ?: return
        val ticket = lock.checkPin() ?: return
        scope.launch {
            val verdict = try { store.isThePin(pin) } catch (_: Exception) { Verdict.Locked }
            lock.answered(ticket, verdict)
            update()
        }
    }

    private val canUsePin get() = phone.pin?.let { it.hasPin && !it.isPinLocked } == true

    fun update() {
        if (phone.isReady && !phone.isOff) lock.askByItself()?.let(::ask)
        isOpen.value = !isLocked
        isUsed = !isLocked && lock.isInFront
        show(Look(
            if (phone.isOff) AppLock.Page.Open else lock.shows(questions.isOpen, phone.computerIsOpen),
            canUsePin, phone.pin?.let { it.hasPin && it.isPinLocked } == true,
        ))
    }

    private fun ask(ticket: AppLock.Ticket) {
        val offersPin = canUsePin
        asking = scope.launch {
            val answer = try { phone.ask(offersPin) { lock.getsOwnPage(ticket) } } catch (error: Exception) {
                if (error is kotlinx.coroutines.CancellationException) throw error
                AppLock.Answer.Failed
            }
            val isUnlocked = lock.answered(ticket, answer)
            if (answer == AppLock.Answer.Cancelled) noes.value += 1
            update()
            if (isUnlocked) ownerWasHere()
        }
    }

    /** So the PIN may be tried again. */
    private suspend fun ownerWasHere() { try { phone.pin?.forgivePin() } catch (_: Exception) {} }
}
