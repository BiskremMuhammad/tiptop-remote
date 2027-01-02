package com.biskremer.tiptop

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import androidx.core.graphics.createBitmap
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
import com.biskremer.tiptop.engine.SignReason
import com.biskremer.tiptop.engine.Verdict
import com.biskremer.tiptop.engine.ViewerPrompts
import com.biskremer.tiptop.engine.WallpaperEvents
import com.biskremer.tiptop.engine.WallpapersInterface
import com.biskremer.tiptop.security.AppLock
import java.io.ByteArrayOutputStream
import java.lang.ref.WeakReference
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * Shows every screen without another computer. Debug builds only: the release build has an empty one in its place.
 *
 * ```
 * adb shell am start -S -n com.biskremer.tiptop/.MainActivity --es demo 1
 * ```
 *
 * | Extra | |
 * |---|---|
 * | `demo` | `1`: pretend computers. `pin`: as if the fingerprint was dismissed; the PIN is 246810. `forgotten`: they don't know this device any more. `gone`: the same, and they leave the network. `leaves`: a new computer says no and leaves the network. `empty`: none. `five`: five computers, four with a wallpaper of their own. `eight`: eight, of which two are away and one is new. `store`: the four of the pictures in the stores, and the last one is away |
 * | `account` | `signin`, `waiting`, `code`, `agreed`, `ended`, `unsure`, `request`, `approve`, `recovery`, `unsaved`, `only` or `devices` |
 * | `asks` | with `account devices`: after how many seconds a new iPhone asks to be added, whatever is on the screen then |
 * | `computer` | `10.0.2.2:47110:<id>:laptop-pro`: the real app and keys, with only this computer, as if it was found on the network |
 * | `first` | `welcome`: the first start is still to come, with `demo empty` and `account signin`. Without it the demo is past it |
 * | `files` | `1`: a file was copied on the pretend computer |
 * | `displays` | how many an open computer has, up to 4. The fourth can't be shown. `change`: how many milliseconds until another one is there |
 * | `lock` | locks the demo too, which it otherwise isn't. How the owner answers: `yes`, `cancel`, `error`, `nolock`, or `real` to ask the system |
 * | `time` | `1`: measures how long lighting the screens takes for one turn. `adb logcat -s tiptop-time` shows it |
 * | `pictures` | `1`, with `demo`: screenshots work everywhere. Never with `computer`: what that one shows is no pretend picture |
 * | `still` | with `demo` and without `computer`: an open computer shows this picture file, still and in its own size, instead of the bands. For the pictures in the stores. Put it in the app's own folder first, with `run-as com.biskremer.tiptop cp` |
 * | `notices` | with `account devices`: `offer` for the card that offers notifications, `allowed` or `refused` for the row in Settings, `moment`, `nothing` or `offline` for the card after a tap, `rings`: a real notification after 5 seconds, if Android allows them |
 * | `calls` | what a new computer calls itself, instead of the name on the page |
 * | `far` | the first computer is only there over the internet, with `account devices`. After how many seconds the account is connected again when the app comes back |
 * | `problem` | how opening ends, the name of a case of [OpeningProblem], such as `NoAnswer` |
 * | `wait` | how many seconds a computer takes to answer, and a new one until somebody there says yes |
 * | `new` | what the new computer is called on the page instead of "Tower PC" |
 * | `forgets` | after how many seconds the first computer is no longer paired, whatever a finger does then |
 * | `room` | `much` or `little`: draws the computers as on a phone with 3 GB of memory or more, or with less |
 * | `own` | how "Start your own" and "Take off" end: `made`, `closed`, `failed`, `offline`, `unsure`, `once`, `pairs`. Without it they work |
 * | `slow` | `1`: the connection to an open computer is slow |
 * | `update` | as a copy from Google Play: `here`, `none`, `offline` or `broken` is what a look for a newer version finds. With `nostore` one is here, and Google Play doesn't open |
 * | `report` | the weekly report, which never goes out from here. `ask`: the question, `off` or `on`: the switch, `sent`: one went out, `third`: two computers were opened, so after the next one the question comes |
 * | `name` | what the first computer is called instead of "MacBook Air" |
 */
object Demo {
    fun isAsked(intent: Intent) = intent.hasExtra("demo")

    private var isOn = false
    /** The one with pretend computers. */
    private var made: WeakReference<AppModel>? = null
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
        val settings = Settings(context, "demo").apply { skippedWelcome = !intent.hasExtra("first") }
        lateinit var viewer: ViewerService
        val opener = DemoOpener(mode, intent.getStringExtra("name") ?: "MacBook Air", intent.hasExtra("far"), intent.getStringExtra("calls"), intent.getStringExtra("new") ?: "Tower PC", { viewer.found(emptyList()) }, intent.getStringExtra("problem")?.let(OpeningProblem::valueOf), intent.getStringExtra("wait")?.toLong() ?: 0) { viewer.asks(it, SignReason.Open("")) }
        viewer = ViewerService(opener, settings, scope)
        val account = intent.getStringExtra("account")?.let { PretendAccount(PretendAccount.Scene.valueOf(it), intent.getStringExtra("far")?.toLong(), scope, intent.getStringExtra("own")) { viewer.refresh() } }
        viewer.account = account
        intent.getStringExtra("asks")?.toLong()?.let { scope.launch { delay(it * 1000); account?.requestArrives() } }
        if (mode != "empty") viewer.found(opener.found.filter { it.id != "a" || !intent.hasExtra("far") })
        intent.getStringExtra("forgets")?.toLong()?.let { scope.launch { delay(it * 1000); opener.forget(opener.hosts.first()); viewer.refresh() } }
        if (intent.hasExtra("time")) scope.launch { LightTiming.run() }
        val art = DeviceArt(context, hasRoom = intent.getStringExtra("room")?.let { it == "much" })
        val wallpapers = RealWallpapers(art.hasScreens, scope, { opener.hosts.map { it.id } }) { PretendWallpapers(it, if (mode == "five" || mode == "eight") FIVE else emptyMap()) }
        wallpapers.whenKept = art::keep
        return AppModel(settings, art, viewer, wallpapers, account, scope, opener, null).also { model ->
            made = WeakReference(model)
            intent.getStringExtra("update")?.let { model.updates = pretendUpdates(it, settings, scope, context) }
            intent.getStringExtra("report")?.let { model.report = pretendReport(it, scope, context) }
            intent.getStringExtra("notices")?.let { model.notices = PretendNotices.make(it, account!!, context.applicationContext as TiptopApp, scope) }
        }
    }

    private fun pretendReport(scene: String, scope: CoroutineScope, context: Context): WeeklyReport {
        require(scene in setOf("ask", "off", "on", "sent", "third")) { "No such report: $scene" }
        val folder = context.noBackupFilesDir.resolve("report-demo").apply { deleteRecursively() }
        val memory = object : WeeklyReport.Memory {
            override var wasAsked = scene != "ask" && scene != "third"
            override var opened = when (scene) { "ask" -> 3; "third" -> 2; else -> 0 }
            override var isOn = scene == "on" || scene == "sent"
        }
        if (memory.isOn) {
            val week = JSONObject().put("since", 0).put("weeks", JSONObject())
            if (scene == "sent") {
                val count = NoteCount(
                    12, 9, 0, mapOf(WeeklyNote.Reason.NoAnswer to 2, WeeklyNote.Reason.Line to 1), mapOf(WeeklyNote.Picture.To2 to 9), 85 * 60.0, setOf(0, 1, 3, 4), 8, 1,
                    setOf(WeeklyNote.System.Mac), setOf(WeeklyNote.Use.Clipboard, WeeklyNote.Use.Zoom),
                )
                week.put("last", count.note(0, WeeklyNote.Version.Newest, firstNote = false, firstInBlock = false).json()).put("lastOn", NoteWeek.start(1)).put("sent", 0)
            }
            folder.mkdirs()
            folder.resolve("week.json").writeText(week.toString())
        }
        return WeeklyReport(folder, memory, scope, { WeeklyNote.Version.Newest }, null).also { if (scene == "ask") it.ask() }
    }

    private fun pretendUpdates(what: String, settings: Settings, scope: CoroutineScope, context: Context): Updates {
        // Each start looks again, as the first one of the day does.
        settings.lookedAt = 0
        val version = Updates.Version("1.27.0105", BuildConfig.VERSION_CODE + if (what == "none") 0 else 1)
        return Updates(BuildConfig.VERSION_CODE, settings, scope, System::currentTimeMillis, {
            delay(1500)
            when (what) { "offline" -> Updates.Answer.NoNetwork; "broken" -> Updates.Answer.Useless; else -> Updates.Answer.Read(version, null) }
        }) { what != "nostore" && Updates.openStore(context) }
    }

    fun show(model: AppModel, intent: Intent) {
        DemoComputer.copiesFiles = intent.hasExtra("files")
        DemoComputer.isSlow = intent.hasExtra("slow")
        DemoComputer.displays = intent.getStringExtra("displays")?.toInt()?.coerceIn(1, 4) ?: 1
        DemoComputer.displayDelay = intent.getStringExtra("change")?.toLong() ?: 400
        val computer = intent.getStringExtra("computer")
        // Said every time, so that nothing stays on from the start before. The app may also run already, with real computers.
        val isPretend = isAsked(intent) && computer == null && made?.get() === model
        RemoteScreenView.showsInPictures = isPretend && intent.hasExtra("pictures")
        DemoComputer.still = if (isPretend) intent.getStringExtra("still")?.let { BitmapFactory.decodeFile(it) ?: error("No picture at $it") } else null
        if (computer == null) return
        // First, so that a mistake in the address never leads to a real computer nearby.
        model.looksAround = false
        val parts = computer.split(":")
        require(parts.size == 4) { "This isn’t address:port:id:look: $computer" }
        val (address, port, id, look) = parts
        model.viewer.found(listOf(Nearby(id, "Test Mac", address, port.toInt(), look)))
    }
}

/** The one that isn't here is a Mac with our own. */
private val FIVE = mapOf("b" to (0xFF1F6F8B to 0xFFF2C78F), "c" to (0xFF5B2A86 to 0xFFF08A5D), "d" to (0xFF14342B to 0xFFBBDFC5), "e" to (0xFF7A1E2C to 0xFFF6E7CB))

/** As large as a real one, and as plain as the engine wants it: without what Android writes about the colours. */
private fun wallpaper(colors: Pair<Long, Long>): ByteArray {
    val picture = createBitmap(1280, 800)
    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { shader = LinearGradient(0f, 0f, 1280f, 800f, colors.first.toInt(), colors.second.toInt(), Shader.TileMode.CLAMP) }
    Canvas(picture).run { drawPaint(paint); drawCircle(880f, 300f, 170f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb(150, 255, 255, 255) }) }
    val file = ByteArrayOutputStream().also { picture.compress(Bitmap.CompressFormat.JPEG, 80, it) }.toByteArray()
    val plain = ByteArrayOutputStream().apply { write(file, 0, 2) }
    var at = 2
    while (file[at + 1] != 0xDA.toByte()) {
        val next = at + 2 + (file[at + 2].toInt() and 0xFF shl 8) + (file[at + 3].toInt() and 0xFF)
        if (file[at + 1].toInt() and 0xFF !in 0xE1..0xEF) plain.write(file, at, next - at)
        at = next
    }
    return plain.apply { write(file, at, file.size - at) }.toByteArray()
}

/** The computers in `colors` have a wallpaper. The switches work for all of them. */
private class PretendWallpapers(private val events: WallpaperEvents, colors: Map<String, Pair<Long, Long>>) : WallpapersInterface {
    private val all = colors.mapValues { (id, both) -> KeptWallpaper(wallpaper(both), null, id != "e") }
    private val off = ConcurrentHashMap.newKeySet<String>()
    @Volatile private var isAllOn = true
    override fun setInUse(isInUse: Boolean) {}
    override fun setNear(computers: List<NearHost>) {}
    override fun wallpaper(id: String) = all[id]
    override fun isOn() = isAllOn
    override fun setOn(on: Boolean) { isAllOn = on; events.changed() }
    override fun isOnFor(id: String) = id !in off
    override fun setOnFor(id: String, on: Boolean) { if (on) off -= id else off += id; events.changed() }
}

private class DemoOpener(private val mode: String, name: String, private val isFar: Boolean, private val calls: String?, new: String, private val leave: () -> Unit, private val problem: OpeningProblem?, private val wait: Long, private val asks: (Boolean) -> Unit) : Opener {
    private fun host(id: String, name: String, look: String, system: HostSystem = HostSystem.MAC) = Opener.Host(id, name, id.toByteArray(), look, isFromAccount = isFar && id == "a", system = system)
    override var hosts = when (mode) {
        "empty" -> emptyList()
        "five" -> listOf(
            host("a", name, "laptop-slim"), host("b", "Curved PC", "desktop-curved", HostSystem.WINDOWS), host("c", "Linux tent", "laptop-tent", HostSystem.LINUX),
            host("d", "Studio Mac", "desktop-upright"), host("e", "Gaming PC", "tower-showcase", HostSystem.WINDOWS),
        )
        "eight" -> listOf(
            host("a", name, "laptop-slim"), host("b", "Office PC", "desktop-curved", HostSystem.WINDOWS), host("c", "Linux tent", "laptop-tent", HostSystem.LINUX), host("d", "Studio Mac", "desktop-studio"),
            host("e", "Workshop PC", "tower-showcase", HostSystem.WINDOWS), host("f", "Travel laptop", "laptop-pro"), host("g", "Home server", "tower-mini"),
        )
        "store" -> listOf(host("a", "Studio", "desktop-studio"), host("b", "Office PC", "desktop-curved", HostSystem.WINDOWS), host("c", "Travel", "laptop-slim"), host("d", "Workshop", "tower-classic"))
        else -> listOf(host("a", name, "laptop-slim"), host("b", "Studio Mac", "desktop-studio"), host("d", "Old iMac", "desktop-frame"))
    }; private set
    val found = if (mode == "five" || mode == "store") hosts.filter { mode != "store" || it.id != "d" }.map { Nearby(it.id, it.name, "", 1, it.look) }
        else if (mode == "eight") hosts.filter { it.id !in setOf("d", "f") }.map { Nearby(it.id, it.name, "", 1, it.look) } + Nearby("h", new, "", 1, "desktop-frame") else listOf(Nearby("a", "MacBook Air", "", 1, "laptop-slim"), Nearby("b", "Studio Mac", "", 2, "desktop-studio"), Nearby("c", new, "", 3, "tower-classic"))

    override var hasPin = true; private set
    override suspend fun changePin(): Opener.PinChange {
        delay(600)
        return object : Opener.PinChange {
            override suspend fun save(pin: String) { delay(700); hasPin = true }
            override fun end() {}
        }
    }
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
    override fun rename(host: Opener.Host, name: String) { if (name.isNotBlank()) hosts = hosts.map { if (it.id == host.id) host(it.id, name.trim(), it.look!!, it.system!!) else it } }
    override fun forget(host: Opener.Host) { hosts = hosts.filter { it.id != host.id } }

    override suspend fun open(host: Opener.Host, nearby: Nearby?, prompts: ViewerPrompts, listener: Computer.Listener): Computer {
        delay(300)
        delay(wait * 1000)
        if (mode == "gone") leave()
        problem?.let { throw EngineException.Platform("${it.name}: ") }
        if (mode == "forgotten" || mode == "gone") throw EngineException.Denied(DenialReason.UNKNOWN_DEVICE)
        if (mode == "pin") askPin(prompts, host.name) else ask(2000)
        return DemoComputer(host.key, host.name, listener)
    }

    override suspend fun pair(nearby: Nearby, prompts: ViewerPrompts, listener: Computer.Listener): Computer {
        delay(300)
        if (mode == "leaves") { leave(); throw EngineException.Denied(DenialReason.DECLINED) }
        val name = calls ?: nearby.name
        if (!prompts.confirmCode(name, "482913")) throw EngineException.CodeRejected()
        ask(1200)
        delay(wait * 1000)
        hosts = hosts + host(nearby.id, name, nearby.look!!)
        return DemoComputer(nearby.id.toByteArray(), name, listener)
    }

    private suspend fun ask(time: Long) { asks(true); try { delay(time) } finally { asks(false) } }

    private suspend fun askPin(prompts: ViewerPrompts, host: String) {
        var question: PinQuestion = PinQuestion.First
        var left = 5u
        while (true) when (val answer = prompts.askPin(host, question)) {
            is PinAnswer.Pin -> { delay(500); if (answer.digits == "246810") return; left--; if (left == 0u) throw EngineException.Denied(DenialReason.PIN_LOCKED); question = PinQuestion.Wrong(left) }
            PinAnswer.Biometric -> return ask(1500)
            PinAnswer.Cancel -> throw EngineException.Cancelled()
        }
    }
}
