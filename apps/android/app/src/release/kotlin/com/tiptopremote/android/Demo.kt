package com.tiptopremote.android

import android.content.Context
import android.content.Intent
import kotlinx.coroutines.CoroutineScope

/** The demo exists only in debug builds. */
@Suppress("UNUSED_PARAMETER")
object Demo {
    fun isAsked(intent: Intent) = false
    fun model(context: Context, intent: Intent, scope: CoroutineScope): AppModel? = null
    fun show(model: AppModel, intent: Intent) {}
}
