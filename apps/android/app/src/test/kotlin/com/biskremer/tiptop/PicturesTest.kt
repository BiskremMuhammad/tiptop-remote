package com.biskremer.tiptop

import androidx.compose.ui.graphics.ImageBitmap
import com.biskremer.tiptop.ui.DeviceLook
import com.biskremer.tiptop.ui.Loading
import com.biskremer.tiptop.ui.TurnPlayer
import java.lang.reflect.Proxy
import kotlin.random.Random
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** Pictures that come late, or not at all. */
class PicturesTest {
    private val look = DeviceLook.empty
    private fun picture() = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(ImageBitmap::class.java)) { self, method, others ->
        when (method.name) { "equals" -> self === others[0]; "hashCode" -> System.identityHashCode(self); else -> "a picture" }
    } as ImageBitmap

    @Test fun `there is a computer to see while its big picture is loading`() = runBlocking {
        val big = CompletableDeferred<String?>()
        val picture = Loading(null, { "small" }) { big.await() }
        assertEquals("At once, before anything was loaded", "small", picture.now)
        val loading = launch { picture.load() }
        delay(50)
        assertEquals("small", picture.now)
        big.complete("big")
        loading.join()
        assertEquals("big", picture.now)
    }

    @Test fun `a big picture that is there is shown right away`() =
        assertEquals("big", Loading("big", { error("The small one isn't needed") }) { "big" }.now)

    @Test fun `it stays when the big picture never comes`() = runBlocking {
        val picture = Loading(null, { "small" }) { null }
        picture.load()
        assertEquals("small", picture.now)
    }

    @Test fun `the turn begins before all of it is loaded`() = runBlocking {
        val first = picture()
        val turn = TurnPlayer(this) { _, step -> if (step == 1) first else CompletableDeferred<ImageBitmap?>().await() }
        turn.face(look, still = false)
        delay(100)
        assertSame(first, turn.image(look))
        coroutineContext.cancelChildren()
    }

    @Test fun `it gets to the end when a step is missing, and back`() = runBlocking {
        val all = List(16) { picture() }
        val turn = TurnPlayer(this) { _, step -> if (step == 7) null else all[step] }
        turn.face(look, still = false)
        withTimeout(5000) { turn.finished() }
        assertSame(all[15], turn.image(look))
        assertEquals(1f, turn.turned(look))
        turn.goBack()
        withTimeout(5000) { turn.finished() }
        assertNull(turn.image(look))
    }

    @Test fun `whatever is asked in between, the turn ends where it should`() = runBlocking {
        val looks = listOf(DeviceLook.empty, DeviceLook.fallback)
        for (seed in 0 until 12) {
            val random = Random(seed)
            val missing = List(random.nextInt(5)) { random.nextInt(1, 15) }
            val all = looks.associateWith { List(16) { picture() } }
            val turn = TurnPlayer(this) { look, step -> delay(random.nextLong(0, 12)); if (step in missing) null else all.getValue(look)[step] }
            repeat(25) {
                val one = looks.random(random)
                when (random.nextInt(3)) { 0 -> turn.prepare(one); 1 -> turn.face(one, still = random.nextInt(6) == 0); else -> turn.goBack() }
                delay(random.nextLong(0, 150))
                for (look in looks) turn.image(look)?.let { assertTrue("A picture of another computer", it in all.getValue(look)) }
            }
            val last = looks.random(random)
            turn.face(last, still = false)
            withTimeout(8000) { turn.finished() }
            assertSame(all.getValue(last)[15], turn.image(last))
            assertEquals(1f, turn.turned(last))
            turn.goBack()
            withTimeout(8000) { turn.finished() }
            for (look in looks) { assertNull(turn.image(look)); assertEquals(0f, turn.turned(look)) }
        }
        coroutineContext.cancelChildren()
    }

    @Test fun `the first steps are kept, and no others`() = runBlocking {
        val loaded = mutableListOf<Int>()
        val turn = TurnPlayer(this) { _, step -> loaded += step; picture() }
        turn.prepare(look); turn.finished()
        assertEquals(listOf(1, 2, 3), loaded.sorted())
        turn.face(look, still = false); turn.finished()
        assertEquals((1..15).toList(), loaded.sorted())
        turn.goBack(); turn.finished()
        loaded.clear()
        turn.face(look, still = false); turn.finished()
        assertEquals((4..15).toList(), loaded.sorted())
        coroutineContext.cancelChildren()
    }

    @Test fun `it ends too when nothing of the turn can be loaded`() = runBlocking {
        val turn = TurnPlayer(this) { _, _ -> null }
        for (still in listOf(true, false)) {
            turn.face(look, still)
            withTimeout(3000) { turn.finished() }
            assertNull(turn.image(look))
            turn.goBack(); turn.finished()
        }
        coroutineContext.cancelChildren()
    }
}
