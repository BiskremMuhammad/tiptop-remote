package com.biskremer.tiptop

import android.content.Context
import android.content.Intent
import com.biskremer.tiptop.security.AppLock
import kotlinx.coroutines.CoroutineScope

/** The demo exists only in debug builds. */
@Suppress("UNUSED_PARAMETER")
object Demo {
    fun isAsked(intent: Intent) = false
    fun prepare(intent: Intent) {}
    /** Nothing in a release switches the lock off or answers for the owner. */
    const val isUnlocked = false
    suspend fun ownerAnswers(): AppLock.Answer? = null
    fun model(context: Context, intent: Intent, scope: CoroutineScope): AppModel? = null
    fun show(model: AppModel, intent: Intent) {}
}
