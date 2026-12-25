package com.biskremer.tiptop

import androidx.compose.runtime.AbstractApplier
import androidx.compose.runtime.Composition
import androidx.compose.runtime.MonotonicFrameClock
import androidx.compose.runtime.Recomposer
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.graphics.ImageBitmap
import com.biskremer.tiptop.engine.HostSystem
import com.biskremer.tiptop.engine.InternalException
import com.biskremer.tiptop.ui.DeviceArt
import com.biskremer.tiptop.ui.DeviceLook
import com.biskremer.tiptop.ui.Lamp
import com.biskremer.tiptop.ui.LastFew
import com.biskremer.tiptop.ui.Lit
import com.biskremer.tiptop.ui.Still
import com.biskremer.tiptop.ui.TurnPlayer
import com.biskremer.tiptop.ui.evenly
import com.biskremer.tiptop.ui.ifItFits
import com.biskremer.tiptop.ui.litOrDark
import com.biskremer.tiptop.ui.pictureOf
import com.biskremer.tiptop.ui.unlessItBreaks
import java.lang.reflect.Proxy
import java.util.concurrent.atomic.AtomicInteger
import kotlin.random.Random
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.delay
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** Pictures that come late, or not at all. */
class PicturesTest {
    private val look = DeviceLook.empty
    private fun picture() = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(ImageBitmap::class.java)) { self, method, others ->
        when (method.name) { "equals" -> self === others[0]; "hashCode" -> System.identityHashCode(self); else -> "a picture" }
    } as ImageBitmap

    private val before = Lit(byteArrayOf(1), HostSystem.WINDOWS)
    private val after = Lit(byteArrayOf(1), HostSystem.WINDOWS)

    @Test fun `there is a computer to see while its big picture is loading`() = runBlocking {
        val big = CompletableDeferred<String?>()
        val picture = Still(null, null) { "small" }
        assertEquals("At once, before anything was loaded", "small", picture.now)
        val loading = launch { picture.show(null) { big.await() } }
        delay(50)
        assertEquals("small", picture.now)
        big.complete("big")
        loading.join()
        assertEquals("big", picture.now)
        assertNull("The same computer only gets sharper", picture.before)
    }

    @Test fun `a big picture that is there is shown right away`() =
        assertEquals("big", Still("big", null) { error("The small one isn't needed") }.now)

    @Test fun `it stays when the big picture never comes`() = runBlocking {
        val picture = Still(null, null) { "small" }
        picture.show(null) { null }
        picture.show(after) { null }
        assertEquals("small", picture.now)
        assertNull(picture.before)
    }

    /** Sixty pictures a second, as a screen gives them. Time only goes on when everything waits for it, so it doesn't matter how busy the computer is. */
    private fun onScreen(check: suspend CoroutineScope.() -> Unit) = runTest {
        val clock = testScheduler
        withContext(object : MonotonicFrameClock {
            override suspend fun <R> withFrameNanos(onFrame: (Long) -> R): R { delay(16); return onFrame(clock.currentTime * 1_000_000) }
        }) { check() }
    }

    @Test fun `at the start one that comes in a moment is the first to be seen`() = runBlocking {
        val picture = Still(null, after, waits = true) { "dark" }
        assertNull(picture.now)
        val showing = launch { picture.show(after) { delay(50); "lit" } }
        delay(20)
        assertNull("Not the dark one first", picture.now)
        showing.join()
        assertTrue(picture.now == "lit" && picture.before == null)
    }

    @Test fun `at the start one that takes longer fades in over the dark one`() = onScreen {
        val picture = Still(null, after, waits = true) { "dark" }
        val big = CompletableDeferred<String?>()
        val showing = launch { picture.show(after) { big.await() } }
        delay(600)
        assertEquals("dark", picture.now)
        big.complete("lit")
        delay(200)
        assertTrue(picture.now == "lit" && picture.before == "dark" && picture.far < 1)
        showing.join()
        assertNull(picture.before)
    }

    @Test fun `at the start there is a dark one when the big picture never comes`() = runBlocking {
        val picture = Still(null, after, waits = true) { "dark" }
        picture.show(after) { null }
        assertEquals("dark", picture.now)
    }

    @Test fun `another wallpaper fades in over the old one`() = onScreen {
        val picture = Still("dark", null) { null }
        val fading = launch { picture.show(after) { "lit" } }
        delay(200)
        assertTrue(picture.now == "lit" && picture.before == "dark" && picture.far > 0 && picture.far < 1)
        fading.join()
        assertTrue(picture.now == "lit" && picture.before == null && picture.far == 1f)
    }

    @Test fun `when one comes after the other the last one stays`() = onScreen {
        val picture = Still("dark", null) { null }
        val first = launch { picture.show(before) { "first" } }
        delay(100)
        first.cancel(); first.join()
        picture.show(after) { "second" }
        assertTrue(picture.now == "second" && picture.before == null && picture.far == 1f)
    }

    @Test fun `it is the same wallpaper only when it is the same file`() {
        assertTrue(before == before.copy() && before.hashCode() == before.copy().hashCode())
        assertTrue(before != after && before != before.copy(system = HostSystem.LINUX))
    }

    @Test fun `only two pictures are lit at a time, also when nobody waits for them any more`() = runBlocking {
        val (now, most) = AtomicInteger() to AtomicInteger()
        val lamp = Lamp(2)
        val all = List(12) { launch { lamp.light { most.accumulateAndGet(now.incrementAndGet(), ::maxOf); Thread.sleep(20); now.decrementAndGet() } } }
        delay(30)
        all.take(6).forEach { it.cancel() }
        all.joinAll()
        assertEquals(2, most.get())
        assertEquals(0, now.get())
    }

    @Test fun `the turn loads two steps at a time`() = runBlocking {
        var now = 0; var most = 0
        val turn = TurnPlayer(this) { _, _, _ -> most = maxOf(most, ++now); delay(5); now--; picture() }
        turn.face("a", look, still = false); turn.finished()
        assertEquals(2, most)
        coroutineContext.cancelChildren()
    }

    @Test fun `a wallpaper that breaks the engine leaves a dark screen`() {
        assertEquals("lit", litOrDark("wallpaper") { if (it == null) "dark" else "lit" })
        assertEquals("dark", litOrDark("wallpaper") { if (it == null) "dark" else throw InternalException("panicked") })
        assertNull(litOrDark<String, String>("wallpaper") { throw InternalException("panicked") })
        assertNull(unlessItBreaks<String> { throw InternalException("panicked") })
        assertThrows(CancellationException::class.java) { litOrDark<String, String>("wallpaper") { throw CancellationException("gone") } }
    }

    @Test fun `without enough memory there is no picture, and the app goes on`() {
        assertNull(ifItFits<String> { throw OutOfMemoryError() })
        assertThrows(OutOfMemoryError::class.java) { litOrDark<String, String>("wallpaper") { throw OutOfMemoryError() } }
    }

    @Test fun `nothing stays that was drawn with a file that is gone`() {
        val (old, new) = byteArrayOf(1) to byteArrayOf(1)
        val pictures = LastFew<Lit, String>(3) { it.wallpaper }
        fun of(file: ByteArray?) = Lit(file, HostSystem.MAC)
        pictures.keep(listOf(old, new))
        for (file in listOf(old, new, null)) pictures[of(file)] = "picture"
        pictures.keep(listOf(new))
        assertNull("It has the same in it, but it is another file", pictures[of(old)])
        assertTrue(pictures[of(new)] != null && pictures[of(null)] != null)
        pictures[of(old)] = "drawn while it went"
        assertNull(pictures[of(old)])
    }

    @Test fun `the picture that wasn't used the longest goes first`() {
        val pictures = LastFew<Int, String>(2) { null }
        pictures[1] = "one"; pictures[2] = "two"
        assertEquals("one", pictures[1])
        pictures[3] = "three"
        assertEquals(listOf("one", null, "three"), listOf(pictures[1], pictures[2], pictures[3]))
    }

    @Test fun `a wallpaper that is gone doesn't stay on the screen`() = runBlocking {
        val picture = Still("old", before) { if (it == after) "dark" else "old" }
        picture.show(after) { null }
        assertTrue(picture.now == "dark" && picture.before == null)
    }

    @Test fun `another computer with the same look stays as it is`() = runBlocking {
        val turn = TurnPlayer(this) { _, _, _ -> picture() }
        turn.face("a", look, before, still = false); turn.finished()
        assertTrue(turn.image("a", look) != null && turn.turned("a", look) == 1f)
        assertTrue(turn.image("b", look) == null && turn.turned("b", look) == 0f)
        coroutineContext.cancelChildren()
    }

    @Test fun `the first steps are loaded again for another wallpaper`() = runBlocking {
        val loaded = mutableListOf<Lit?>()
        val turn = TurnPlayer(this) { _, lit, _ -> loaded += lit; picture() }
        turn.prepare("a", look, before); turn.finished()
        turn.prepare("a", look, before); turn.finished()
        assertEquals(List(15) { before }, loaded)
        turn.prepare("a", look, after); turn.finished()
        assertEquals(List(15) { before } + List(15) { after }, loaded)
        coroutineContext.cancelChildren()
    }

    @Test fun `another wallpaper doesn't wait for the first steps of the old one`() = runBlocking {
        val (old, new) = picture() to picture()
        val turn = TurnPlayer(this) { _, lit, _ -> if (lit == before) { delay(60_000); old } else new }
        turn.prepare("a", look, before)
        delay(20)
        turn.prepare("a", look, after)
        withTimeout(5000) { turn.finished() }
        turn.face("a", look, after, still = false); turn.finished()
        assertSame(new, turn.image("a", look))
        coroutineContext.cancelChildren()
    }

    @Test fun `the turn begins before all of it is loaded`() = runBlocking {
        val turn = TurnPlayer(this) { _, _, step -> if (step < 15) picture() else CompletableDeferred<ImageBitmap?>().await() }
        turn.face("a", look, still = false)
        delay(100)
        assertTrue(turn.image("a", look) != null && turn.step("a", look) > 0)
        assertEquals("The shadow is where this picture needs it", 0, turn.step("b", look))
        coroutineContext.cancelChildren()
    }

    @Test fun `a turn that is half there doesn't wait for the rest`() = runBlocking {
        val there = evenly((1..15).toList()).take(5)
        val turn = TurnPlayer(this) { _, _, step -> if (step in there) picture() else CompletableDeferred<ImageBitmap?>().await() }
        turn.prepare("a", look)
        delay(50)
        turn.face("a", look, still = false)
        withTimeout(1500) { turn.finished() }
        assertEquals(1f, turn.turned("a", look))
        coroutineContext.cancelChildren()
    }

    @Test fun `however many steps are there, they are spread evenly`() {
        val all = DeviceArt.turn(isSmall = false)
        val few = DeviceArt.turn(isSmall = true)
        assertEquals((1..15).toList(), all)
        assertEquals(listOf(1, 3, 5, 7, 9, 11, 13, 15), few)
        for ((steps, first, gap) in listOf(Triple(all, 4, 5), Triple(all, 8, 3), Triple(few, 4, 6))) {
            val order = evenly(steps)
            assertEquals(steps, order.sorted())
            assertEquals(15, order[0])
            val there = (listOf(0) + order.take(first)).sorted()
            assertTrue("$there", there.zipWithNext { one, next -> next - one }.max() <= gap)
        }
    }

    @Test fun `nothing stays when memory is short, but a turn still ends`() = runBlocking {
        val loaded = mutableListOf<Int>()
        val turn = TurnPlayer(this) { _, _, step -> loaded += step; picture() }
        turn.prepare("a", look); turn.finished()
        turn.letGo(); loaded.clear()
        turn.face("a", look, still = false); delay(100)
        assertTrue("They were gone", 15 in loaded)
        turn.letGo()
        withTimeout(3000) { turn.finished() }
        assertEquals(1f, turn.turned("a", look))
        turn.goBack(); turn.finished()
        assertNull(turn.image("a", look))
        coroutineContext.cancelChildren()
    }

    /** The system's page for the PIN of the phone stops the app in the middle of opening. */
    @Test fun `stopped while it faces you, it still does when the app is back`() = runBlocking {
        val loaded = mutableListOf<Int>()
        val turn = TurnPlayer(this) { _, _, step -> loaded += step; picture() }
        turn.face("a", look, still = false); turn.finished()
        val facing = turn.image("a", look)
        turn.letGo()
        assertEquals(1f, turn.turned("a", look))
        assertTrue("The same picture", facing != null && turn.image("a", look) === facing)
        turn.goBack(); turn.finished()
        assertEquals(0f, turn.turned("a", look))
        // At rest again, what was given back is drawn again, now and after every stop.
        loaded.clear()
        turn.prepare("a", look); turn.finished()
        assertEquals((1..14).toList(), loaded.sorted())
        turn.letGo(); loaded.clear()
        turn.prepare("a", look); turn.finished()
        assertEquals((1..15).toList(), loaded.sorted())
        coroutineContext.cancelChildren()
    }

    @Test fun `a step that is being drawn when the turn begins isn't drawn again`() = runBlocking {
        val loaded = mutableListOf<Int>()
        val turn = TurnPlayer(this) { _, _, step -> loaded += step; delay(50); picture() }
        turn.prepare("a", look)
        delay(20)
        turn.face("a", look, still = false); turn.finished()
        assertEquals("$loaded", loaded.distinct(), loaded)
        assertEquals(1f, turn.turned("a", look))
        coroutineContext.cancelChildren()
    }

    @Test fun `a slow phone leaves steps out instead of turning slower`() = runBlocking {
        val loaded = mutableListOf<Int>()
        val turn = TurnPlayer(this) { _, _, step -> loaded += step; delay(200); picture() }
        turn.face("a", look, still = false)
        // All of them would take 1600 ms.
        withTimeout(1000) { turn.finished() }
        assertEquals(1f, turn.turned("a", look))
        assertTrue("$loaded", 15 in loaded && loaded.size < 12)
        coroutineContext.cancelChildren()
    }

    @Test fun `it gets to the end when a step is missing, and back`() = runBlocking {
        val all = List(16) { picture() }
        val turn = TurnPlayer(this) { _, _, step -> if (step == 7) null else all[step] }
        turn.face("a", look, still = false)
        withTimeout(5000) { turn.finished() }
        assertSame(all[15], turn.image("a", look))
        assertEquals(1f, turn.turned("a", look))
        turn.goBack()
        withTimeout(5000) { turn.finished() }
        assertNull(turn.image("a", look))
    }

    @Test fun `whatever is asked in between, the turn ends where it should`() = runBlocking {
        val looks = listOf(DeviceLook.empty, DeviceLook.fallback)
        for (seed in 0 until 12) {
            val random = Random(seed)
            val missing = List(random.nextInt(5)) { random.nextInt(1, 15) }
            val all = looks.associateWith { List(16) { picture() } }
            val turn = TurnPlayer(this) { look, _, step -> delay(random.nextLong(0, 12)); if (step in missing) null else all.getValue(look)[step] }
            repeat(25) {
                val one = looks.random(random)
                when (random.nextInt(3)) { 0 -> turn.prepare("a", one); 1 -> turn.face("a", one, still = random.nextInt(6) == 0); else -> turn.goBack() }
                delay(random.nextLong(0, 150))
                for (look in looks) turn.image("a", look)?.let { assertTrue("A picture of another computer", it in all.getValue(look)) }
            }
            val last = looks.random(random)
            turn.face("a", last, still = false)
            withTimeout(8000) { turn.finished() }
            assertSame(all.getValue(last)[15], turn.image("a", last))
            assertEquals(1f, turn.turned("a", last))
            turn.goBack()
            withTimeout(8000) { turn.finished() }
            for (look in looks) { assertNull(turn.image("a", look)); assertEquals(0f, turn.turned("a", look)) }
        }
        coroutineContext.cancelChildren()
    }

    @Test fun `the turn stays at hand for the computer in front, and for no other`() = runBlocking {
        val loaded = mutableListOf<Int>()
        val turn = TurnPlayer(this) { _, _, step -> loaded += step; picture() }
        turn.prepare("a", look); turn.finished()
        assertEquals((1..15).toList(), loaded.sorted())
        turn.face("a", look, still = false); turn.finished()
        turn.goBack(); turn.finished()
        turn.keepOnly("a", look, null)
        turn.prepare("a", look); turn.finished()
        assertEquals("Nothing is drawn twice", 15, loaded.size)
        turn.keepOnly("b", look, null)
        turn.prepare("a", look); turn.finished()
        assertEquals(30, loaded.size)
        coroutineContext.cancelChildren()
    }

    @Test fun `it ends too when nothing of the turn can be loaded`() = runBlocking {
        val turn = TurnPlayer(this) { _, _, _ -> null }
        for (still in listOf(true, false)) {
            turn.face("a", look, still = still)
            withTimeout(3000) { turn.finished() }
            assertNull(turn.image("a", look))
            turn.goBack(); turn.finished()
        }
        coroutineContext.cancelChildren()
    }

    // MARK: The small pictures in the looks

    /** Holds nothing: only what is composed counts here. */
    private class NoTree : AbstractApplier<Unit>(Unit) {
        override fun insertTopDown(index: Int, instance: Unit) {}
        override fun insertBottomUp(index: Int, instance: Unit) {}
        override fun remove(index: Int, count: Int) {}
        override fun move(from: Int, to: Int, count: Int) {}
        override fun onClear() {}
    }

    @Test fun `a place in the looks is empty until its own picture is there`() = onScreen {
        val server = DeviceLook(DeviceLook.Kind.Tower, "server", DeviceLook.Finish.Sand)
        val easel = DeviceLook(DeviceLook.Kind.Desktop, "easel", DeviceLook.Finish.Sand)
        val olive = easel.copy(finish = DeviceLook.Finish.Olive)
        val coming = listOf(server, easel, olive).associateWith { CompletableDeferred<String?>() }
        var place by mutableStateOf(server)
        var shown: String? = null
        val recomposer = Recomposer(coroutineContext)
        launch { recomposer.runRecomposeAndApplyChanges() }
        val composition = Composition(NoTree(), recomposer)
        composition.setContent { shown = pictureOf(place, null) { look, _ -> coming.getValue(look).await() } }
        // More than once: what arrives meanwhile has to be told too.
        suspend fun seen(): String? { repeat(4) { Snapshot.sendApplyNotifications(); delay(40) }; return shown }

        assertNull(seen())
        coming.getValue(server).complete("server")
        assertEquals("server", seen())
        place = easel
        assertNull("A server under the name of an easel", seen())
        coming.getValue(easel).complete("easel")
        assertEquals("easel", seen())
        place = olive
        assertEquals("Another finish: the old one stays for the moment", "easel", seen())
        coming.getValue(olive).complete("olive")
        assertEquals("olive", seen())
        composition.dispose()
        recomposer.cancel()
        coroutineContext.cancelChildren()
    }
}
