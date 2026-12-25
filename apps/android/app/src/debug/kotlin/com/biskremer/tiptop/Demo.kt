package com.biskremer.tiptop

import android.content.Context
import android.content.Intent
import com.biskremer.tiptop.account.PretendAccount
import com.biskremer.tiptop.screen.Computer
import com.biskremer.tiptop.screen.DemoComputer
import com.biskremer.tiptop.screen.RemoteScreenView
import com.biskremer.tiptop.ui.DeviceArt
import com.biskremer.tiptop.engine.EngineException
import com.biskremer.tiptop.engine.DenialReason
import com.biskremer.tiptop.engine.HostSystem
import com.biskremer.tiptop.engine.KeptWallpaper
import com.biskremer.tiptop.engine.NearHost
import com.biskremer.tiptop.engine.PinAnswer
import com.biskremer.tiptop.engine.PinQuestion
import com.biskremer.tiptop.engine.Verdict
import com.biskremer.tiptop.engine.ViewerPrompts
import com.biskremer.tiptop.engine.WallpaperEvents
import com.biskremer.tiptop.engine.WallpapersInterface
import com.biskremer.tiptop.security.AppLock
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Shows every screen without another computer. Debug builds only: the release build has an empty one in its place.
 *
 * ```
 * adb shell am start -S -n com.biskremer.tiptop/.MainActivity --es demo 1
 * ```
 *
 * | Extra | |
 * |---|---|
 * | `demo` | `1`: pretend computers. `pin`: as if the fingerprint was dismissed; the PIN is 246810. `forgotten`: they don't know this device any more. `empty`: none |
 * | `account` | `signin`, `waiting`, `code`, `request`, `approve`, `recovery`, `unsaved` or `devices` |
 * | `computer` | `10.0.2.2:47110:<id>:laptop-pro`: the real app and keys, with only this computer, as if it was found on the network |
 * | `files` | `1`: a file was copied on the pretend computer |
 * | `lock` | locks the demo too, which it otherwise isn't. How the owner answers: `yes`, `cancel`, `error`, `nolock`, or `real` to ask the system |
 * | `time` | `1`: measures how long lighting the screens takes for one turn. `adb logcat -s tiptop-time` shows it |
 * | `pictures` | `1`: screenshots work everywhere |
 * | `calls` | what a new computer calls itself, instead of the name on the page |
 * | `far` | the first computer is only there over the internet, with `account devices`. After how many seconds the account is connected again when the app comes back |
 * | `new` | what the new computer is called on the page instead of "Tower PC" |
 * | `forgets` | after how many seconds the first computer is no longer paired, whatever a finger does then |
 * | `name` | what the first computer is called instead of "MacBook Air" |
 */
object Demo {
    fun isAsked(intent: Intent) = intent.hasExtra("demo")

    private var isOn = false
    private var owner: String? = null
    /** Before anything is shown, and only then. */
    fun prepare(intent: Intent) { isOn = isAsked(intent); owner = intent.getStringExtra("lock") }
    val isUnlocked get() = isOn && owner == null
    /** Null: ask the system. */
    suspend fun ownerAnswers(): AppLock.Answer? {
        val answer = when (owner) { "yes" -> AppLock.Answer.Yes; "cancel" -> AppLock.Answer.Cancelled; "error" -> AppLock.Answer.Failed; "nolock" -> AppLock.Answer.Impossible; else -> return null }
        delay(400)
        return answer
    }

    fun model(context: Context, intent: Intent, scope: CoroutineScope): AppModel? {
        val mode = intent.getStringExtra("demo") ?: return null
        val settings = Settings(context, "demo")
        lateinit var viewer: ViewerService
        val opener = DemoOpener(mode, intent.getStringExtra("name") ?: "MacBook Air", intent.hasExtra("far"), intent.getStringExtra("calls"), intent.getStringExtra("new") ?: "Tower PC") { viewer.prompting() }
        viewer = ViewerService(opener, settings, scope)
        val account = intent.getStringExtra("account")?.let { PretendAccount(PretendAccount.Scene.valueOf(it), intent.getStringExtra("far")?.toLong(), scope) { viewer.refresh() } }
        viewer.account = account
        if (mode != "empty") viewer.found(opener.found.filter { it.id != "a" || !intent.hasExtra("far") })
        intent.getStringExtra("forgets")?.toLong()?.let { scope.launch { delay(it * 1000); opener.forget(opener.hosts.first()); viewer.refresh() } }
        if (intent.hasExtra("time")) scope.launch { LightTiming.run() }
        val art = DeviceArt(context)
        val wallpapers = RealWallpapers(art.hasScreens, scope, { opener.hosts.map { it.id } }, ::PretendWallpapers)
        return AppModel(settings, art, viewer, wallpapers, account, scope, opener, null) { delay(600); true }
    }

    fun show(model: AppModel, intent: Intent) {
        DemoComputer.copiesFiles = intent.hasExtra("files")
        RemoteScreenView.showsInPictures = intent.getStringExtra("pictures") != null
        val computer = intent.getStringExtra("computer") ?: return
        // First, so that a mistake in the address never leads to a real computer nearby.
        model.looksAround = false
        val parts = computer.split(":")
        require(parts.size == 4) { "This isn’t address:port:id:look: $computer" }
        val (address, port, id, look) = parts
        model.viewer.found(listOf(Nearby(id, "Test Mac", address, port.toInt(), look)))
    }
}

/** Has none, but its switches work. */
private class PretendWallpapers(private val events: WallpaperEvents) : WallpapersInterface {
    private val off = ConcurrentHashMap.newKeySet<String>()
    @Volatile private var isAllOn = true
    override fun setInUse(isInUse: Boolean) {}
    override fun setNear(computers: List<NearHost>) {}
    override fun wallpaper(id: String): KeptWallpaper? = null
    override fun isOn() = isAllOn
    override fun setOn(on: Boolean) { isAllOn = on; events.changed() }
    override fun isOnFor(id: String) = id !in off
    override fun setOnFor(id: String, on: Boolean) { if (on) off -= id else off += id; events.changed() }
}

private class DemoOpener(private val mode: String, name: String, private val isFar: Boolean, private val calls: String?, new: String, private val prompting: () -> Unit) : Opener {
    private fun host(id: String, name: String, look: String) = Opener.Host(id, name, id.toByteArray(), look, isFromAccount = isFar && id == "a", system = HostSystem.MAC)
    override var hosts = if (mode == "empty") emptyList() else listOf(host("a", name, "laptop-slim"), host("b", "Studio Mac", "desktop-studio"), host("d", "Old iMac", "desktop-frame")); private set
    val found = listOf(Nearby("a", "MacBook Air", "", 1, "laptop-slim"), Nearby("b", "Studio Mac", "", 2, "desktop-studio"), Nearby("c", new, "", 3, "tower-classic"))

    override var hasPin = true; private set
    override suspend fun setPin(pin: String) { delay(700); hasPin = true }
    private var failures = 0u
    override val isPinLocked get() = failures >= 5u
    override suspend fun isThePin(typed: String): Verdict {
        delay(500)
        if (isPinLocked) return Verdict.Locked
        if (typed == "246810") { failures = 0u; return Verdict.Right }
        failures++
        return if (isPinLocked) Verdict.Locked else Verdict.Wrong(5u - failures)
    }
    override suspend fun forgivePin() { failures = 0u }
    override fun rename(host: Opener.Host, name: String) { if (name.isNotBlank()) hosts = hosts.map { if (it.id == host.id) host(it.id, name.trim(), it.look!!) else it } }
    override fun forget(host: Opener.Host) { hosts = hosts.filter { it.id != host.id } }

    override suspend fun open(host: Opener.Host, nearby: Nearby?, prompts: ViewerPrompts, listener: Computer.Listener): Computer {
        delay(300)
        if (mode == "forgotten") throw EngineException.Denied(DenialReason.UNKNOWN_DEVICE)
        if (mode == "pin") askPin(prompts, host.name) else { prompting(); delay(2000) }
        return DemoComputer(host.key, host.name, listener)
    }

    override suspend fun pair(nearby: Nearby, prompts: ViewerPrompts, listener: Computer.Listener): Computer {
        delay(300)
        val name = calls ?: nearby.name
        if (!prompts.confirmCode(name, "482913")) throw EngineException.CodeRejected()
        prompting(); delay(1200)
        hosts = hosts + host(nearby.id, name, nearby.look!!)
        return DemoComputer(nearby.id.toByteArray(), name, listener)
    }

    private suspend fun askPin(prompts: ViewerPrompts, host: String) {
        var question: PinQuestion = PinQuestion.First
        var left = 5u
        while (true) when (val answer = prompts.askPin(host, question)) {
            is PinAnswer.Pin -> { delay(500); if (answer.digits == "246810") return; left--; if (left == 0u) throw EngineException.Denied(DenialReason.PIN_LOCKED); question = PinQuestion.Wrong(left) }
            PinAnswer.Biometric -> { delay(1500); return }
            PinAnswer.Cancel -> throw EngineException.Cancelled()
        }
    }
}
