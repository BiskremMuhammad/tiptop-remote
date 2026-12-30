package com.biskremer.tiptop

import android.content.Intent
import android.graphics.Rect
import android.os.Build
import android.os.SystemClock
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.EditorInfo
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.engine.FileProgress
import com.biskremer.tiptop.engine.FileState
import com.biskremer.tiptop.screen.DemoComputer
import com.biskremer.tiptop.screen.RemoteScreenView
import com.biskremer.tiptop.screen.SharedFiles
import com.biskremer.tiptop.screen.Usages
import com.biskremer.tiptop.ui.MainView
import com.biskremer.tiptop.ui.TiptopTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** A connected keyboard and a screen reader work on the page in front, and only there. With pretend computers and a pretend account. */
@RunWith(AndroidJUnit4::class)
class BehindTest {
    private val test = InstrumentationRegistry.getInstrumentation()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private lateinit var model: AppModel
    private lateinit var window: ComponentActivity
    private var screen: RemoteScreenView? = null

    @Before fun show() {
        test.setInTouchMode(false)
        window = test.startActivitySync(Intent(test.targetContext, ComponentActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as ComponentActivity
        test.runOnMainSync {
            model = Demo.model(test.targetContext, Intent().putExtra("demo", "1").putExtra("account", "devices"), scope)!!
            model.settings.sawTouchTips = true
            window.setContent { TiptopTheme(false) { MainView(model, {}, {}, {}, {}, {}, {}) { screen = it } } }
        }
        settle()
    }
    @After fun close() { test.runOnMainSync { model.viewer.closeAll(); window.finish(); scope.cancel() }; test.setInTouchMode(true) }

    private fun settle() { test.waitForIdleSync(); SystemClock.sleep(700) }
    private fun until(what: String, isSo: () -> Boolean) {
        val end = SystemClock.uptimeMillis() + 10_000
        while (!isSo()) { assertTrue(what, SystemClock.uptimeMillis() < end); SystemClock.sleep(100) }
        settle()
    }
    private fun press(code: Int) { test.sendKeyDownUpSync(code); settle() }
    private fun open(id: String) = test.runOnMainSync { model.viewer.open(model.viewer.devices.first { it.id == id }) }
    private fun requestArrives() { runBlocking { model.account!!.look(Account.Request("demo", "ios", null, null)) }; settle() }

    @Test fun enterPairsWhileTheCardIsInFront() {
        open("c")
        until("No code") { model.viewer.codeCheck != null }
        press(KeyEvent.KEYCODE_TAB); press(KeyEvent.KEYCODE_ENTER)
        assertNull(model.viewer.codeCheck)
        until("Not opened") { model.viewer.session != null }
    }

    @Test fun nothingIsPairedBehindARequest() {
        open("c")
        until("No code") { model.viewer.codeCheck != null }
        press(KeyEvent.KEYCODE_TAB)
        requestArrives()
        press(KeyEvent.KEYCODE_ENTER)
        assertNotNull("The card behind was answered", model.viewer.codeCheck)
        assertNotNull("The page in front wasn't asked yet", model.account!!.request)
        // The way back belongs to the page in front too.
        press(KeyEvent.KEYCODE_BACK)
        until("The page in front is still there") { model.account!!.request == null }
        assertNotNull("The card behind was answered", model.viewer.codeCheck)
    }

    /** Everything a screen reader can get to, by its name. */
    private fun read(): Map<String, AccessibilityNodeInfo> {
        val found = mutableMapOf<String, AccessibilityNodeInfo>()
        fun look(node: AccessibilityNodeInfo) {
            (node.contentDescription ?: node.text)?.let { found.putIfAbsent(it.toString(), node) }
            for (index in 0 until node.childCount) node.getChild(index)?.let(::look)
        }
        // It may still know a name from before.
        if (Build.VERSION.SDK_INT >= 34) test.uiAutomation.clearCache()
        test.uiAutomation.rootInActiveWindow?.let(::look)
        return found
    }
    private fun choose(name: String) {
        until("Not there: $name") { name in read() }
        assertTrue(name, button(name).performAction(AccessibilityNodeInfo.ACTION_CLICK))
        settle()
    }
    /** The name may be on something inside it. */
    private fun button(name: String) = generateSequence(read().getValue(name)) { it.parent }.first { it.isClickable }

    @Test fun aScreenReaderFindsNothingBehindACard() {
        choose("Settings")
        val page = setOf("Done", "Your devices", "Take Apple off")
        until("The settings aren't there") { read().keys.containsAll(page) }
        assertFalse("The computers behind the settings", "Change look" in read())
        choose("Take Apple off")
        until("The question isn't there") { "Cancel" in read() }
        assertEquals("Behind the question", emptySet<String>(), read().keys intersect page)
        choose("Cancel")
        until("The page isn't back") { read().keys.containsAll(page) }
        runBlocking { model.account!!.newRecoveryCode() }
        settle()
        until("The card isn't there") { "I saved it" in read() }
        assertEquals("Behind the card", emptySet<String>(), read().keys intersect page)
        choose("I saved it")
        choose("Done")
        open("a")
        until("Not opened") { model.viewer.session != null && "Leave" in read() }
        val computer = setOf("Leave", "Keyboard", "Controls", model.viewer.session!!.computer.name)
        until("Not found in front") { read().keys.containsAll(computer) }
        requestArrives()
        until("The request isn't there") { "No" in read() }
        assertEquals("Behind the request", emptySet<String>(), read().keys intersect computer)
    }

    private fun computer(): RemoteScreenView { open("a"); until("Not opened") { model.viewer.session?.hasPicture == true && screen != null }; return screen!! }

    @Test fun nothingReachesTheComputerBehindTheControls() {
        val view = computer()
        test.runOnMainSync { model.viewer.session!!.keys.press(Usages.SHIFT, false, false) }
        choose("Controls")
        until("The controls aren't there") { read().keys.containsAll(setOf("Zoom", "Send files", "Get files", "Tips")) }
        assertEquals("A key stayed down", 0, model.viewer.session!!.keys.modifiers)
        assertFalse(view.isInFront)
        press(KeyEvent.KEYCODE_ESCAPE)
        until("Escape didn't close them") { "Zoom" !in read() }
        assertTrue("The keys belong to the computer again", view.isInFront && view.hasFocus())
        choose("Controls")
        until("The controls aren't there") { "Zoom" in read() }
        press(KeyEvent.KEYCODE_BACK)
        until("Back didn't close them") { "Zoom" !in read() }
        assertNotNull("Back left the computer", model.viewer.session)
    }

    /** The switch in the controls changes what Alt is. What it was when it went down has to come up again. */
    @Test fun heldAltIsLetGoBeforeItCanBecomeSomethingElse() {
        val view = computer()
        val keys = model.viewer.session!!.keys
        fun alt(action: Int) = test.runOnMainSync { view.key(KeyEvent(0, SystemClock.uptimeMillis(), action, KeyEvent.KEYCODE_ALT_LEFT, 0, KeyEvent.META_ALT_ON or KeyEvent.META_ALT_LEFT_ON)) }
        try {
            for (isCommand in listOf(true, false)) {
                test.runOnMainSync { model.settings.altIsCommand = isCommand }
                alt(KeyEvent.ACTION_DOWN)
                assertEquals(if (isCommand) 8 else 4, keys.modifiers)
                choose("Controls")
                until("The controls aren't there") { "Zoom" in read() }
                assertEquals("Alt stayed down behind the controls", 0, keys.modifiers)
                test.runOnMainSync { model.settings.altIsCommand = !isCommand }
                press(KeyEvent.KEYCODE_ESCAPE)
                until("Escape didn't close them") { "Zoom" !in read() }
                alt(KeyEvent.ACTION_UP)
                assertEquals("Something stayed down", 0, keys.modifiers)
            }
        } finally { test.runOnMainSync { model.settings.altIsCommand = false } }
    }

    @Test fun theTipsComeOnceAndAnyKeyClosesThem() {
        test.runOnMainSync { model.settings.sawTouchTips = false }
        val view = computer()
        until("The tips aren't there") { "Tap anywhere to start" in read() }
        assertFalse(view.isInFront)
        press(KeyEvent.KEYCODE_CTRL_LEFT)
        assertTrue("Ctrl alone closed them, and the rest of the shortcut would be typed", "Tap anywhere to start" in read() && !view.isInFront)
        press(KeyEvent.KEYCODE_A)
        until("The key didn't close them") { "Tap anywhere to start" !in read() }
        assertTrue(view.isInFront && view.hasFocus())
        assertTrue(model.settings.sawTouchTips)
        choose("Controls"); choose("Tips")
        until("The tips aren't there again") { "Tap anywhere to start" in read() }
        requestArrives()
        assertFalse("The tips lie beside a request", "Tap anywhere to start" in read())
    }

    @Test fun choosingTheMouseExplainsItOnce() {
        test.runOnMainSync { model.settings.fingerIsMouse = false; model.settings.sawMouseTips = false }
        try {
            val view = computer()
            choose("Controls")
            until("No choice") { read().keys.containsAll(setOf("Touch", "Mouse", "Tap where you want to click")) }
            choose("Mouse")
            until("Nothing says what it does") { "Your finger moves the pointer" in read() }
            assertTrue(view.isMouse)
            press(KeyEvent.KEYCODE_ESCAPE)
            until("The tips aren't there") { "Move the pointer" in read() }
            press(KeyEvent.KEYCODE_A)
            until("The key didn't close them") { "Move the pointer" !in read() }
            choose("Controls"); press(KeyEvent.KEYCODE_ESCAPE)
            SystemClock.sleep(1500)
            assertFalse("They came twice", "Move the pointer" in read())
            assertTrue(view.isInFront)
        } finally { test.runOnMainSync { model.settings.fingerIsMouse = false } }
    }

    @Test fun oneButtonInsteadOfTheBar() {
        val settings = model.settings
        fun reset() { settings.smallControls = false; settings.smallPlace = -1f; settings.smallPlaceOnSide = -1f }
        fun places() = listOf(settings.smallPlace, settings.smallPlaceOnSide)
        test.runOnMainSync { reset(); settings.smallControls = true }
        try {
            val view = computer()
            assertFalse("The bar is still there", "Leave" in read() || "Keyboard" in read())
            choose("Controls")
            until("The controls aren't there") { read().keys.containsAll(setOf("Zoom", "Leave", "Keyboard")) }
            choose("Controls")
            until("The button didn't close them") { "Zoom" !in read() }
            // Dragged it moves, opens nothing, and the computer hears nothing.
            val box = Rect().also { read().getValue("Controls").getBoundsInScreen(it) }
            val start = SystemClock.uptimeMillis()
            fun touch(action: Int, x: Int, after: Int) = MotionEvent.obtain(start, start + after, action, x.toFloat(), box.exactCenterY(), 0).let { it.source = InputDevice.SOURCE_TOUCHSCREEN; test.uiAutomation.injectInputEvent(it, true); it.recycle() }
            touch(MotionEvent.ACTION_DOWN, box.centerX(), 0)
            for (step in 1..10) touch(MotionEvent.ACTION_MOVE, box.centerX() + step * box.width() / 5, step * 16)
            touch(MotionEvent.ACTION_UP, box.centerX() + 2 * box.width(), 176)
            settle()
            assertTrue("It didn't move", places().any { it > 0 })
            val moved = Rect().also { read().getValue("Controls").getBoundsInScreen(it) }
            assertEquals("It isn't where it was let go", box.centerX() + 2 * box.width(), moved.centerX(), 3)
            assertFalse("Dragging opened the controls", "Zoom" in read())
            assertTrue(view.isInFront)
            // Without dragging.
            for ((name, place) in listOf("Move right" to 1f, "Move left" to 0.5f, "Move left" to 0f)) {
                val node = button("Controls")
                assertTrue(name, node.performAction(node.actionList.first { it.label == name }.id)); settle()
                assertTrue(name, places().any { it == place })
            }
        } finally { test.runOnMainSync { reset() } }
    }

    @Test fun theOneButtonHasTheNextDisplayToo() {
        val settings = model.settings
        test.runOnMainSync { settings.smallControls = true; DemoComputer.displays = 2 }
        try {
            computer()
            val displays = model.viewer.session!!.displays
            until("No next display") { "Next display" in read() }
            assertFalse("The bar is still there", "Leave" in read() || "Keyboard" in read())
            fun box(name: String) = Rect().also { button(name).getBoundsInScreen(it) }
            assertTrue("Not beside each other", box("Next display").right <= box("Controls").left)
            choose("Next display")
            until("Still the old one") { displays.shown == 2u }
            assertFalse("It opened the controls", "Zoom" in read())
            choose("Controls")
            until("No choice in the controls") { read().keys.containsAll(setOf("Zoom", "Display 1, main", "Leave")) }
            choose("Display 1, main")
            until("Not back") { displays.shown == 1u && "Zoom" !in read() }
        } finally { test.runOnMainSync { settings.smallControls = false; DemoComputer.displays = 1 } }
    }
    private fun assertEquals(what: String, expected: Int, actual: Int, within: Int) = assertTrue("$what: $actual instead of $expected", kotlin.math.abs(expected - actual) <= within)

    @Test fun filesToGetAreOfferedOnceAndStayInTheControls() {
        computer()
        val files = model.viewer.session!!.files
        test.runOnMainSync { files.moved(FileProgress(1u, false, "Old.pdf", 1u, 1uL, 1uL, 0u, FileState.Done(emptyList()))) }
        until("Nothing says how the last one ended") { read().keys.any { "Old.pdf" in it } }
        choose("Controls"); choose("Get files")
        until("Nothing says how") { "Now hold a file, then tap Copy" in read() }
        test.runOnMainSync { files.copied(SharedFiles.Copied(2u, 3, "Report.pdf")) }
        until("No button to save them") { read().keys.any { it.startsWith("Save ") && it.endsWith(" and 2 more") } }
        assertFalse(files.isAwaited)
        until("The icon doesn't say so") { "Controls, files to save" in read() }
        test.runOnMainSync { files.save(files.copied!!); files.copied(SharedFiles.Copied(4u, 3, "Report.pdf")) }
        assertTrue("The same ones are no news", files.copied != null && !files.isNew && !files.isSaid)
        test.runOnMainSync { files.copied(SharedFiles.Copied(6u, 1, "Other.pdf")) }
        assertTrue(files.isNew && files.isSaid)
        test.runOnMainSync { files.copied(SharedFiles.Copied(8u, 0, "")) }
        assertTrue("Something else was copied", files.copied == null && !files.isNew && !files.isSaid)
    }

    /** On the way every key of a connected keyboard takes: past the on-screen keyboard if it is a shortcut, else after it. */
    @Test fun aShortcutIsHeardBeforeTheOnScreenKeyboard() {
        open("a")
        until("Not opened") { model.viewer.session != null && screen != null }
        val keys = model.viewer.session!!.keys
        val view = screen!!
        test.runOnMainSync { view.beforeKeyboard = view::key }
        var state = 0
        val states = mapOf(KeyEvent.KEYCODE_ALT_LEFT to (KeyEvent.META_ALT_ON or KeyEvent.META_ALT_LEFT_ON), KeyEvent.KEYCODE_SHIFT_LEFT to (KeyEvent.META_SHIFT_ON or KeyEvent.META_SHIFT_LEFT_ON))
        /** Whether it came first. Android gives the rest to the app after the on-screen keyboard. */
        fun first(action: Int, code: Int): Boolean {
            state = states[code]?.let { if (action == KeyEvent.ACTION_DOWN) state or it else state and it.inv() } ?: state
            val event = KeyEvent(0, SystemClock.uptimeMillis(), action, code, 0, state)
            var taken = false
            test.runOnMainSync { taken = view.rootView.dispatchKeyEventPreIme(event); if (!taken) view.key(event) }
            return taken
        }
        val (alt, shift, five) = listOf(KeyEvent.KEYCODE_ALT_LEFT, KeyEvent.KEYCODE_SHIFT_LEFT, KeyEvent.KEYCODE_5)
        for ((down, up) in listOf(listOf(alt, shift, five) to listOf(five, shift, alt), listOf(shift, alt, five) to listOf(five, alt, shift))) {
            for (code in down) assertTrue("Key $code", first(KeyEvent.ACTION_DOWN, code))
            assertEquals(5, keys.modifiers)
            for (code in up) assertTrue("Key $code", first(KeyEvent.ACTION_UP, code))
            assertEquals("Something stayed down", 0, keys.modifiers)
        }
        for (code in listOf(KeyEvent.KEYCODE_E, KeyEvent.KEYCODE_BACK)) assertFalse("Key $code didn't go to the on-screen keyboard", first(KeyEvent.ACTION_DOWN, code) || first(KeyEvent.ACTION_UP, code))
        // Behind a request nothing is for the computer.
        requestArrives()
        assertFalse(first(KeyEvent.ACTION_DOWN, alt))
        assertEquals(0, keys.modifiers)
    }

    @Test fun noKeyReachesTheComputerBehindARequest() {
        open("a")
        until("Not opened") { model.viewer.session != null && screen != null }
        val session = model.viewer.session!!
        val view = screen!!
        fun key(action: Int, code: Int): Boolean { var taken = false; test.runOnMainSync { taken = view.key(KeyEvent(action, code)) }; return taken }
        assertTrue(key(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_SHIFT_LEFT))
        assertEquals(1, session.keys.modifiers)
        val typing = view.onCreateInputConnection(EditorInfo())
        requestArrives()
        assertEquals("A key stayed down", 0, session.keys.modifiers)
        assertFalse(view.hasFocus())
        assertFalse(key(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_SHIFT_LEFT))
        test.runOnMainSync { session.keys.toggle(Usages.SHIFT); typing.commitText("a ", 1) }
        assertEquals("What was typed got there", 1, session.keys.modifiers)
        test.runOnMainSync { session.keys.letGo(); model.account!!.run { decline(request!!) } }
        settle()
        assertTrue("The keys belong to the computer again", view.hasFocus() && key(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_A) && key(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_A))
    }
}
