package com.biskremer.tiptop.screen

import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import com.biskremer.tiptop.OpeningProblem
import com.biskremer.tiptop.Settings
import com.biskremer.tiptop.WeeklyNote
import com.biskremer.tiptop.engine.Display
import com.biskremer.tiptop.engine.FileProgress
import com.biskremer.tiptop.engine.SmallPicture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** One open computer. Leaving ends it; opening again asks again. */
class RemoteSession(private val settings: Settings, private val scope: CoroutineScope, private val onEnd: (RemoteSession, OpeningProblem?) -> Unit) : Computer.Listener {
    lateinit var computer: Computer; private set
    lateinit var keys: KeySender; private set

    var hasPicture by mutableStateOf(false); private set
    var size by mutableStateOf<Pair<Int, Int>?>(null); private set
    var isSlow by mutableStateOf(false); private set
    val files = SharedFiles(this, scope)
    val displays = SeenDisplays(scope, { keys.releaseAll() }, { computer.secondsSincePiece }) { computer.showDisplay(it) }
    val pictures = SmallPictures<ImageBitmap>(displays, { computer.showPreviews(it) }) { done -> copying?.invoke(done) ?: done(null) }
    /** Makes a small copy of what is on the screen now. */
    var copying: ((done: (ImageBitmap?) -> Unit) -> Unit)? = null
    /** Set while the clipboard is shared. */
    var received: ((String) -> Unit)? = null
    /** Just before the screen goes, whoever or whatever ends it. */
    var closing: (() -> Unit)? = null
    /** Covers the picture and then says so. */
    var covering: ((done: () -> Unit) -> Unit)? = null

    /** The first picture is on the screen. */
    var onPicture: (() -> Unit)? = null
    /** Which parts of Tiptop the person uses, for the weekly report. Never with what. */
    var used: ((WeeklyNote.Use) -> Unit)? = null

    private val slowness = Slowness()
    /** Of the newest answer, and when that came. */
    @Volatile private var roundTrip: Double? = null
    @Volatile private var answered = SystemClock.elapsedRealtime()
    private var touched = SystemClock.elapsedRealtime()
    private var clock: Job? = null
    var isOver = false; private set
    /** Why it ended, when it wasn't the person. */
    var reason: OpeningProblem? = null; private set

    /** Not in the constructor: the engine wants to know whom to tell before there is a computer. */
    fun start(computer: Computer) {
        this.computer = computer
        if (isOver) return computer.leave()   // it ended before it began
        keys = KeySender(computer) { settings.altIsCommand }
        keys.swapped = { used?.invoke(WeeklyNote.Use.KeyMapping) }
        displays.chose = { used?.invoke(WeeklyNote.Use.SecondDisplay) }
        touch()
        answered = SystemClock.elapsedRealtime()
        clock = scope.launch {
            while (true) {
                delay(1000)
                isSlow = slowness.look(roundTrip, SystemClock.elapsedRealtime() - answered)
                val minutes = settings.idleMinutes
                // A big file may take longer than the person stays.
                if (minutes > 0 && !files.isBusy && SystemClock.elapsedRealtime() - touched > minutes * 60_000L) end(OpeningProblem.Unused)
            }
        }
    }

    /** Someone is there. */
    fun touch() { touched = SystemClock.elapsedRealtime() }

    fun leave() = end(null)

    private fun end(why: OpeningProblem?) {
        if (isOver) return
        isOver = true
        clock?.cancel()
        displays.stop()
        if (::keys.isInitialized) pictures.isInFront = false
        if (::keys.isInitialized) { keys.releaseAll(); computer.leave() }
        reason = why
        closing?.invoke()
        onEnd(this, why)
    }

    private fun main(work: () -> Unit) { scope.launch(Dispatchers.Main.immediate) { if (!isOver) work() } }

    override fun size(width: Int, height: Int) = main { size = width to height }
    override fun shown() { if (!hasPicture) main { if (!hasPicture) { hasPicture = true; onPicture?.invoke() } } }
    override fun displays(now: List<Display>) = main { displays.listed(now); pictures.look() }
    override fun cover() {
        val done = CountDownLatch(1)
        main { covering?.invoke(done::countDown) ?: done.countDown() }
        // Behind another app nothing is drawn, and nobody sees it either.
        done.await(300, TimeUnit.MILLISECONDS)
    }
    override fun sees(display: UInt) = main { displays.sees(display); pictures.look() }
    override fun preview(display: UInt, picture: SmallPicture?) { val made = picture?.let { SmallPictures.bitmap(it) }; main { pictures.arrived(display, made) } }
    override fun typedInVain() = main { displays.typedInVain() }
    override fun roundTrip(milliseconds: Double) { roundTrip = milliseconds; answered = SystemClock.elapsedRealtime() }
    override fun clipboard(text: String) = main { received?.invoke(text) }
    override fun filesCopied(now: SharedFiles.Copied) = main { files.copied(now) }
    override fun filesMoved(progress: FileProgress) = main { files.moved(progress) }
    override fun ended(why: OpeningProblem) = main { end(why) }
}
