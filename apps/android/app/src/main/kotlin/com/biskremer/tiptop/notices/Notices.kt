package com.biskremer.tiptop.notices

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/** What notifications need to know of the account. */
interface NoticeAccount {
    enum class Answer { Yes, /** This server can't reach phones by Google. */ NotHere, Failed }

    val isActive: Boolean
    val isConnected: Boolean
    /** Another number once this device has left the account, also when it comes back to the same one. */
    val stay: Long
    /** Of the new device that asks. */
    val requestId: String?
    /** When the last look began that showed whether a device asks, in milliseconds since 1970. */
    val lastLooked: Long?
    fun lookAgain()
    suspend fun setAddress(address: String): Answer
    suspend fun dropAddress(): Answer
}

/** Android's and Google's side. */
interface NoticeSystem {
    enum class Permission { NeverAsked, Refused, Allowed }

    /** This copy knows its project at Google, and this phone has Google Play services. */
    val canCome: Boolean
    val permission: Permission
    /** The person can see a card now: the app is in front and unlocked. */
    val isInFront: Boolean
    /** Shows Android's question. The answer comes to `Notices.answered`. False when it can't be shown now. */
    fun ask(): Boolean
    fun openSettings()
    /** Off, nothing from Google reaches the app any more, whatever anybody still sends. */
    fun listen(on: Boolean)
    /** The address comes to `Notices.gotAddress`. Returns whether Google took it. */
    suspend fun register(): Boolean
    /** Google deletes this phone's ID. True only when it has confirmed that. */
    suspend fun forget(): Boolean
    fun clear()
}

/** Kept on this phone, also over a restart. */
interface NoticeMemory {
    /** "Turn on" was tapped, and the system allowed it. Without this nothing of Google's runs in the app. */
    val isOn: Boolean
    /** Google may still have an ID of this phone that has to go. */
    val owesForgetting: Boolean
    /** Android's own question was answered once. */
    var wasAsked: Boolean
    /** The card was answered, since this device came to the account. */
    var wasOffered: Boolean
    fun turnOn()
    /** Off, and the ID is owed, both in one write. */
    fun turnOff()
    fun forgotten()
}

/**
 * "Are you trying to sign in on a new device?", when a new device asks to be added. It never says more, and nothing is read from it: a tap opens the app, and what
 * waits is asked from the account. The same as `Notices` in Swift, only that nothing goes to Google before "Turn on". On the main thread.
 */
class Notices(private val account: NoticeAccount, private val system: NoticeSystem, private val memory: NoticeMemory, private val scope: CoroutineScope, private val now: () -> Long = System::currentTimeMillis) {
    /** After a tap, when there is no request to show. */
    enum class Card { Moment, Nothing, Offline }
    private sealed interface Word { data class Address(val text: String) : Word; data object None : Word }
    private data class Told(val word: Word, val stay: Long)

    private var permission by mutableStateOf(system.permission)
    private var isOn by mutableStateOf(memory.isOn)
    private var wasOffered by mutableStateOf(memory.wasOffered)
    private var isReached by mutableStateOf(false)
    var card by mutableStateOf<Card?>(null); internal set

    /** What the server knows of this device since the app started. Null while that isn't sure, such as after a call that failed: it may have worked all the same. */
    private var told: Told? = null
    private var serverCan = false
    /** From Google, and kept nowhere: it may be another one at every start. */
    private var address: Word? = null
    private var hasRegistered = false
    private var hasTriedToForget = false
    /** Somebody wants it on and is in Android's settings, or at its question. */
    private var isWanted = false
    private var seen: String? = null
    private var watching: Job? = null
    private var working: Job? = null
    private var worksAgain = false
    private var telling: Job? = null
    /** What didn't work the last time. Anything else is told without waiting. */
    private var failed: Word? = null
    private val hurry = Channel<Unit>(Channel.CONFLATED)
    private var isLeaving = false
    private var tap: Job? = null

    fun start() {
        watching = scope.launch { snapshotFlow { listOf(account.isActive, account.isConnected, account.stay, account.requestId, account.lastLooked) }.collect { update() } }
    }
    /** Another one takes its place. */
    fun stop() { for (job in listOf(watching, working, telling, tap)) job?.cancel() }

    // MARK: What the person sees

    /** There is something to turn on. */
    val isOffered get() = account.isActive && system.canCome
    /** The card that offers it, once after each sign-in. Not to somebody who has said no to Android itself: for them there is the row in Settings. */
    val offersNow get() = isOffered && !isOn && !wasOffered && permission != NoticeSystem.Permission.Refused
    /** It was turned on, Android allows it, and our server has the address. */
    val worksHere get() = isOffered && isOn && permission == NoticeSystem.Permission.Allowed && isReached

    /** "Not now" on the card. */
    fun putOff() = offered()

    /** "Turn on" on the card. */
    fun accept() { offered(); turnOn() }

    /** The button in Settings. */
    fun change() { if (worksHere) system.openSettings() else turnOn() }

    private fun offered() { memory.wasOffered = true; wasOffered = true }

    private fun turnOn() {
        when (system.permission) {
            NoticeSystem.Permission.Allowed -> {
                isWanted = false
                if (!memory.isOn) { memory.turnOn(); isOn = true }
                // The person wants it now, so whatever failed before is tried again.
                if (!isReached) { hasRegistered = false; hasTriedToForget = false; address = null; told = null }
                update()
            }
            NoticeSystem.Permission.NeverAsked -> isWanted = system.ask()
            NoticeSystem.Permission.Refused -> { isWanted = true; system.openSettings() }
        }
    }

    /** Android's question was answered. */
    fun answered() { memory.wasAsked = true; refresh() }

    /** Whenever the app comes to the front, because the person may have been in Android's settings. */
    fun refresh() {
        val wanted = isWanted
        permission = system.permission
        if (permission != NoticeSystem.Permission.NeverAsked) isWanted = false
        hasTriedToForget = false
        // Google didn't answer the last time.
        if (address == Word.None) { address = null; hasRegistered = false }
        if (system.isInFront) system.clear()
        if (wanted && permission == NoticeSystem.Permission.Allowed && account.isActive) turnOn() else update()
    }

    // MARK: The account

    internal fun update() {
        permission = system.permission
        if (!account.isActive) {
            if (memory.wasOffered) { memory.wasOffered = false; wasOffered = false }
            told = null
            endTap()
        }
        if (memory.isOn && (!account.isActive || permission != NoticeSystem.Permission.Allowed)) turnOff()
        if (!memory.isOn) system.listen(false)
        work()
        tell()
        val request = account.requestId
        if (request == null && (account.lastLooked != null || seen != null)) system.clear()
        if (request == seen) return
        seen = request
        if (request != null) endTap()
    }

    // MARK: The address at Google

    private fun turnOff() {
        // First, so that nothing is shown any more even if the rest doesn't work out.
        system.listen(false)
        memory.turnOff()
        isOn = false; isReached = false; isWanted = false
        address = null; hasRegistered = false; hasTriedToForget = false
        system.clear()
    }

    /** One thing after the other: an ID that is just being made has to be there before it can go. */
    private fun work() {
        worksAgain = true
        if (working?.isActive == true) return
        working = scope.launch { while (worksAgain) { worksAgain = false; step() } }
    }

    private suspend fun step() {
        if (!system.canCome) return
        if (memory.owesForgetting && !hasTriedToForget) {
            hasTriedToForget = true
            if (system.forget()) memory.forgotten()
        }
        // The old ID goes first.
        if (!memory.isOn || memory.owesForgetting || hasRegistered) return
        hasRegistered = true
        system.listen(true)
        val worked = system.register()
        // Taken back meanwhile.
        if (!memory.isOn) return system.listen(false)
        if (!worked) { address = Word.None; tell() }
    }

    /** From Google. */
    fun gotAddress(text: String) {
        if (!memory.isOn || !account.isActive) return
        address = if (isAddress(text)) Word.Address(text) else Word.None
        tell()
    }

    // MARK: The address at our server

    /** Null as long as there is nothing to say. */
    private val toTell: Word? get() = if (!account.isActive || !system.canCome) null else if (memory.isOn && !isLeaving) address else Word.None
    /** Only what the server of this stay on the account knows: it forgets a device that leaves. */
    private val known get() = told?.takeIf { it.stay == account.stay }?.word

    private fun tell() {
        isReached = known.let { it is Word.Address && it == toTell } && serverCan
        // One call at a time. Two at once could reach the server the wrong way round, and leave the address there after it was turned off.
        if (telling?.isActive == true) { if (toTell != failed || isLeaving) hurry.trySend(Unit); return }
        if (!account.isConnected || toTell.let { it == null || it == known }) return
        telling = scope.launch {
            while (account.isConnected) {
                val word = toTell?.takeIf { it != known } ?: break
                val stay = account.stay
                told = null
                failed = null
                hurry.tryReceive()
                val answer = when (word) { is Word.Address -> account.setAddress(word.text); Word.None -> account.dropAddress() }
                // The answer was for the account before this one.
                if (stay != account.stay) continue
                if (answer == NoticeAccount.Answer.Failed) {
                    if (isLeaving && word == Word.None) break
                    failed = word
                    // It may have changed during the call.
                    if (toTell == word) withTimeoutOrNull(TELLS_AGAIN_AFTER) { hurry.receive() }
                    continue
                }
                if (word is Word.Address) serverCan = answer == NoticeAccount.Answer.Yes
                told = Told(word, stay)
            }
            isReached = known.let { it is Word.Address && it == toTell } && serverCan
        }
    }

    /** Signing out with `goes`. The server hears first that the address goes, because afterwards this device can't tell it any more. Offline that waits for nobody. */
    suspend fun leave(goes: suspend () -> Unit) {
        isLeaving = true
        try {
            tell()
            withTimeoutOrNull(LEAVES_AFTER) { telling?.join() }
            goes()
        } finally {
            isLeaving = false
            // Still there: the person or the server said no.
            update()
        }
    }

    // MARK: After a tap

    /** All that is known from the notification is that somebody tapped it. */
    fun tapped() {
        endTap()
        if (!account.isActive) return
        val since = now()
        tap = scope.launch {
            // Behind the lock nobody waits for a card, and after a minute nobody remembers the tap. What waits shows by itself then.
            var waited = 0L
            var locked = 0L
            var nextLook = 0L
            account.lookAgain()
            while (true) {
                if (system.isInFront) {
                    val isShown = account.requestId != null
                    // One from before the tap may have been answered meanwhile.
                    if (account.lastLooked?.let { it >= since } == true) { card = if (isShown) null else Card.Nothing; return@launch }
                    if (waited >= OFFLINE_AFTER) { card = if (isShown) null else Card.Offline; return@launch }
                    if (waited >= MOMENT_AFTER && !isShown) card = Card.Moment
                    if (waited >= nextLook) { nextLook += 2000; account.lookAgain() }
                    waited += TICK
                } else if (locked >= FORGETS_AFTER) return@launch else locked += TICK
                delay(TICK)
            }
        }
    }

    /** "OK" or "Cancel", or a request that takes the place of the card. */
    fun endTap() { tap?.cancel(); tap = null; card = null }

    internal companion object {
        const val TELLS_AGAIN_AFTER = 60_000L
        const val LEAVES_AFTER = 5_000L
        const val MOMENT_AFTER = 500L
        const val OFFLINE_AFTER = 10_000L
        const val FORGETS_AFTER = 60_000L
        const val TICK = 100L

        /** Google's installation ID. An old registration token, which has a ":", isn't one. */
        fun isAddress(text: String) = text.length in 1..22 && text.all { it in 'A'..'Z' || it in 'a'..'z' || it in '0'..'9' || it == '-' || it == '_' }
    }
}

/**
 * When a notification may make a sound: once in two minutes, five times a day. A stolen key doesn't care about our server's limit. The rest is shown without
 * sound, so that false ones can't hide a real one. `rang`: when it did, in milliseconds.
 */
internal class NoticeLimit(rang: List<Long>, private val now: Long) {
    // A time in the future is from a clock that was wrong.
    private val recent = rang.map { it.coerceAtMost(now) }.filter { now - it < 24 * 3_600_000 }
    val mayRing = recent.size < 5 && recent.all { now - it >= 120_000 }
    /** To keep. */
    val after = if (mayRing) recent + now else recent
}
