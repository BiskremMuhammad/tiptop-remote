package com.biskremer.tiptop

import android.accessibilityservice.AccessibilityServiceInfo
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Rect
import android.os.SystemClock
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.ViewConfiguration
import android.view.accessibility.AccessibilityNodeInfo
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.biskremer.tiptop.ui.MainView
import com.biskremer.tiptop.ui.TiptopTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Settings, Help and the licences scroll below "Done", never under it, also with the largest text. What is selected there, or in the list of computers, can be read. */
@RunWith(AndroidJUnit4::class)
class PagesTest {
    private val test = InstrumentationRegistry.getInstrumentation()

    @Test fun withNormalText() = scrollsBelowDone(1f)
    @Test fun withTheLargestText() = scrollsBelowDone(2f)

    /** The app with pretend computers, for as long as `work` takes. */
    private fun shown(letters: Float, isList: Boolean = false, work: () -> Unit) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
        val window = test.startActivitySync(Intent(test.targetContext, ComponentActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as ComponentActivity
        var before = false
        lateinit var model: AppModel
        try {
            test.runOnMainSync {
                model = Demo.model(test.targetContext, Intent().putExtra("demo", if (isList) "eight" else "1").putExtra("account", "devices"), scope)!!
                before = model.settings.homeIsList
                model.settings.homeIsList = isList
                window.setContent {
                    CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, letters)) { TiptopTheme(false) { MainView(model, {}, {}, {}, {}, {}, {}) {} } }
                }
            }
            work()
        } finally { test.runOnMainSync { model.settings.homeIsList = before; window.finish(); scope.cancel() } }
    }

    @Test fun aKeyboardSelectsBelowTheFadeInSettings() = shown(1f) { choose("Settings"); until("No settings") { "Done" in names() }; selectsBelowTheFade() }
    @Test fun aKeyboardSelectsBelowTheFadeInHelp() = shown(3f) { choose("Help"); until("No Help") { "Done" in names() }; selectsBelowTheFade(3f) }
    @Test fun aKeyboardSelectsBelowTheFadeInTheList() = shown(1f, isList = true) { until("No list") { "Show as carousel" in names() }; selectsBelowTheFade() }

    @Test fun choicesStandSideBySideWithNormalText() = shown(1f) { val stands = choices(); assertEquals("Not side by side: $stands", 1, stands.map { it.top }.distinct().size) }

    @Test fun choicesThatDontFitStandBelowEachOther() = shown(2f) {
        val stands = choices()
        assertTrue("Not one below the other: $stands", stands.zipWithNext().all { (one, next) -> next.top >= one.bottom })
        assertEquals("Not equally wide: $stands", 1, stands.map { it.width() }.distinct().size)
    }

    /** Where the four choices of "Close when I stop using it" stand, once all of them are on the screen. */
    private fun choices(): List<Rect> {
        val four = listOf("5 min", "15 min", "1 hour", "Never")
        choose("Settings"); until("No settings") { "Done" in names() }
        // In small steps: a whole screen at once can jump over them.
        repeat(20) { if (!names().containsAll(four)) drag(600) }
        assertTrue("Not all four are there: ${names()}", names().containsAll(four))
        // The chosen one can't be clicked, but all of them can be chosen.
        return four.map { name -> Rect().also { place -> generateSequence(nodes().first { name(it) == name }) { it.parent }.first { it.isCheckable }.getBoundsInScreen(place) } }
    }

    /** Down to the end with Tab, then up again. */
    private fun selectsBelowTheFade(letters: Float = 1f) {
        val fade = 24 * letters * test.targetContext.resources.displayMetrics.density
        var seen = 0
        test.setInTouchMode(false)
        try {
            for (keys in listOf(0, KeyEvent.META_SHIFT_ON or KeyEvent.META_SHIFT_LEFT_ON)) repeat(30) {
                val now = SystemClock.uptimeMillis()
                for (action in listOf(KeyEvent.ACTION_DOWN, KeyEvent.ACTION_UP)) test.sendKeySync(KeyEvent(now, now, action, KeyEvent.KEYCODE_TAB, 0, keys))
                settle()
                val page = all().firstOrNull { it.isScrollable } ?: return@repeat
                val selected = all().lastOrNull { it.isFocused && it.isFocusable } ?: return@repeat
                val isScrolled = page.actionList.any { it.id == AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD }
                if (!isScrolled || generateSequence(selected.parent) { it.parent }.none { it == page }) return@repeat
                seen++
                val edge = Rect().also(page::getBoundsInScreen).top + fade
                // What shows: the element itself may be larger, up to what a finger needs.
                val shows = (0 until selected.childCount).mapNotNull(selected::getChild).firstOrNull { name(it) != null } ?: selected
                assertTrue("\"${name(shows)}\" is selected in the fade", listOf(shows, selected).maxOf { Rect().also(it::getBoundsInScreen).top } >= edge - 1)
            }
        } finally { test.setInTouchMode(true) }
        assertTrue("Nothing was selected on a page that is scrolled", seen > 1)
    }

    /** As TalkBack does it: a line that is half gone comes only just to the edge. */
    @Test fun withTalkBackALineAtTheEdgeCanBeRead() = shown(1f) {
        choose("Settings")
        for (line in listOf("Your devices", "This phone")) {
            until("No $line") { line in names() }
            val atRest = darkest(line)
            val top = Rect().also(all().first { it.isScrollable }::getBoundsInScreen).top
            // The first bit only tells Android that this is no tap.
            val way = place(line).centerY() - top + ViewConfiguration.get(test.targetContext).scaledTouchSlop
            drag(way)
            val automation = test.uiAutomation
            val before = automation.serviceInfo.flags
            automation.serviceInfo = automation.serviceInfo.apply { flags = flags or AccessibilityServiceInfo.FLAG_REQUEST_TOUCH_EXPLORATION_MODE }
            try {
                settle()
                val half = nodes().firstOrNull { name(it) == line }
                assertTrue("The test didn't bring \"$line\" to the edge", half != null && place(line).top == top)
                half!!.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SHOW_ON_SCREEN.id)
                settle()
                assertEquals("\"$line\" can't be read at the edge", atRest.toFloat(), darkest(line).toFloat(), 12f)
            } finally { automation.serviceInfo = automation.serviceInfo.apply { flags = before } }
            settle()
            while (all().firstOrNull { it.isScrollable }?.performAction(AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD) == true) settle()
        }
    }

    /** Up by so much, and it stops where the finger does. */
    private fun drag(way: Int) {
        val (x, y) = test.targetContext.resources.displayMetrics.run { widthPixels / 2f to heightPixels * 0.7f }
        val down = SystemClock.uptimeMillis()
        fun touch(action: Int, moved: Float) { MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, x, y - moved, 0).run { source = InputDevice.SOURCE_TOUCHSCREEN; test.uiAutomation.injectInputEvent(this, true); recycle() } }
        touch(MotionEvent.ACTION_DOWN, 0f)
        for (step in 1..20) { SystemClock.sleep(20); touch(MotionEvent.ACTION_MOVE, way * step / 20f) }
        for (rest in 1..5) { SystemClock.sleep(60); touch(MotionEvent.ACTION_MOVE, way.toFloat()) }
        touch(MotionEvent.ACTION_UP, way.toFloat())
        settle()
    }

    /** How dark its letters are, from 0 to 255. */
    private fun darkest(name: String): Int {
        val place = place(name)
        val picture = test.uiAutomation.takeScreenshot().copy(Bitmap.Config.ARGB_8888, false)
        return (place.top until place.bottom).minOf { y -> (place.left until place.right).minOf { x -> Color.red(picture.getPixel(x, y)) } }
    }

    private fun scrollsBelowDone(letters: Float) = shown(letters) {
        for ((way, title) in listOf(listOf("Settings") to "Settings", listOf("Help") to "Tiptop Remote", listOf("Help", "Licences") to "Licences")) {
            way.forEach(::choose)
            until("$title isn't there") { "Done" in names() && title in names() }
            val done = place("Done")
            assertTrue("$title: on top of each other", place(title).top >= done.bottom)
            val before = place(title).top
            if (scroll()) {
                assertTrue("$title: it didn't scroll, $before, ${nodes().map { "${name(it)} ${Rect().also(it::getBoundsInScreen)}" }}", title !in names() || place(title).top < before || place(title).height() < done.height())
                assertEquals("$title: Done moved", done, place("Done"))
                for (node in nodes()) if (name(node) != "Done") assertTrue("$title: \"${name(node)}\" is under Done", Rect().also(node::getBoundsInScreen).top >= done.bottom)
            } else assertTrue("$title has to scroll", title == "Tiptop Remote")
            choose("Done")
            if (way.size > 1) { until("Help isn't back") { "Tiptop Remote" in names() }; choose("Done") }
            until("The home screen isn't back") { "Help" in names() }
        }
    }

    private fun name(node: AccessibilityNodeInfo) = (node.contentDescription ?: node.text)?.toString()
    /** Everything with a name that shows. */
    private fun nodes(): List<AccessibilityNodeInfo> = all().filter { name(it) != null && it.isVisibleToUser }
    private fun all(): List<AccessibilityNodeInfo> {
        val found = mutableListOf<AccessibilityNodeInfo>()
        fun look(node: AccessibilityNodeInfo) { node.refresh(); found += node; for (index in 0 until node.childCount) node.getChild(index)?.let(::look) }
        test.uiAutomation.rootInActiveWindow?.let(::look)
        return found
    }
    private fun names() = nodes().map(::name)
    private fun place(name: String) = Rect().also(nodes().first { name(it) == name }::getBoundsInScreen)

    private fun until(what: String, isSo: () -> Boolean) {
        val end = SystemClock.uptimeMillis() + 10_000
        while (!isSo()) { assertTrue(what, SystemClock.uptimeMillis() < end); SystemClock.sleep(100) }
        settle()
    }
    private fun settle() { test.waitForIdleSync(); SystemClock.sleep(700) }
    private fun choose(name: String) {
        until("Not there: $name") { name in names() }
        assertTrue(name, generateSequence(nodes().first { name(it) == name }) { it.parent }.first { it.isClickable }.performAction(AccessibilityNodeInfo.ACTION_CLICK))
        settle()
    }
    private fun scroll() = (all().firstOrNull { it.isScrollable }?.performAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD) == true).also { settle() }
}
