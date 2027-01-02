package com.biskremer.tiptop

import android.os.SystemClock
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.MotionEvent.PointerCoords
import android.view.MotionEvent.PointerProperties
import android.view.Surface
import android.view.inputmethod.EditorInfo
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.biskremer.tiptop.screen.Box
import com.biskremer.tiptop.screen.ClipboardSync
import com.biskremer.tiptop.screen.Computer
import com.biskremer.tiptop.screen.Point
import com.biskremer.tiptop.screen.RemoteScreenView
import com.biskremer.tiptop.screen.RemoteSession
import kotlinx.coroutines.MainScope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Fingers, a mouse and a keyboard on the remote screen, and what the other computer hears of them. */
@RunWith(AndroidJUnit4::class)
class GesturesTest {
    private val heard = mutableListOf<String>()
    private lateinit var view: RemoteScreenView
    private val unit = InstrumentationRegistry.getInstrumentation().targetContext.resources.displayMetrics.density

    private inner class Listening(override val listener: Computer.Listener) : Computer {
        override val key = byteArrayOf()
        override val name = "Test"
        override fun draw(on: Surface?) {}
        override fun showDisplay(id: UInt) = false
        override fun showPreviews(on: Boolean) {}
        override val typingWaits get() = false
        override val secondsSincePiece get() = 0.0
        override fun pointer(at: Point) { heard += "point %.2f %.2f".format(at.x, at.y) }
        override fun button(at: Point, button: Int, down: Boolean, clicks: Int, modifiers: Int) { heard += "$button ${if (down) "down" else "up"} %.2f %.2f x$clicks".format(at.x, at.y) }
        override fun scroll(dx: Float, dy: Float, precise: Boolean, modifiers: Int) { heard += "scroll %.0f %.0f %s".format(dx + 0f, dy + 0f, if (precise) "pixels" else "lines") }
        override fun key(usage: Int, down: Boolean, isRepeat: Boolean, modifiers: Int) { heard += "key ${usage.toString(16)} ${if (down) "down" else "up"}" }
        override fun text(typed: String) { heard += "text $typed" }
        override fun releaseAll() {}
        override fun sendClipboard(text: String) = true
        override fun send(files: List<com.biskremer.tiptop.engine.PickedFile>) {}
        override fun fetchFiles(id: UInt) {}
        override fun stopFiles(id: UInt) {}
        override fun leave() {}
    }

    /** A picture of 1600 x 1000 on a view of 800 x 500 dp: one dp here is one point there. */
    private fun onScreen(ownKey: String = "", work: () -> Unit) = InstrumentationRegistry.getInstrumentation().runOnMainSync {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val settings = Settings(context, "test")
        val session = RemoteSession(settings, MainScope()) { _, _ -> }
        session.start(Listening(session))
        view = RemoteScreenView(context, session, ClipboardSync(context, session, settings)) { ownKey }
        val room = Box(0f, 0f, 800 * unit, 500 * unit)
        view.setPictureSize(1600, 1000)
        view.setRoom(room, room)
        work()
        session.leave()
    }

    private val start = SystemClock.uptimeMillis()
    private fun fingers(action: Int, time: Long, vararg at: Pair<Int, Int>, source: Int = InputDevice.SOURCE_TOUCHSCREEN, buttons: Int = 0, more: PointerCoords.() -> Unit = {}): MotionEvent = MotionEvent.obtain(
        start, start + time, action, at.size, Array(at.size) { i -> PointerProperties().apply { id = i; toolType = MotionEvent.TOOL_TYPE_FINGER } },
        Array(at.size) { i -> PointerCoords().apply { x = at[i].first * unit; y = at[i].second * unit; more() } }, 0, buttons, 1f, 1f, 0, 0, source, 0,
    )
    private fun touch(action: Int, time: Long, vararg at: Pair<Int, Int>) { view.onTouchEvent(fingers(action, time, *at)) }
    private val secondDown = MotionEvent.ACTION_POINTER_DOWN or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT)
    private val secondUp = MotionEvent.ACTION_POINTER_UP or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT)

    @Test fun twoFingersScroll() = onScreen {
        touch(MotionEvent.ACTION_DOWN, 0, 300 to 200)
        touch(secondDown, 10, 300 to 200, 400 to 200)
        touch(MotionEvent.ACTION_MOVE, 20, 300 to 180, 400 to 180)
        touch(MotionEvent.ACTION_MOVE, 40, 300 to 150, 400 to 150)
        touch(MotionEvent.ACTION_MOVE, 60, 310 to 140, 410 to 140)
        touch(secondUp, 400, 310 to 140, 410 to 140)
        touch(MotionEvent.ACTION_UP, 410, 310 to 140)
        assertEquals(listOf("point 0.44 0.40", "scroll 0 -30 pixels", "scroll 10 -10 pixels"), heard)
    }

    @Test fun pinchingOnlyMovesThePicture() = onScreen {
        touch(MotionEvent.ACTION_DOWN, 0, 300 to 250)
        touch(secondDown, 10, 300 to 250, 500 to 250)
        touch(MotionEvent.ACTION_MOVE, 20, 280 to 250, 520 to 250)
        touch(MotionEvent.ACTION_MOVE, 40, 160 to 250, 640 to 250)
        touch(secondUp, 60, 160 to 250, 640 to 250)
        touch(MotionEvent.ACTION_UP, 70, 160 to 250)
        assertEquals(emptyList<String>(), heard)
        // Twice as large around the middle: what is at a quarter of the view is now at three eighths of the picture.
        touch(MotionEvent.ACTION_DOWN, 1000, 200 to 125)
        touch(MotionEvent.ACTION_UP, 1050, 200 to 125)
        assertEquals(listOf("point 0.38 0.38", "0 down 0.38 0.38 x1", "0 up 0.38 0.38 x1"), heard)
    }

    @Test fun tappingTwiceIsADoubleClick() = onScreen {
        for (time in listOf(0L, 150L)) { touch(MotionEvent.ACTION_DOWN, time, 400 to 250); touch(MotionEvent.ACTION_UP, time + 40, 400 to 250) }
        assertEquals(listOf("0 down 0.50 0.50 x1", "0 down 0.50 0.50 x2"), heard.filter { "down" in it })
    }

    @Test fun nothingHappensOutsideThePicture() = onScreen {
        view.setRoom(Box(0f, 0f, 800 * unit, 900 * unit), Box(0f, 0f, 800 * unit, 900 * unit))
        touch(MotionEvent.ACTION_DOWN, 0, 400 to 50); touch(MotionEvent.ACTION_UP, 40, 400 to 50)
        assertEquals(emptyList<String>(), heard)
    }

    /** Slowly, so that the pointer goes one and a half times as far. */
    private fun slide(from: Int, to: Int, y: Int, time: Long) { for ((step, x) in (if (to > from) from..to step 2 else from downTo to step 2).withIndex()) touch(MotionEvent.ACTION_MOVE, time + step * 20, x to y) }

    @Test fun aFingerMovesThePointer() = onScreen {
        view.isMouse = true
        // Wherever the finger is, the click is where the pointer is: at first in the middle.
        touch(MotionEvent.ACTION_DOWN, 0, 700 to 60); touch(MotionEvent.ACTION_UP, 40, 700 to 60)
        assertEquals(listOf("point 0.50 0.50", "0 down 0.50 0.50 x1", "0 up 0.50 0.50 x1"), heard)
        heard.clear()
        touch(MotionEvent.ACTION_DOWN, 1000, 100 to 400); slide(100, 180, 400, 1020); touch(MotionEvent.ACTION_UP, 2000, 180 to 400)
        assertEquals("120 of 800 further, and no click", "point 0.65 0.50", heard.last())
        assertFalse(heard.any { "down" in it })
        heard.clear()
        touch(MotionEvent.ACTION_DOWN, 3000, 300 to 200); touch(secondDown, 3030, 300 to 200, 400 to 200); touch(secondUp, 3100, 300 to 200, 400 to 200); touch(MotionEvent.ACTION_UP, 3110, 300 to 200)
        assertEquals(listOf("point 0.65 0.50", "1 down 0.65 0.50 x1", "1 up 0.65 0.50 x1"), heard)
        heard.clear()
        // Two fingers scroll where the pointer is, not where they are.
        touch(MotionEvent.ACTION_DOWN, 5000, 300 to 200); touch(secondDown, 5010, 300 to 200, 400 to 200)
        touch(MotionEvent.ACTION_MOVE, 5020, 300 to 180, 400 to 180); touch(MotionEvent.ACTION_MOVE, 5040, 300 to 150, 400 to 150)
        touch(secondUp, 5400, 300 to 150, 400 to 150); touch(MotionEvent.ACTION_UP, 5410, 300 to 150)
        assertEquals(listOf("point 0.65 0.50", "scroll 0 -30 pixels"), heard)
    }

    /** Zoomed in it is more exact: the same way of the finger is less of the picture. */
    @Test fun zoomMakesThePointerMoreExact() = onScreen {
        view.isMouse = true
        repeat(3) { view.step(larger = true) }
        touch(MotionEvent.ACTION_DOWN, 0, 100 to 400); slide(100, 140, 400, 20); touch(MotionEvent.ACTION_UP, 1000, 140 to 400)
        assertEquals("point 0.54 0.50", heard.last())
        heard.clear()
        // Something comes over the picture while a finger is down.
        touch(MotionEvent.ACTION_DOWN, 3000, 100 to 100)
        view.isInFront = false; view.isInFront = true
        touch(MotionEvent.ACTION_MOVE, 3050, 200 to 100); touch(MotionEvent.ACTION_UP, 3100, 200 to 100)
        assertEquals(emptyList<String>(), heard)
    }

    /** A finger rolls a little while it taps. At an edge the pointer can't go along, and near one the picture must not come. */
    @Test fun aTapNearAnEdgeClicksWhereThePointerWas() = onScreen {
        view.isMouse = true
        var time = 0L
        for (zoom in listOf(1, 2)) {
            for (at in listOf(800 to 500, 764 to 456, 0 to 0, 20 to 480, 799 to 3)) {
                view.onGenericMotionEvent(fingers(MotionEvent.ACTION_HOVER_MOVE, time, at, source = InputDevice.SOURCE_MOUSE))
                fun tap(x: Int, y: Int): List<String> {
                    heard.clear(); time += 1000
                    touch(MotionEvent.ACTION_DOWN, time, 100 to 400)
                    for (step in 1..4) touch(MotionEvent.ACTION_MOVE, time + step * 20, 100 + x * step / 4 to 400 + y * step / 4)
                    touch(MotionEvent.ACTION_UP, time + 100, 100 + x to 400 + y)
                    return heard.filter { "down" in it || "up" in it }
                }
                val still = tap(0, 0)
                assertEquals(2, still.size)
                for ((x, y) in listOf(4 to 0, -4 to 0, 3 to 3, 0 to -4)) assertEquals("At $at, $zoom times as large, rolling $x $y", still, tap(x, y))
            }
            repeat(3) { view.step(larger = true) }
        }
    }

    @Test fun aMouseWorksLikeAMouse() = onScreen {
        val mouse = InputDevice.SOURCE_MOUSE
        view.onGenericMotionEvent(fingers(MotionEvent.ACTION_HOVER_MOVE, 0, 200 to 125, source = mouse))
        view.onGenericMotionEvent(fingers(MotionEvent.ACTION_SCROLL, 10, 200 to 125, source = mouse) { setAxisValue(MotionEvent.AXIS_VSCROLL, 1f) })
        assertEquals(listOf("point 0.25 0.25", "scroll 0 3 lines"), heard)
    }

    /** Its wheel goes with right Alt, though nobody knew yet that it wasn't for Tiptop. */
    @Test fun rightAltIsThereBeforeTheWheel() = onScreen(ownKey = "alt") {
        val state = KeyEvent.META_ALT_ON or KeyEvent.META_ALT_RIGHT_ON
        view.key(KeyEvent(start, start, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ALT_RIGHT, 0, state))
        assertEquals(emptyList<String>(), heard)
        view.onGenericMotionEvent(fingers(MotionEvent.ACTION_SCROLL, 10, 200 to 125, source = InputDevice.SOURCE_MOUSE) { setAxisValue(MotionEvent.AXIS_VSCROLL, 1f) })
        view.key(KeyEvent(start, start, KeyEvent.ACTION_UP, KeyEvent.KEYCODE_ALT_RIGHT, 0, 0))
        assertEquals(listOf("key e6 down", "scroll 0 3 lines", "key e6 up"), heard)
    }

    /** Android tells every view below the mouse about its buttons, also when something lies over that view. The press itself comes only to the one in front. */
    @Test fun aMouseButtonOnSomethingElseStaysThere() = onScreen {
        fun button(action: Int, time: Long) = view.button(MotionEvent.BUTTON_PRIMARY, action == MotionEvent.ACTION_BUTTON_PRESS, Point(200 * unit, 125 * unit), time)
        fun press(action: Int, time: Long) { view.onTouchEvent(fingers(action, time, 200 to 125, source = InputDevice.SOURCE_MOUSE)) }
        button(MotionEvent.ACTION_BUTTON_PRESS, 0); button(MotionEvent.ACTION_BUTTON_RELEASE, 10)
        assertEquals(emptyList<String>(), heard)
        press(MotionEvent.ACTION_DOWN, 1000); button(MotionEvent.ACTION_BUTTON_PRESS, 1000); button(MotionEvent.ACTION_BUTTON_RELEASE, 1050); press(MotionEvent.ACTION_UP, 1050)
        assertEquals(listOf("0 down 0.25 0.25 x1", "0 up 0.25 0.25 x1"), heard)
        heard.clear()
        view.isInFront = false
        press(MotionEvent.ACTION_DOWN, 2000); button(MotionEvent.ACTION_BUTTON_PRESS, 2000); button(MotionEvent.ACTION_BUTTON_RELEASE, 2050); press(MotionEvent.ACTION_UP, 2050)
        view.onGenericMotionEvent(fingers(MotionEvent.ACTION_HOVER_MOVE, 2100, 300 to 125, source = InputDevice.SOURCE_MOUSE))
        assertEquals(emptyList<String>(), heard)
    }

    @Test fun keysBelongToTheOtherComputer() = onScreen {
        // A real keyboard's Q: Linux's number 16, whatever the layout says it is.
        assertTrue(view.key(KeyEvent(start, start, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_A, 0, 0, 1, 16)))
        assertTrue(view.key(KeyEvent(start, start, KeyEvent.ACTION_UP, KeyEvent.KEYCODE_A, 0, 0, 1, 16)))
        assertFalse(view.key(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_VOLUME_UP)))
        assertFalse(view.key(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_BACK)))
        assertEquals(listOf("key 14 down", "key 14 up"), heard)
    }

    /** Shift takes the short way, past the on-screen keyboard, and this key the long one. */
    @Test fun aKeyKeepsItsShiftAlsoWhenThatIsUpAlready() = onScreen {
        fun left(action: Int, state: Int) = view.key(KeyEvent(start, start, action, KeyEvent.KEYCODE_DPAD_LEFT, 0, state))
        val shift = KeyEvent.META_SHIFT_ON or KeyEvent.META_SHIFT_LEFT_ON
        left(KeyEvent.ACTION_DOWN, shift); left(KeyEvent.ACTION_UP, 0)
        assertEquals(listOf("key e1 down", "key 50 down", "key 50 up", "key e1 up"), heard)
        heard.clear()
        view.key(KeyEvent(start, start, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_SHIFT_LEFT, 0, shift)); left(KeyEvent.ACTION_DOWN, shift); left(KeyEvent.ACTION_UP, shift)
        view.key(KeyEvent(start, start, KeyEvent.ACTION_UP, KeyEvent.KEYCODE_SHIFT_LEFT, 0, 0))
        assertEquals("Only once when it is really down", listOf("key e1 down", "key 50 down", "key 50 up", "key e1 up"), heard)
    }

    /** What the on-screen keyboard says about Shift may be old, new or nothing. What counts is how it was when the key was pressed. */
    @Test fun aKeyHasTheShiftItWasPressedWith() = onScreen {
        val shift = KeyEvent.META_SHIFT_ON or KeyEvent.META_SHIFT_LEFT_ON
        fun pressed(state: Int) = view.onKeyPreIme(KeyEvent.KEYCODE_ENTER, KeyEvent(start, start, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER, 0, state))
        fun key(action: Int, code: Int, state: Int) = view.key(KeyEvent(start, start, action, code, 0, state))
        // A keyboard that never says that Shift is down.
        key(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_SHIFT_LEFT, 0); pressed(0)
        key(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER, 0); key(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_ENTER, 0); key(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_SHIFT_LEFT, 0)
        assertEquals(listOf("key e1 down", "key 28 down", "key 28 up", "key e1 up"), heard)
        for (said in listOf(0, shift)) {
            heard.clear()
            pressed(0)
            key(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_SHIFT_LEFT, shift)
            key(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER, said); key(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_ENTER, said)
            assertEquals("Shift came after it", listOf("key e1 down", "key e1 up", "key 28 down", "key e1 down", "key 28 up"), heard)
            heard.clear()
            pressed(shift)
            key(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER, said); key(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_ENTER, said)
            assertEquals("Shift is down", listOf("key 28 down", "key 28 up"), heard)
            key(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_SHIFT_LEFT, 0)
            heard.clear()
            pressed(shift)
            key(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER, said); key(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_ENTER, said)
            assertEquals("Shift is up again", listOf("key e1 down", "key 28 down", "key 28 up", "key e1 up"), heard)
            // The same through the on-screen keyboard's other way back.
            val keyboard = view.onCreateInputConnection(EditorInfo())
            heard.clear()
            pressed(0)
            key(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_SHIFT_LEFT, shift)
            keyboard.sendKeyEvent(KeyEvent(start, start, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER, 0, said))
            key(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_SHIFT_LEFT, 0)
            assertEquals("Shift came after it", listOf("key e1 down", "key e1 up", "key 28 down", "key 28 up", "key e1 down", "key e1 up"), heard)
        }
    }

    /** On-screen keyboards keep changing the word being typed, and give text instead of keys. */
    @Test fun theKeyboardTypesInEveryLanguage() = onScreen {
        val keyboard = view.onCreateInputConnection(EditorInfo())
        keyboard.setComposingText("سل", 1)
        keyboard.commitText("سلام 🙂", 1)
        keyboard.setComposingText("e", 1)
        keyboard.commitText("é", 1)
        assertEquals(listOf("text سل", "text ام", "key 2c down", "key 2c up", "text 🙂", "text e", "key 2a down", "key 2a up", "text é"), heard)
    }
}
