package com.tiptopremote.android

import android.app.Application
import android.content.Intent
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.tiptopremote.android.security.Asker
import com.tiptopremote.android.security.ViewerKey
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
        class Failed(val why: String) : Start
        class Ready(val model: AppModel) : Start
    }

    val asker = Asker()
    private val scope = MainScope()
    private var isStarting = false
    var start by mutableStateOf<Start>(Start.Waiting); private set
    val model get() = (start as? Start.Ready)?.model

    /** Does nothing when it already runs. */
    fun begin(intent: Intent, problem: String? = null, ready: (AppModel) -> Unit = {}) {
        if (isStarting) return
        model?.let { Demo.show(it, intent); return }
        if (!Demo.isAsked(intent) && !Asker.hasScreenLock(this)) { start = Start.NoLock; return }
        isStarting = true
        scope.launch {
            start = try {
                val model = Demo.model(this@TiptopApp, intent, scope)
                    ?: withContext(Dispatchers.IO) { AppModel.real(this@TiptopApp, asker, scope) { scope.launch { start = Start.Waiting; begin(intent, ViewerKey.LOST, ready) } } }
                model.viewer.problem = problem
                Demo.show(model, intent)
                ready(model)
                Start.Ready(model)
            } catch (_: ViewerKey.NoFingerprint) { Start.NoFingerprint } catch (error: Exception) { Start.Failed(error.message ?: error.toString()) }
            isStarting = false
        }
    }
}
