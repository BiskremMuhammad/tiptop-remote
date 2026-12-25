package com.biskremer.tiptop

import android.content.Intent
import android.os.SystemClock
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.biskremer.tiptop.ui.MainButton
import com.biskremer.tiptop.ui.OnlyFor
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Whoever presses the button means the computer that is in front at that moment. On a screen of its own, without any real computer. */
@RunWith(AndroidJUnit4::class)
class PressTest {
    private val test = InstrumentationRegistry.getInstrumentation()
    private var front by mutableStateOf("a")
    private val opened = mutableListOf<String>()
    private lateinit var screen: ComponentActivity
    private val view: View get() = screen.window.decorView

    @Before fun show() {
        screen = test.startActivitySync(Intent(test.targetContext, ComponentActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as ComponentActivity
        test.runOnMainSync {
            screen.setContent {
                Box(Modifier.fillMaxSize(), Alignment.Center) { val id = front; OnlyFor(id, "Open") { MainButton("Open") { opened += id } } }
            }
        }
        settle()
    }
    @After fun close() { test.runOnMainSync { screen.finish() }; test.setInTouchMode(true) }

    private fun settle() { test.waitForIdleSync(); SystemClock.sleep(400) }

    private fun touch(action: Int, began: Long) {
        test.runOnMainSync { MotionEvent.obtain(began, SystemClock.uptimeMillis(), action, view.width / 2f, view.height / 2f, 0).also { view.dispatchTouchEvent(it); it.recycle() } }
        settle()
    }

    private fun key(action: Int, code: Int) {
        // Through the window, as from a keyboard: only that way Tab finds the first button.
        test.sendKeySync(KeyEvent(action, code))
        settle()
    }

    @Test fun aFingerOpensTheOneItPressed() {
        val began = SystemClock.uptimeMillis()
        touch(MotionEvent.ACTION_DOWN, began); touch(MotionEvent.ACTION_UP, began)
        assertEquals(listOf("a"), opened)
        touch(MotionEvent.ACTION_DOWN, began)
        test.runOnMainSync { front = "b" }; settle()
        touch(MotionEvent.ACTION_UP, began)
        assertEquals("Another one came to the front meanwhile", listOf("a"), opened)
    }

    @Test fun enterOpensTheOneItPressed() {
        test.setInTouchMode(false)
        settle()
        key(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_TAB); key(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_TAB)
        key(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER); key(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_ENTER)
        assertEquals(listOf("a"), opened)
        key(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER)
        test.runOnMainSync { front = "b" }; settle()
        key(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_ENTER)
        assertEquals("Another one came to the front meanwhile", listOf("a"), opened)
    }
}
