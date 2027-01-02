package com.biskremer.tiptop

import android.app.Application
import android.content.Intent
import android.os.SystemClock
import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.biskremer.tiptop.account.AsNew
import com.biskremer.tiptop.account.SignIn
import com.biskremer.tiptop.security.Asker
import com.biskremer.tiptop.security.LockKeeper
import com.biskremer.tiptop.security.ViewerKey
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class TiptopApp : Application() {
    sealed interface Start {
        data object Waiting : Start
        /** Without a screen lock nothing can protect the key that opens computers. */
        data object NoLock : Start
        data object NoFingerprint : Start
        data object Failed : Start
        class Ready(val model: AppModel) : Start
    }

    val asker = Asker()
    private val scope = MainScope()
    val lock by lazy {
        LockKeeper(scope, asker.questions, object : LockKeeper.Phone {
            override val isReady get() = start != Start.Waiting
            override val pin get() = model?.pin
            override val computerIsOpen get() = model?.viewer?.session != null
            override val isOff get() = Demo.isUnlocked
            override suspend fun ask(offersPin: Boolean, ownPage: () -> Boolean) = Demo.ownerAnswers() ?: asker.unlock(offersPin, ownPage)
        }, SystemClock::elapsedRealtime).also { asker.untilUnlocked = it::untilUnlocked; SignIn.apple?.untilUnlocked = it::untilUnlocked }
    }
    /** Leaving locks the app, and closes the open computer. */
    val page = CurrentPage { lock.left(); model?.wentAway() }
    private var isStarting = false
    var start by mutableStateOf<Start>(Start.Waiting); private set
    val model get() = (start as? Start.Ready)?.model

    /** Somebody has the app in front of them, unlocked. Also asked on Google's thread, when a notification comes. */
    val isInUse get() = model != null && lock.isInUse
    /** There is only one, because what it keeps is the same whoever holds the keys. */
    val report by lazy { WeeklyReport.real(this, scope) { if (model?.updates?.isNewest == true) WeeklyNote.Version.Newest else WeeklyNote.Version.Unknown } }
    /** Shows Android's question about notifications on the page in front. */
    var askForNotices: () -> Boolean = { false }
    /** A tap on the notification, until there is something that can show what waits. */
    private var wasTapped = false
    fun tapped() { model?.notices?.tapped() ?: run { wasTapped = true } }

    /** The page in front. It wakes a model that was just made. */
    var ready: (AppModel) -> Unit = {}

    /** Does nothing when it already runs. */
    fun begin(intent: Intent, problem: String? = null) {
        if (isStarting) return
        model?.let { Demo.show(it, intent); return }
        if (!Demo.isAsked(intent) && !Asker.hasScreenLock(this)) { start = Start.NoLock; return }
        make(intent, problem)
    }

    /** `asNew`: first both keys go for good. What was made with them stays on the screen until the new ones are there, but does nothing any more. */
    private fun make(intent: Intent, problem: String? = null, asNew: AsNew? = null) {
        if (isStarting) return
        isStarting = true
        val old = model
        if (asNew != null) old?.retire()
        lock.used = {}
        scope.launch {
            start = try {
                val model = Demo.model(this@TiptopApp, intent, scope)
                    ?: withContext(Dispatchers.IO) {
                        if (asNew != null) ViewerKey.forget()
                        AppModel.real(
                            this@TiptopApp, asker, scope, asNew,
                            { hadAccount -> scope.launch { model?.retire(); start = Start.Waiting; begin(intent, ViewerKey.lostWords(hadAccount)) } },
                            { next -> scope.launch { make(intent, asNew = next) } },
                        )
                    }
                problem?.let(model.viewer::say)
                Demo.show(model, intent)
                lock.used = model::inUse
                // Once more, whatever happened to it meanwhile.
                old?.retire()
                ready(model)
                if (wasTapped) { wasTapped = false; model.notices?.tapped() }
                Start.Ready(model)
            } catch (_: ViewerKey.NoFingerprint) { Start.NoFingerprint } catch (error: Exception) { Log.e("tiptop", "It can’t start", error); Start.Failed }
            isStarting = false
        }
    }
}
