package com.biskremer.tiptop

import android.app.Application
import android.content.Intent
import android.os.SystemClock
import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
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

    /** Does nothing when it already runs. */
    fun begin(intent: Intent, problem: String? = null, ready: (AppModel) -> Unit = {}) {
        if (isStarting) return
        model?.let { Demo.show(it, intent); return }
        if (!Demo.isAsked(intent) && !Asker.hasScreenLock(this)) { start = Start.NoLock; return }
        isStarting = true
        lock.used = {}
        scope.launch {
            start = try {
                val model = Demo.model(this@TiptopApp, intent, scope)
                    ?: withContext(Dispatchers.IO) { AppModel.real(this@TiptopApp, asker, scope) { hadAccount -> scope.launch { start = Start.Waiting; begin(intent, ViewerKey.lostWords(hadAccount), ready) } } }
                problem?.let(model.viewer::say)
                Demo.show(model, intent)
                lock.used = model.wallpapers::inUse
                ready(model)
                Start.Ready(model)
            } catch (_: ViewerKey.NoFingerprint) { Start.NoFingerprint } catch (error: Exception) { Log.e("tiptop", "It can’t start", error); Start.Failed }
            isStarting = false
        }
    }
}
