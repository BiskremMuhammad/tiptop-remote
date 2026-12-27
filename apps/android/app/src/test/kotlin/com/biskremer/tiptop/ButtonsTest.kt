package com.biskremer.tiptop

import androidx.compose.runtime.AbstractApplier
import androidx.compose.runtime.Composition
import androidx.compose.runtime.MonotonicFrameClock
import androidx.compose.runtime.Recomposer
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import com.biskremer.tiptop.ui.OnlyFor
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertSame
import org.junit.Test

class ButtonsTest {
    private val screen = object : MonotonicFrameClock {
        override suspend fun <R> withFrameNanos(onFrame: (Long) -> R): R { delay(16); return onFrame(System.nanoTime()) }
    }

    /** Holds nothing: only what is composed counts here. */
    private class NoTree : AbstractApplier<Unit>(Unit) {
        override fun insertTopDown(index: Int, instance: Unit) {}
        override fun insertBottomUp(index: Int, instance: Unit) {}
        override fun remove(index: Int, count: Int) {}
        override fun move(from: Int, to: Int, count: Int) {}
        override fun onClear() {}
    }

    /** A press belongs to the button it began on. With a real finger and a real key: `PressTest`. */
    @Test fun `another computer in front has a button of its own`() = runBlocking {
        var id by mutableStateOf("a")
        var does by mutableStateOf("Open")
        var name by mutableStateOf("Studio Mac")
        var button: Any? = null
        var shown = ""
        val recomposer = Recomposer(coroutineContext + screen)
        launch(screen) { recomposer.runRecomposeAndApplyChanges() }
        val composition = Composition(NoTree(), recomposer)
        composition.setContent { OnlyFor(id, does) { shown = "$id $does $name"; button = remember { Any() } } }
        suspend fun seen(expected: String): Any? {
            repeat(50) { if (shown != expected) { Snapshot.sendApplyNotifications(); delay(20) } }
            check(shown == expected) { shown }
            return button
        }

        val first = seen("a Open Studio Mac")
        name = "Desk"
        assertSame("Only its name changed", first, seen("a Open Desk"))
        id = "b"
        val second = seen("b Open Desk")
        assertNotSame(first, second)
        does = "Pair"
        assertNotSame(second, seen("b Pair Desk"))
        composition.dispose()
        recomposer.cancel()
        coroutineContext.cancelChildren()
    }
}
