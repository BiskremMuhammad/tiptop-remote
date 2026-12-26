package com.biskremer.tiptop

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.screen.Picked
import com.biskremer.tiptop.screen.RemoteSession
import com.biskremer.tiptop.ui.DeviceLook
import com.biskremer.tiptop.engine.DenialReason
import com.biskremer.tiptop.engine.EngineException
import com.biskremer.tiptop.engine.HostSystem
import com.biskremer.tiptop.engine.PinAnswer
import com.biskremer.tiptop.engine.PinQuestion
import com.biskremer.tiptop.engine.ViewerPrompts
import kotlin.coroutines.CoroutineContext
import kotlin.math.max
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** A name in a sentence: in Arabic or Hebrew it doesn't turn the rest around. A line or paragraph of its own would end that too early. */
fun isolated(name: String) = "\u2068${name.replace('\u2028', ' ').replace('\u2029', ' ')}\u2069"

private fun noLongerPaired(name: String) = "${isolated(name)} is no longer paired. Pair it again."

/** The same words as on the account. */
const val NO_SERVER = "Can’t reach the Tiptop server. Check your internet connection."

/** Finds other computers and opens them. Every open asks for the fingerprint or face; nothing here remembers that you unlocked. `main`: where the questions are asked. */
class ViewerService(
    private val opener: Opener, private val settings: Settings, private val scope: CoroutineScope, private val patience: Long = 10_000, private val main: CoroutineContext = Dispatchers.Main,
) {
    data class Device(
        val id: String, val name: String, val nearby: Nearby?, val isPaired: Boolean, val look: DeviceLook,
        /** Not on this network, but connected to the account server. */
        val isRemote: Boolean = false,
        /** Paired without an account. Those on the account are removed in Settings. */
        val isOwnPair: Boolean = false,
        /** What it runs, once it said so. Null for one that was never opened. */
        val system: HostSystem? = null,
    ) {
        val isReachable get() = nearby != null || isRemote
    }

    sealed interface Stage {
        data object Reaching : Stage
        data object Biometric : Stage
        data object CheckingPin : Stage
        data class Pin(val question: PinQuestion) : Stage
    }

    /** `picked`: the name on the page, `host`: the one the computer gives itself, under which it is saved. */
    data class CodeCheck(val picked: String, val host: String, val code: String)

    var devices by mutableStateOf(emptyList<Device>()); private set
    /** The one being opened, as it was when it was pressed. Whatever changes meanwhile, the question names this one. */
    var opening by mutableStateOf<Device?>(null); private set
    var stage by mutableStateOf<Stage>(Stage.Reaching); private set
    var problem by mutableStateOf<String?>(null); private set
    /** The computer that `problem` is about, for a place where that isn't clear. Null when it is about none, or says the name itself. */
    var problemName by mutableStateOf<String?>(null); private set
    var session by mutableStateOf<RemoteSession?>(null); private set
    var codeCheck by mutableStateOf<CodeCheck?>(null); private set
    var hasPin by mutableStateOf(opener.hasPin); private set

    var account: Account? = null
    private var nearby = emptyMap<String, Nearby>()
    private var attempt: Job? = null
    private var questions: Questions? = null
    /** The one that is open, or was last. */
    var last by mutableStateOf<Device?>(null); private set
    /** All of them as they were when that one was pressed. */
    private var held = emptyList<Device>()
    /** Whom the files are for that the person is picking right now: the key of the computer that was open, and how it was pressed. */
    private var receiver: Pair<ByteArray, Device>? = null
    private var answer: CompletableDeferred<Boolean>? = null
    private var pinAnswer: CompletableDeferred<PinAnswer>? = null
    /** Why the prompt went away, when it wasn't the person. */
    private var refusal: String? = null

    init { refresh() }

    fun found(computers: List<Nearby>) { nearby = computers.associateBy { it.id }; refresh() }

    fun setLook(look: DeviceLook, device: Device) { settings.setLook(device.id, look); refresh() }

    fun look(device: Account.Device) = look(device.id, device.look)

    /** The style the person chose, or else the one that matches the kind of computer it says it is. */
    private fun look(id: String, hint: String?) = settings.look(id) ?: DeviceLook.from(hint) ?: DeviceLook.fallback

    fun refresh() {
        val online = account?.devices.orEmpty().associateBy { it.id }
        val hosts = opener.hosts
        val paired = hosts.mapNotNull { host ->
            val near = nearby[host.id]
            val now = online[host.id]
            // A computer on the account shows up once it may be opened, and stays while it is away.
            if (host.isFromAccount && near == null && now?.lastSeen != null && !now.isHosting) return@mapNotNull null
            Device(host.id, host.name, near, true, look(host.id, near?.look ?: host.look), isRemote = now != null && now.isOnline && now.isHosting, isOwnPair = !host.isFromAccount, system = host.system)
        }
        val known = hosts.map { it.id }.toSet()
        val new = nearby.values.filter { it.id !in known }.map { Device(it.id, it.name, it, false, look(it.id, it.look)) }
        devices = (paired + new).sortedWith(compareBy({ !it.isPaired }, { it.name }, { it.id }))
        hasPin = opener.hasPin
    }

    /** What stands on the stage, and which of them in front. */
    class OnStage(val devices: List<Device>, val index: Int) { val device get() = devices.getOrNull(index) }

    /** `busy`: from the press until the computer is closed again. Until then the one that was pressed stays in front, as it was, also when it is renamed or gone. */
    fun onStage(chosen: String?, busy: Boolean): OnStage {
        val devices = if (busy) held else devices
        val front = if (busy) last?.id else chosen
        return OnStage(devices, devices.indexOfFirst { it.id == front }.takeIf { it >= 0 } ?: max(0, devices.indexOfFirst { it.isPaired && it.isReachable }))
    }

    fun remove(device: Device) {
        opener.hosts.find { it.id == device.id }?.let(opener::forget)
        refresh()
    }

    /** On the account it changes on all the owner's devices, and in Settings. Without one, only here. */
    fun rename(device: Device, name: String) {
        val host = opener.hosts.find { it.id == device.id } ?: return
        val account = account
        say(null)
        if (host.isFromAccount && account != null) scope.launch { account.rename(device.id, name); account.problem?.let { say(it, device.name) } }
        else try { opener.rename(host, name); refresh() } catch (error: EngineException) { say(explain(error, device.name), device.name) }
    }

    /** `about`: the name of a computer. */
    fun say(words: String?, about: String? = null) { problem = words; problemName = about?.takeIf { words != null && isolated(it) !in words } }

    suspend fun setPin(pin: String) { opener.setPin(pin); refresh() }

    // MARK: Opening

    /** The person goes to Android's list of files. This app isn't in front meanwhile, so the computer closes, as always. */
    fun willPick() { receiver = session?.computer?.key?.let { key -> last?.let { key to it } } }

    /** Back with files: opens the computer again, which asks for the fingerprint or face again, and then sends them. */
    fun send(files: List<Picked>) {
        val (key, pressed) = receiver ?: return
        receiver = null
        if (files.isEmpty() || opening != null) return
        session?.let { if (it.computer.key.contentEquals(key)) it.files.send(files); return }
        refresh()
        // By its key alone: what was pressed may have been new then, and paired only after that.
        val host = opener.hosts.find { it.key.contentEquals(key) } ?: return removed(pressed.name)
        val now = devices.find { it.id == host.id } ?: pressed
        start(now.copy(id = host.id, name = host.name, isPaired = true, nearby = now.nearby ?: pressed.nearby), host, files)
    }

    fun open(device: Device) {
        if (opening != null || session != null) return
        // The stored one, so that nothing else can answer in its place. One pressed as new has none, also if it came onto the list since.
        val host = if (device.isPaired) opener.hosts.find { it.id == device.id } else null
        // Pairing would be another question than the one that was pressed.
        if (device.isPaired && host == null) return removed(device.name)
        start(device, host)
    }

    /** It was removed since it was pressed, or since the person went to pick files. */
    private fun removed(name: String) { say(noLongerPaired(name)); refresh() }

    /**
     * While the person picks files the app is away from the network and from the account. Coming back takes a moment, and until then nobody seems to be there.
     * Returns where the computer is on this network, null over the internet. It is found by its key, and only for a while.
     */
    private suspend fun comesBack(host: Opener.Host): Nearby? {
        var found: Device? = null
        withTimeoutOrNull(patience) {
            while (found == null) {
                if (opener.hosts.none { it.key.contentEquals(host.key) }) throw IllegalStateException(noLongerPaired(host.name))
                found = devices.find { it.id == host.id && it.isReachable }
                if (found == null) delay(100)
            }
        }
        val there = found ?: throw when {
            !host.isFromAccount -> EngineException.Unreachable("it is not on this network")
            account?.isConnected == false -> IllegalStateException(NO_SERVER)
            else -> EngineException.Away()
        }
        return there.nearby
    }

    /** Without a `host` it pairs, and then no files go along. With files it waits for a computer that isn't there yet. */
    private fun start(device: Device, host: Opener.Host?, files: List<Picked> = emptyList()) {
        val near = device.nearby
        val isThere = near != null || (device.isPaired && device.isRemote)
        // What was pressed decides, never whether something was found for it. Only files wait, and they only go to a paired one.
        val waits = device.isPaired && files.isNotEmpty()
        if ((device.isPaired && host == null) || (!isThere && !waits)) return
        opening = device
        last = device
        held = if (devices.any { it.id == device.id }) devices.map { if (it.id == device.id) device else it } else devices + device
        stage = Stage.Reaching
        say(null)
        refusal = null
        // Begins at once. A job cancelled before it began would skip its `finally`, and nothing could be opened any more.
        attempt = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            val prompts = Questions(coroutineContext.job).also { questions = it }
            val session = RemoteSession(settings, scope) { ended, why -> if (this@ViewerService.session === ended) { this@ViewerService.session = null; say(why, last?.name) } }
            try {
                session.start(
                    if (device.isPaired) opener.open(host!!, if (isThere) near else comesBack(host), prompts, session)
                    else opener.pair(near!!, prompts, session),
                )
                if (session.isOver) say(session.reason, last?.name) else {
                    this@ViewerService.session = session
                    if (device.isPaired && files.isNotEmpty()) session.files.send(files)
                }
            } catch (cancelled: CancellationException) { throw cancelled } catch (error: Exception) {
                // The computer proved who it is and said it doesn't know this device. Then pairing again is the only way in.
                val name = opening?.name ?: device.name
                val isUnknown = error is EngineException.Denied && error.reason == DenialReason.UNKNOWN_DEVICE
                if (isUnknown && host != null && device.isOwnPair) opener.forget(host)
                say(when {
                    isUnknown && host != null && !device.isOwnPair -> "That computer doesn’t know this device yet. Check that Tiptop is signed in there, then try again."
                    // Removed after it was pressed.
                    error is EngineException.HostChanged && host != null && opener.hosts.none { it.key.contentEquals(host.key) } -> noLongerPaired(name)
                    else -> explain(error, name)
                }, name)
            } finally {
                opening = null; codeCheck = null; attempt = null; questions = null
                refresh()
            }
        }
    }

    /** Null when the person changed their mind: there is nothing to explain. The same words as on the Mac. */
    private fun explain(error: Exception, name: String): String? = when (error) {
        is EngineException.Cancelled, is EngineException.CodeRejected -> refusal
        is EngineException.Unreachable -> "Can’t reach that computer. Is it on, and on this network?"
        is EngineException.NotRunning -> "Tiptop isn’t running there. Open it."
        is EngineException.Closed -> "That computer closed the connection."
        is EngineException.Away -> "That computer isn’t online. Is it on, and is remote access on there?"
        is EngineException.NeedsUpdate -> "Tiptop on that computer needs an update."
        is EngineException.TimedOut -> "Took too long, so the connection was closed."
        is EngineException.NotTiptop -> "That address isn’t running Tiptop."
        is EngineException.WrongVersion -> "The two devices run different versions of Tiptop. Update both."
        is EngineException.Broken -> "The connection was tampered with or broken, so it was closed."
        is EngineException.HostNotGenuine -> "That computer couldn’t prove who it is, so it was not opened."
        is EngineException.HostChanged -> "This isn’t the computer you paired with, so it was not opened."
        is EngineException.AlreadyKnown -> "This computer is already on your list. Open it there."
        is EngineException.OtherHost -> "A different computer answered, so nothing was paired."
        is EngineException.PinDiffers -> "Your PIN was changed on one of these devices. Open it once with your fingerprint or face to match them."
        is EngineException.Denied -> when (error.reason) {
            DenialReason.UNKNOWN_DEVICE -> noLongerPaired(name)
            DenialReason.PAIRING_CLOSED -> "On that computer, click “Add a device” in Settings first, then try again."
            DenialReason.DECLINED -> "The other computer said no."
            DenialReason.BAD_SIGNATURE -> "The other computer rejected this device’s key."
            DenialReason.PIN_NOT_SET -> "That computer doesn’t have your PIN yet. Open it once with your fingerprint or face."
            DenialReason.PIN_LOCKED -> "Too many wrong PINs. Open it with your fingerprint or face to turn the PIN back on."
        }
        is EngineException.Platform -> error.why
        else -> error.message ?: "Something went wrong. Try again."
    }

    /** Takes every question away and closes the connection. */
    fun cancel() { attempt?.cancel(); answer?.complete(false); pinAnswer?.complete(PinAnswer.Cancel) }

    /** The app is no longer on screen: nothing stays open, and opening again asks again. */
    fun closeAll() { cancel(); session?.leave() }

    // MARK: Questions

    /** The system's prompt is about to appear. From any thread, as is the next one. */
    fun prompting() { scope.launch(Dispatchers.Main.immediate) { if (opening != null) stage = Stage.Biometric } }
    fun refused(why: String) { scope.launch(Dispatchers.Main.immediate) { refusal = why } }

    fun answerPin(reply: PinAnswer) {
        val waiting = pinAnswer ?: return
        stage = if (reply is PinAnswer.Pin) Stage.CheckingPin else Stage.Biometric
        waiting.complete(reply)
    }

    /** From the yes on, the page and every message use the name the computer gives itself, as the system's question does. */
    fun answerCode(matches: Boolean) {
        val waiting = answer ?: return
        val named = codeCheck?.let { opening?.copy(name = it.host) }
        // Only the first answer counts: a yes after Cancel changes nothing.
        if (!waiting.complete(matches)) return
        if (matches && named != null) { opening = named; last = named; held = held.map { if (it.id == named.id) named else it } }
    }

    /** The questions of one attempt. Once it was cancelled or is over they are answered with no, also while another one goes on. */
    private inner class Questions(private val attempt: Job) : ViewerPrompts {
        private val isOn get() = questions === this && attempt.isActive && opening != null

        override suspend fun askPin(host: String, question: PinQuestion): PinAnswer = withContext(main) {
            if (!isOn) return@withContext PinAnswer.Cancel
            val waiting = CompletableDeferred<PinAnswer>().also { pinAnswer = it }
            stage = Stage.Pin(question)
            try { waiting.await() } finally { if (pinAnswer === waiting) pinAnswer = null }
        }

        override suspend fun confirmCode(host: String, code: String): Boolean = withContext(main) {
            val pressed = opening
            if (!isOn || pressed == null) return@withContext false
            val waiting = CompletableDeferred<Boolean>().also { answer = it }
            codeCheck = CodeCheck(pressed.name, host, code)
            try { waiting.await() } finally { if (answer === waiting) { answer = null; codeCheck = null } }
        }
    }
}
