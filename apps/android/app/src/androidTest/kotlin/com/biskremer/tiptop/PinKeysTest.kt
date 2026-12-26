package com.biskremer.tiptop

import android.content.Intent
import android.os.SystemClock
import android.view.MotionEvent
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.LayoutDirection
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.biskremer.tiptop.ui.PinField
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith

/** The number keys are where a person's fingers know them, whichever way the phone's language runs. */
@RunWith(AndroidJUnit4::class)
class PinKeysTest {
    private val test = InstrumentationRegistry.getInstrumentation()

    /** What six taps type: the first row from left to right, then the second. */
    private fun typed(direction: LayoutDirection): String {
        val screen = test.startActivitySync(Intent(test.targetContext, ComponentActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as ComponentActivity
        var corner = Offset.Zero
        var pin = ""
        try {
            test.runOnMainSync {
                screen.setContent {
                    CompositionLocalProvider(LocalLayoutDirection provides direction) {
                        Box(Modifier.fillMaxSize(), Alignment.Center) { Box(Modifier.onGloballyPositioned { corner = it.positionInWindow() }) { PinField("PIN") { pin = it } } }
                    }
                }
            }
            settle()
            val unit = screen.resources.displayMetrics.density
            for (row in 0..1) for (column in 0..2) {
                // Dots of 20 and air of 20, then keys of 88 by 54 with 8 between them.
                val at = corner + Offset(44f + 96 * column, 40f + 27 + 62 * row) * unit
                val began = SystemClock.uptimeMillis()
                for (action in listOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_UP)) test.runOnMainSync {
                    MotionEvent.obtain(began, SystemClock.uptimeMillis(), action, at.x, at.y, 0).also { screen.window.decorView.dispatchTouchEvent(it); it.recycle() }
                }
                settle()
            }
        } finally { test.runOnMainSync { screen.finish() } }
        return pin
    }

    private fun settle() { test.waitForIdleSync(); SystemClock.sleep(200) }

    @Test fun theOrderDoesNotDependOnTheDirection() {
        for (direction in LayoutDirection.entries) assertEquals("$direction", "123456", typed(direction))
    }
}
