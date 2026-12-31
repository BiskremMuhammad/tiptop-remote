package com.biskremer.tiptop

import android.content.Intent
import android.os.Build
import android.os.SystemClock
import android.view.InputDevice
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.accessibility.AccessibilityNodeInfo
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.biskremer.tiptop.screen.DemoComputer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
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
        val own = when (code) { KeyEvent.KEYCODE_ALT_LEFT -> KeyEvent.META_ALT_ON or KeyEvent.META_ALT_LEFT_ON; KeyEvent.KEYCODE_SHIFT_LEFT -> KeyEvent.META_SHIFT_ON or KeyEvent.META_SHIFT_LEFT_ON; KeyEvent.KEYCODE_ALT_RIGHT -> KeyEvent.META_ALT_ON or KeyEvent.META_ALT_RIGHT_ON; else -> 0 }
        state = if (action == KeyEvent.ACTION_DOWN) state or own else state and own.inv()
        val now = SystemClock.uptimeMillis()
        assertTrue(test.uiAutomation.injectInputEvent(KeyEvent(now, now, action, code, 0, state, KeyCharacterMap.VIRTUAL_KEYBOARD, 0, KeyEvent.FLAG_FROM_SYSTEM, InputDevice.SOURCE_KEYBOARD), true))
        SystemClock.sleep(80)
    }

    @Test fun shortcutsGetToTheComputerWithoutTheOnScreenKeyboard() {
        val (alt, shift, five) = listOf(KeyEvent.KEYCODE_ALT_LEFT, KeyEvent.KEYCODE_SHIFT_LEFT, KeyEvent.KEYCODE_5)
        val both = listOf(listOf(alt, shift, five), listOf(shift, alt, five))
        for ((isCommand, all) in listOf(false to listOf(listOf(shift), listOf(alt, shift), listOf(shift, alt)) + both, true to both)) for (keys in all) for (up in listOf(keys, keys.reversed())) {
            test.runOnMainSync { app.model!!.settings.altIsCommand = isCommand }
            assertFalse("It was there before", isKeyboardUp)
            for (code in keys) send(KeyEvent.ACTION_DOWN, code)
            assertEquals("Not all of $keys got to the computer", if (alt !in keys) 1 else if (isCommand) 9 else 5, viewer.session!!.keys.modifiers)
            for (code in up) send(KeyEvent.ACTION_UP, code)
            assertEquals("Something of $keys stayed down, up $up", 0, viewer.session!!.keys.modifiers)
            // It takes seconds to show.
            val end = SystemClock.uptimeMillis() + 7000
            while (SystemClock.uptimeMillis() < end) { assertFalse("The on-screen keyboard came after $keys, up $up", isKeyboardUp); SystemClock.sleep(50) }
        }
    }

    private val names: Set<String> get() {
        val found = mutableSetOf<String>()
        fun look(node: AccessibilityNodeInfo) { (node.contentDescription ?: node.text)?.let { found += "$it" }; for (index in 0 until node.childCount) node.getChild(index)?.let(::look) }
        if (Build.VERSION.SDK_INT >= 34) test.uiAutomation.clearCache()
        test.uiAutomation.rootInActiveWindow?.let(::look)
        return found
    }
    private fun press(code: Int) { send(KeyEvent.ACTION_DOWN, code); send(KeyEvent.ACTION_UP, code) }

    @Test fun ourOwnKeyWorksAtOnceAndShowsItsListWhenHeld() {
        val alt = KeyEvent.KEYCODE_ALT_RIGHT
        val settings = app.model!!.settings
        val session = viewer.session!!
        for (isCommand in listOf(false, true)) {
            test.runOnMainSync { settings.altIsCommand = isCommand; settings.ownKey = "alt"; settings.sawMouseTips = true; settings.fingerIsMouse = false }
            // At once, without the list, and the computer hears nothing.
            send(KeyEvent.ACTION_DOWN, alt); press(KeyEvent.KEYCODE_M)
            assertTrue("M did nothing", settings.fingerIsMouse)
            assertEquals("The computer heard of it", 0, session.keys.modifiers)
            SystemClock.sleep(900)
            assertFalse("The list came after a letter", "L, Leave" in names)
            send(KeyEvent.ACTION_UP, alt)
            // Held alone.
            send(KeyEvent.ACTION_DOWN, alt)
            until("No list") { "L, Leave" in names }
            assertEquals(0, session.keys.modifiers)
            press(KeyEvent.KEYCODE_X)
            assertTrue("Another key closed it", "L, Leave" in names)
            send(KeyEvent.ACTION_UP, alt)
            until("The list stayed") { "L, Leave" !in names }
            // A letter from the list does its thing at once, and the list goes though the key is still held. Its words stay until then.
            send(KeyEvent.ACTION_DOWN, alt); until("No list") { "M, Use touch" in names }; press(KeyEvent.KEYCODE_M)
            assertFalse("M waited", settings.fingerIsMouse)
            assertFalse("The words changed", "M, Use mouse" in names)
            until("The list stayed") { "L, Leave" !in names }
            assertEquals("The computer heard of it", 0, session.keys.modifiers)
            send(KeyEvent.ACTION_UP, alt)
            // Controls from the list, and the list instead of the controls.
            send(KeyEvent.ACTION_DOWN, alt); until("No list") { "C, Controls" in names }; press(KeyEvent.KEYCODE_C); send(KeyEvent.ACTION_UP, alt)
            until("No controls") { "Tips" in names && "C, Controls" !in names }
            send(KeyEvent.ACTION_DOWN, alt)
            until("The list didn't take the place of the controls") { "C, Controls" in names && "Tips" !in names }
            send(KeyEvent.ACTION_UP, alt)
            until("The list stayed") { "C, Controls" !in names }
            // With another key it is the computer's.
            send(KeyEvent.ACTION_DOWN, alt); send(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DPAD_LEFT)
            assertEquals("Not with an arrow", if (isCommand) 8 else 4, session.keys.modifiers)
            send(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_DPAD_LEFT); send(KeyEvent.ACTION_UP, alt)
            assertEquals("Something stayed down", 0, session.keys.modifiers)
            assertFalse("The on-screen keyboard came", isKeyboardUp)
        }
        send(KeyEvent.ACTION_DOWN, alt); press(KeyEvent.KEYCODE_L)
        until("Still open") { viewer.session == null }
        send(KeyEvent.ACTION_UP, alt)
    }

    /** Held all the time: also while the display changes, and after it. */
    @Test fun everyDGoesToTheNextDisplay() {
        val alt = KeyEvent.KEYCODE_ALT_RIGHT
        test.runOnMainSync { viewer.closeAll(); app.model!!.settings.ownKey = "alt"; DemoComputer.displays = 3; DemoComputer.displayDelay = 1500 }
        try {
            until("Not closed") { viewer.session == null }
            test.runOnMainSync { viewer.open(viewer.devices.first { it.id == "a" }) }
            until("Not opened") { viewer.session?.hasPicture == true && viewer.session!!.displays.list.size == 3 }
            SystemClock.sleep(3000)
            val session = viewer.session!!
            send(KeyEvent.ACTION_DOWN, alt)
            until("No displays in the list") { names.containsAll(listOf("Display 1, main", "Display 2", "Display 3", "D, Switch display")) }
            send(KeyEvent.ACTION_UP, alt)
            until("The list stayed") { "D, Switch display" !in names }
            send(KeyEvent.ACTION_DOWN, alt)
            press(KeyEvent.KEYCODE_D); press(KeyEvent.KEYCODE_D)
            until("The second one did nothing") { session.displays.shown == 3u }
            press(KeyEvent.KEYCODE_D)
            until("The third one did nothing") { session.displays.shown == 1u }
            send(KeyEvent.ACTION_UP, alt)
            // What is typed after a change and before a click would be noted.
            assertNull("A letter got to the computer", session.displays.note)
            assertEquals(0, session.keys.modifiers)
        } finally { DemoComputer.displays = 1; DemoComputer.displayDelay = 400 }
    }

    /** Also the one of the display on the screen, which the app copies itself although no screenshot may show it. */
    @Test fun smallPicturesComeWithTheControlsAndGoWithThem() {
        val alt = KeyEvent.KEYCODE_ALT_RIGHT
        test.runOnMainSync { viewer.closeAll(); app.model!!.settings.ownKey = "alt"; DemoComputer.displays = 3 }
        try {
            until("Not closed") { viewer.session == null }
            test.runOnMainSync { viewer.open(viewer.devices.first { it.id == "a" }) }
            until("Not opened") { viewer.session?.hasPicture == true && viewer.session!!.displays.list.size == 3 }
            SystemClock.sleep(3000)
            val pictures = viewer.session!!.pictures
            assertTrue("They came without being asked for", pictures.all.isEmpty())
            send(KeyEvent.ACTION_DOWN, alt); press(KeyEvent.KEYCODE_C); send(KeyEvent.ACTION_UP, alt)
            until("Not all are there: ${pictures.all.keys}") { pictures.all.keys == setOf(1u, 2u, 3u) }
            assertEquals("Not all of the picture", 480 to 300, pictures.all.getValue(1u).let { it.width to it.height })
            // Empty would be black.
            assertTrue("Nothing is on it", pictures.all.getValue(1u).asAndroidBitmap().getPixel(240, 100) and 0xFFFFFF != 0)
            press(KeyEvent.KEYCODE_ESCAPE)
            until("They stayed") { pictures.all.isEmpty() }
        } finally { DemoComputer.displays = 1 }
    }

    /** The tips are there, and our key is asked first. */
    @Test fun ourOwnKeyWorksWhileTheTipsAreOpen() {
        val alt = KeyEvent.KEYCODE_ALT_RIGHT
        val settings = app.model!!.settings
        test.runOnMainSync { settings.ownKey = "alt"; settings.sawMouseTips = true; settings.fingerIsMouse = false }
        fun tips() {
            send(KeyEvent.ACTION_DOWN, alt); press(KeyEvent.KEYCODE_C); send(KeyEvent.ACTION_UP, alt)
            until("No controls") { "Tips" in names }
            test.runOnMainSync { settings.sawTouchTips = false }
            // Closed, so the tips come: this way of using the fingers hasn't been explained.
            press(KeyEvent.KEYCODE_ESCAPE)
            until("No tips") { settings.sawTouchTips }
            SystemClock.sleep(1000)
        }
        tips()
        send(KeyEvent.ACTION_DOWN, alt); press(KeyEvent.KEYCODE_M); send(KeyEvent.ACTION_UP, alt)
        assertTrue("M did nothing", settings.fingerIsMouse)
        // They are gone, so a key gets to the computer again.
        SystemClock.sleep(1000)
        send(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_SHIFT_LEFT)
        until("The tips still take the keys") { viewer.session!!.keys.modifiers != 0 }
        send(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_SHIFT_LEFT)
        test.runOnMainSync { settings.fingerIsMouse = false }
        tips()
        send(KeyEvent.ACTION_DOWN, alt)
        until("The list didn't take their place") { "L, Leave" in names }
        send(KeyEvent.ACTION_UP, alt)
        until("The list stayed") { "L, Leave" !in names }
    }

    private fun shade(isOpen: Boolean) {
        test.uiAutomation.executeShellCommand("cmd statusbar " + if (isOpen) "expand-notifications" else "collapse").close()
        until("The notifications didn't move") { window.hasWindowFocus() != isOpen }
        SystemClock.sleep(500)
    }

    @Test fun nothingIsHeldOnceTheAppIsNotInFront() {
        val alt = KeyEvent.KEYCODE_ALT_RIGHT
        val session = viewer.session!!
        test.runOnMainSync { app.model!!.settings.ownKey = "alt" }
        try {
            // Nothing yet, the list, and with another key.
            for (step in 0..2) {
                send(KeyEvent.ACTION_DOWN, alt)
                if (step == 1) until("No list") { "L, Leave" in names }
                if (step == 2) { send(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DPAD_LEFT); assertTrue("The computer has no Alt", session.keys.modifiers != 0) }
                shade(true)
                assertEquals("Step $step: held on the computer", 0, session.keys.modifiers)
                shade(false)
                SystemClock.sleep(700)
                assertFalse("Step $step: the list is there", "L, Leave" in names)
                if (step == 2) send(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_DPAD_LEFT)
                send(KeyEvent.ACTION_UP, alt)
                assertEquals("Step $step: held afterwards", 0, session.keys.modifiers)
            }
        } finally { shade(false) }
    }
}
