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
import com.biskremer.tiptop.engine.SignReason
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

/** Finds other computers and opens them. Every open asks for the fingerprint or face; nothing here remembers that you unlocked. `main`: where the questions are asked. */
class ViewerService(
    private val opener: Opener, private val settings: Settings, private val scope: CoroutineScope, private val patience: Long = 10_000, private val main: CoroutineContext = Dispatchers.Main.immediate,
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
        /** Only while the system really asks. */
        data object Biometric : Stage
        /** The person here has said yes to a new computer, and somebody there has to. */
        data object TheirYes : Stage
        data object CheckingPin : Stage
        data class Pin(val question: PinQuestion) : Stage
    }

    /** `picked`: the name on the page, `host`: the one the computer gives itself, under which it is saved. */
    data class CodeCheck(val picked: String, val host: String, val code: String)

    /** Something that has to be said until the next try. `id`: the computer that it is about, null for none. `name`: for a place where that isn't clear, null when the words say it. `canTryAgain`: the button says so. */
    data class Problem(val words: String, val id: String? = null, val name: String? = null, val canTryAgain: Boolean = false)

    var devices by mutableStateOf(emptyList<Device>()); private set
    /** The one being opened, as it was when it was pressed. Whatever changes meanwhile, the question names this one. */
    var opening by mutableStateOf<Device?>(null); private set
    var stage by mutableStateOf<Stage>(Stage.Reaching); private set
    var problem by mutableStateOf<Problem?>(null); private set
    /** What stands in place of its state. */
    fun problemOf(device: Device) = problem?.takeIf { it.id == device.id }
    /** One that has no computer on the screen to stand with. */
    val looseProblem get() = problem?.takeIf { problem -> devices.none { it.id == problem.id } }
    var session by mutableStateOf<RemoteSession?>(null); private set
    /** Somebody has the app in front, unlocked. */
    var isInUse = false
        set(value) { field = value; session?.pictures?.isInFront = value }
    var codeCheck by mutableStateOf<CodeCheck?>(null); private set
    var hasPin by mutableStateOf(opener.hasPin); private set

    var account: Account? = null
    /** Hears how openings went, if the person said yes to that. */
    var report: WeeklyReport? = null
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
    private var refusal: OpeningProblem? = null
    /** To a new computer. */
    private var saidYes = false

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
        forgetProblem()
        opener.hosts.find { it.id == device.id }?.let(opener::forget)
        refresh()
    }

    /** On the account it changes on all the owner's devices, and in Settings. Without one, only here. */
    fun rename(device: Device, name: String) {
        val host = opener.hosts.find { it.id == device.id } ?: return
        val account = account
        forgetProblem()
        if (host.isFromAccount && account != null) scope.launch { account.rename(device.id, name); account.problem?.let(::say) }
        else try { opener.rename(host, name); refresh() } catch (_: EngineException) { say(OpeningProblem.NotSaved.words) }
    }

    /** About no computer in particular. */
    fun say(words: String) { problem = Problem(words) }
    private fun say(what: OpeningProblem, about: Device) { problem = Problem(what.words, about.id, about.name, what.canTryAgain) }
    private fun sayGone(id: String, name: String) { problem = Problem(noLongerPaired(name), id) }
    fun forgetProblem() { problem = null }

    suspend fun changePin(): Opener.PinChange {
        val change = opener.changePin()
        return object : Opener.PinChange by change { override suspend fun save(pin: String) { change.save(pin); refresh() } }
    }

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
        val host = opener.hosts.find { it.key.contentEquals(key) } ?: return removed(pressed)
        val now = devices.find { it.id == host.id } ?: pressed
        start(now.copy(id = host.id, name = host.name, isPaired = true, nearby = now.nearby ?: pressed.nearby), host, files)
    }

    fun open(device: Device) {
        if (opening != null || session != null) return
        // The stored one, so that nothing else can answer in its place. One pressed as new has none, also if it came onto the list since.
        val host = if (device.isPaired) opener.hosts.find { it.id == device.id } else null
        // Pairing would be another question than the one that was pressed.
        if (device.isPaired && host == null) return removed(device)
        start(device, host)
    }

    /** It was removed since it was pressed, or since the person went to pick files. */
    private fun removed(device: Device) { sayGone(device.id, device.name); refresh() }
    private class Removed : Exception()

    /**
     * While the person picks files the app is away from the network and from the account. Coming back takes a moment, and until then nobody seems to be there.
     * Returns where the computer is on this network, null over the internet. It is found by its key, and only for a while.
     */
    private suspend fun comesBack(host: Opener.Host): Nearby? {
        var found: Device? = null
        withTimeoutOrNull(patience) {
            while (found == null) {
                if (opener.hosts.none { it.key.contentEquals(host.key) }) throw Removed()
                found = devices.find { it.id == host.id && it.isReachable }
                if (found == null) delay(100)
            }
        }
        return (found ?: throw if (host.isFromAccount && account?.isConnected == false) NoInternet() else EngineException.Away()).nearby
    }

    private class NoInternet : Exception()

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
        forgetProblem()
        refusal = null
        saidYes = false
        // Pairing isn't counted.
        if (device.isPaired) report?.begins()
        // Begins at once. A job cancelled before it began would skip its `finally`, and nothing could be opened any more.
        attempt = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            val prompts = Questions(coroutineContext.job).also { questions = it }
            val session = RemoteSession(settings, scope) { ended, why -> if (this@ViewerService.session === ended) { this@ViewerService.session = null; report?.ends(why); why?.let { say(it, last ?: device) } } }
            session.onPicture = { report?.showsPicture() }
            session.used = { report?.uses(it) }
            try {
                session.start(
                    if (device.isPaired) opener.open(host!!, if (isThere) near else comesBack(host), prompts, session)
                    else opener.pair(near!!, prompts, session),
                )
                if (session.isOver) { report?.ends(session.reason); session.reason?.let { say(it, last ?: device) } } else {
                    report?.letIn { session.computer.way }
                    this@ViewerService.session = session
                    session.pictures.isInFront = isInUse
                    if (device.isPaired && files.isNotEmpty()) session.files.send(files)
                }
            } catch (cancelled: CancellationException) { throw cancelled } catch (error: Exception) {
                // The computer proved who it is and said it doesn't know this device. Then pairing again is the only way in.
                val named = opening ?: device
                val isUnknown = error is EngineException.Denied && error.reason == DenialReason.UNKNOWN_DEVICE
                // Removed after it was pressed.
                val isGone = error is EngineException.HostChanged && host != null && opener.hosts.none { it.key.contentEquals(host.key) }
                if (isUnknown && host != null && device.isOwnPair) opener.forget(host)
                report?.ends(when {
                    isUnknown -> OpeningProblem.NotSignedInThere
                    error is Removed || isGone -> null
                    error is EngineException.Cancelled || error is EngineException.CodeRejected -> refusal
                    error is NoInternet -> OpeningProblem.NoInternet
                    else -> OpeningProblem.of(error)
                })
                when {
                    error is Removed || (isUnknown && (host == null || device.isOwnPair)) -> sayGone(named.id, named.name)
                    isGone -> sayGone(named.id, named.name)
                    // When the person changed their mind there is nothing to explain.
                    error is EngineException.Cancelled || error is EngineException.CodeRejected -> refusal?.let { say(it, named) }
                    else -> say(if (error is NoInternet) OpeningProblem.NoInternet else OpeningProblem.of(error), named)
                }
            } finally {
                // The person called it off. Otherwise it was said before.
                if (this@ViewerService.session == null) report?.ends(null)
                opening = null; codeCheck = null; attempt = null; questions = null
                refresh()
            }
        }
    }

    /** Takes every question away and closes the connection. */
    fun cancel() { attempt?.cancel(); answer?.complete(false); pinAnswer?.complete(PinAnswer.Cancel) }

    /** The app is no longer on screen: nothing stays open, and opening again asks again. */
    fun closeAll() { cancel(); session?.leave() }

    // MARK: Questions

    /** The system begins to ask for the person, or has stopped. From any thread, as is the next one. Anything else that it asks for meanwhile, such as adding a device, changes nothing here. */
    fun asks(isAsking: Boolean, reason: SignReason) { scope.launch(main) { if (opening != null && reason.opens) { stage = if (isAsking) Stage.Biometric else if (saidYes) Stage.TheirYes else Stage.Reaching; if (!isAsking) report?.answered() } } }
    fun refused(why: OpeningProblem, reason: SignReason) { scope.launch(main) { if (reason.opens) refusal = why } }
    private val SignReason.opens get() = this is SignReason.Open || this is SignReason.Pair

    fun answerPin(reply: PinAnswer) {
        val waiting = pinAnswer ?: return
        stage = if (reply is PinAnswer.Pin) Stage.CheckingPin else Stage.Reaching
        if (reply is PinAnswer.Pin) report?.answered()
        waiting.complete(reply)
    }

    /** From the yes on, the page and every message use the name the computer gives itself, as the system's question does. */
    fun answerCode(matches: Boolean) {
        val waiting = answer ?: return
        val named = codeCheck?.let { opening?.copy(name = it.host) }
        // Only the first answer counts: a yes after Cancel changes nothing.
        if (!waiting.complete(matches)) return
        if (matches) saidYes = true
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
