package com.biskremer.tiptop.ui

import android.app.Activity
import android.graphics.Color
import android.graphics.PixelFormat
import android.os.Build
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.Window
import android.view.WindowManager.LayoutParams
import androidx.activity.ComponentDialog
import androidx.activity.addCallback
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.ComposeView
import androidx.core.view.WindowCompat
import com.biskremer.tiptop.R
import com.biskremer.tiptop.security.AppLock
import com.biskremer.tiptop.security.LockKeeper

/**
 * The lock in a window of its own, over everything the app shows: also over its menus and the keyboard. Touches, keys and TalkBack
 * only reach this one, and what somebody was typing below stays as it was.
 */
class LockWindow(private val activity: Activity, private val theme: @Composable (@Composable () -> Unit) -> Unit, private val page: @Composable (LockKeeper.Look) -> Unit) {
    private var look by mutableStateOf(LockKeeper.Look(AppLock.Page.Asking, canUsePin = false, pinIsUsedUp = false))
    var isCovering = false; private set

    private val dialog = ComponentDialog(activity, R.style.Tiptop).apply {
        setCancelable(false)
        window!!.run {
            setWindowAnimations(0)
            // So that the app shows through while it fades away, and not black.
            setFormat(PixelFormat.TRANSLUCENT)
            setLayout(MATCH_PARENT, MATCH_PARENT)
            clearFlags(LayoutParams.FLAG_DIM_BEHIND)
            WindowCompat.setDecorFitsSystemWindows(this, false)
            clearBars(this)
            attributes = attributes.apply {
                layoutInDisplayCutoutMode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS else LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
            setSoftInputMode(LayoutParams.SOFT_INPUT_STATE_ALWAYS_HIDDEN)
            // The PIN is typed here, so no other app may draw over it.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) setHideOverlayWindows(true)
            decorView.filterTouchesWhenObscured = true
        }
        // Back leaves the app. It never goes to what is below.
        onBackPressedDispatcher.addCallback { activity.moveTaskToBack(true) }
        setContentView(ComposeView(activity).apply { setContent { theme { page(look) } } })
    }

    /** From Android 15 the system does this by itself. */
    @Suppress("DEPRECATION")
    private fun clearBars(window: Window) {
        window.statusBarColor = Color.TRANSPARENT
        window.navigationBarColor = Color.TRANSPARENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) window.isNavigationBarContrastEnforced = false
    }

    /** `secret`: no pictures of it. */
    fun show(now: LockKeeper.Look, secret: Boolean) {
        dialog.window!!.setFlags(if (secret) LayoutParams.FLAG_SECURE else 0, LayoutParams.FLAG_SECURE)
        if (now.page == AppLock.Page.Open) return uncover()
        look = now
        dialog.window!!.clearFlags(LayoutParams.FLAG_NOT_TOUCHABLE)
        val decor = dialog.window!!.decorView
        decor.animate().cancel()
        decor.alpha = 1f
        if (isCovering) return
        isCovering = true
        // Somebody else's service must not read the app below either.
        activity.window.decorView.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        dialog.show()
    }

    private fun uncover() {
        if (!isCovering) return
        isCovering = false
        activity.window.decorView.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
        // A tap while it fades is for the app.
        dialog.window!!.addFlags(LayoutParams.FLAG_NOT_TOUCHABLE)
        dialog.window!!.decorView.animate().alpha(0f).setDuration(250).withEndAction {
            if (isCovering) return@withEndAction
            dialog.hide()
            // Ready for the next time, which has to be fast.
            look = LockKeeper.Look(AppLock.Page.Covered, canUsePin = false, pinIsUsedUp = false)
        }
    }

    /** For the color of the system's icons. */
    fun setDark(isDark: Boolean) = WindowCompat.getInsetsController(dialog.window!!, dialog.window!!.decorView).run { isAppearanceLightStatusBars = !isDark; isAppearanceLightNavigationBars = !isDark }

    fun close() = dialog.dismiss()
}
