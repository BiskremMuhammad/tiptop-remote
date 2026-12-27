package com.biskremer.tiptop

import android.content.Intent
import android.graphics.Rect
import android.os.SystemClock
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

/** Settings, Help and the licences scroll below "Done", never under it, also with the largest text. */
@RunWith(AndroidJUnit4::class)
class PagesTest {
    private val test = InstrumentationRegistry.getInstrumentation()

    @Test fun withNormalText() = scrollsBelowDone(1f)
    @Test fun withTheLargestText() = scrollsBelowDone(2f)

    private fun scrollsBelowDone(letters: Float) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
        val window = test.startActivitySync(Intent(test.targetContext, ComponentActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as ComponentActivity
        try {
            test.runOnMainSync {
                val model = Demo.model(test.targetContext, Intent().putExtra("demo", "1").putExtra("account", "devices"), scope)!!
                window.setContent {
                    CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, letters)) { TiptopTheme(false) { MainView(model, {}, {}, {}, {}, {}, {}) {} } }
                }
            }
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
        } finally { test.runOnMainSync { window.finish(); scope.cancel() } }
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
