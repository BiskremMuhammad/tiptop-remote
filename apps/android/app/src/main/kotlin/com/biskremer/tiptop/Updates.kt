package com.biskremer.tiptop

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.net.toUri
import com.biskremer.tiptop.engine.AppVersion
import com.biskremer.tiptop.engine.DevicePlatform
import com.biskremer.tiptop.engine.Newest
import com.biskremer.tiptop.engine.newestVersion
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Whether Google Play has a newer Tiptop, from a small file on our website. It only says so: Google Play loads it and puts it in.
 * Only for a copy that came from there. It looks while somebody has the app in front, and never while a computer is open.
 */
class Updates(private val build: Int, private val memory: Memory, private val scope: CoroutineScope, private val now: () -> Long, private val ask: suspend () -> Answer, private val openStore: () -> Boolean) {
    data class Version(val name: String, val build: Int)
    sealed interface Answer {
        /** Read whole and right. `test`: what the people get who try a version before everybody. */
        data class Read(val public: Version, val test: Version?) : Answer
        data object NoNetwork : Answer
        /** There, but not as it has to be. */
        data object Useless : Answer
    }
    /** What stays when the app ends. */
    interface Memory { var lookedAt: Long }
    enum class Note { None, Checking, UpToDate, NoInternet, Failed }

    /** Known until a later look says otherwise. */
    var newer by mutableStateOf<String?>(null); private set
    var note by mutableStateOf(Note.None); private set
    /** The last look found nothing newer. Until one did, and when there is something, nobody knows. */
    var isNewest = false; private set
    /** Nothing can be pressed yet, although it doesn't say so in the first second. */
    var isLooking by mutableStateOf(false); private set
    private var storeFailed = false
    /** "Up to date" from a file that is behind. It is put right soon, so this doesn't stay for whoever comes back. */
    private var isBrief = false
    private var wasPressed = false
    private var look: Job? = null
    private var turns: Job? = null
    private var notes: Job? = null

    /** `mayLook`: no computer is open. */
    fun inUse(isIt: Boolean, mayLook: () -> Boolean) {
        turns?.cancel()
        if (!isIt) { look?.cancel(); if (isBrief) say(Note.None); return }
        turns = scope.launch {
            var isFirst = true
            while (true) {
                if (mayLook()) { if (isDue(if (isFirst) SELDOM else HOUR)) start(false); isFirst = false }
                delay(MINUTE)
            }
        }
    }

    /** A clock that was set back must not stop it for long. */
    private fun isDue(after: Long) = (now() - memory.lookedAt).let { it >= after || it < 0 }

    /** "Check for updates". */
    fun check() = start(true)
    fun tryAgain() = if (storeFailed) open() else check()

    /** "Update". What it says stays, for whoever comes back without it. */
    fun open() {
        storeFailed = !openStore()
        say(if (storeFailed) Note.Failed else Note.None)
    }

    private fun start(pressed: Boolean) {
        if (isLooking) { wasPressed = wasPressed || pressed; return }
        isLooking = true
        wasPressed = pressed
        storeFailed = false
        say(Note.None)
        memory.lookedAt = now()
        // At once: a look that is stopped before it began would never reach its end, and block all later ones.
        look = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            val slow = launch { delay(1000); note = Note.Checking }
            var says = Note.None
            var isBehind = false
            try {
                val answer = try { ask() } catch (stop: CancellationException) { throw stop } catch (_: Exception) { Answer.Useless }
                says = when (answer) {
                    is Answer.Read -> {
                        val mine = mine(answer)
                        newer = mine?.takeIf { it.build > build }?.name
                        isBehind = mine == null
                        isNewest = mine != null && newer == null
                        if (newer == null && (mine != null || wasPressed)) Note.UpToDate else Note.None
                    }
                    Answer.NoNetwork -> if (wasPressed) Note.NoInternet else Note.None
                    Answer.Useless -> if (wasPressed) Note.Failed else Note.None
                }
            } finally {
                slow.cancel()
                isLooking = false
                say(says)
                isBrief = isBehind
            }
        }
    }

    /**
     * The one to compare with. Worked out anew from each file and never remembered: Google Play may have the public one before the file does.
     * Null when this copy is newer than all in the file. Then it only answers a press.
     */
    private fun mine(answer: Answer.Read) = if (build <= answer.public.build) answer.public else answer.test?.takeIf { build <= it.build }

    private fun say(what: Note) {
        notes?.cancel()
        isBrief = false
        note = what
        if (what == Note.UpToDate) notes = scope.launch { delay(HOUR); note = Note.None }
    }

    companion object {
        private const val MINUTE = 60_000L
        private const val SELDOM = 10 * MINUTE
        private const val HOUR = 60 * MINUTE
        private const val STORE = "com.android.vending"

        /** Null for a copy that didn't come from Google Play. */
        fun real(context: Context, memory: Memory, scope: CoroutineScope) = if (!isFromStore(context)) null else Updates(BuildConfig.VERSION_CODE, memory, scope, System::currentTimeMillis, {
            when (val file = newestVersion(DevicePlatform.ANDROID)) {
                is Newest.Known -> Answer.Read(version(file.forAll), file.forTesters?.let(::version))
                Newest.Offline -> Answer.NoNetwork
                Newest.Unclear -> Answer.Useless
            }
        }) { openStore(context) }

        private fun version(from: AppVersion) = Version(from.name, from.build.toInt())

        /** Google Play put it here, so it can bring the next one too. */
        fun isFromStore(context: Context) = try {
            val packages = context.packageManager
            STORE == if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) packages.getInstallSourceInfo(context.packageName).installingPackageName else @Suppress("DEPRECATION") packages.getInstallerPackageName(context.packageName)
        } catch (_: Exception) { false }

        /** Only in Google Play itself, so that no other app can take the page. */
        fun openStore(context: Context) = try {
            context.startActivity(Intent(Intent.ACTION_VIEW, "market://details?id=com.biskremer.tiptop".toUri()).setPackage(STORE).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (_: ActivityNotFoundException) { false } catch (_: SecurityException) { false }
    }
}
