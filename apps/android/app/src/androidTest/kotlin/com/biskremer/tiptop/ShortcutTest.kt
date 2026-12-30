package com.biskremer.tiptop

import android.content.Intent
import android.os.SystemClock
import android.view.InputDevice
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.inputmethod.InputMethodManager
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** The whole way of a key in the real app, with whatever on-screen keyboard this device has: that one may have shortcuts of its own. */
@RunWith(AndroidJUnit4::class)
class ShortcutTest {
    private val test = InstrumentationRegistry.getInstrumentation()
    private val app = test.targetContext.applicationContext as TiptopApp
    private lateinit var window: MainActivity
    private val viewer get() = app.model!!.viewer

    private fun until(what: String, isSo: () -> Boolean) {
        val end = SystemClock.uptimeMillis() + 20_000
        while (!isSo()) { assertTrue(what, SystemClock.uptimeMillis() < end); SystemClock.sleep(100) }
    }

    @Before fun open() {
        window = test.startActivitySync(Intent(test.targetContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK).putExtra("demo", "1")) as MainActivity
        until("The app didn't start") { app.model != null }
        // The tips would take the keys.
        test.runOnMainSync { app.model!!.settings.sawTouchTips = true; viewer.open(viewer.devices.first { it.id == "a" }) }
        until("Not opened") { viewer.session?.hasPicture == true }
        SystemClock.sleep(3000)
    }
    @After fun close() = test.runOnMainSync { viewer.closeAll(); window.finish() }

    private val isKeyboardUp get() = ViewCompat.getRootWindowInsets(window.window.decorView)?.isVisible(WindowInsetsCompat.Type.ime()) == true
    private var state = 0

    /** As a real keyboard says it: with everything else that is down. */
    private fun send(action: Int, code: Int) {
        val own = when (code) { KeyEvent.KEYCODE_ALT_LEFT -> KeyEvent.META_ALT_ON or KeyEvent.META_ALT_LEFT_ON; KeyEvent.KEYCODE_SHIFT_LEFT -> KeyEvent.META_SHIFT_ON or KeyEvent.META_SHIFT_LEFT_ON; else -> 0 }
        state = if (action == KeyEvent.ACTION_DOWN) state or own else state and own.inv()
        val now = SystemClock.uptimeMillis()
        assertTrue(test.uiAutomation.injectInputEvent(KeyEvent(now, now, action, code, 0, state, KeyCharacterMap.VIRTUAL_KEYBOARD, 0, KeyEvent.FLAG_FROM_SYSTEM, InputDevice.SOURCE_KEYBOARD), true))
        SystemClock.sleep(80)
    }

    private val keyboard = test.targetContext.getSystemService(InputMethodManager::class.java)

    @Test fun shortcutsGetToTheComputerWithoutTheOnScreenKeyboard() {
        val (alt, shift, five) = listOf(KeyEvent.KEYCODE_ALT_LEFT, KeyEvent.KEYCODE_SHIFT_LEFT, KeyEvent.KEYCODE_5)
        for (keys in listOf(listOf(alt, shift), listOf(shift, alt), listOf(alt, shift, five), listOf(shift, alt, five))) for (up in listOf(keys, keys.reversed())) {
            assertFalse("It was there before", isKeyboardUp)
            for (code in keys) send(KeyEvent.ACTION_DOWN, code)
            assertEquals("Not all of $keys got to the computer", 5, viewer.session!!.keys.modifiers)
            for (code in up) send(KeyEvent.ACTION_UP, code)
            assertEquals("Something of $keys stayed down, up $up", 0, viewer.session!!.keys.modifiers)
            // It takes seconds to show. With Shift first it may: until then that is plain typing, which belongs to it.
            val end = SystemClock.uptimeMillis() + 7000
            while (keys[0] == alt && SystemClock.uptimeMillis() < end) { assertFalse("The on-screen keyboard came after $keys, up $up", isKeyboardUp); SystemClock.sleep(50) }
            if (keys[0] == shift) { SystemClock.sleep(3000); test.runOnMainSync { keyboard.hideSoftInputFromWindow(window.window.decorView.windowToken, 0) }; until("It didn't go away") { !isKeyboardUp }; SystemClock.sleep(1000) }
        }
    }
}
