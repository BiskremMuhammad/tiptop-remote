package com.biskremer.tiptop

import androidx.compose.ui.graphics.ImageBitmap
import com.biskremer.tiptop.ui.DeviceLook
import com.biskremer.tiptop.ui.TurnPlayer
import com.biskremer.tiptop.ui.smallFirst
import java.lang.reflect.Proxy
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Test

/** Pictures that come late, or not at all. */
class PicturesTest {
    private val look = DeviceLook.empty
    private fun picture() = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(ImageBitmap::class.java)) { self, method, others ->
        when (method.name) { "equals" -> self === others[0]; "hashCode" -> System.identityHashCode(self); else -> "a picture" }
    } as ImageBitmap

    @Test fun `there is a computer to see while its big picture is loading`() = runBlocking {
        val shown = mutableListOf<String>()
        val big = CompletableDeferred<String?>()
        val showing = launch { smallFirst("small", { big.await() }) { shown += it } }
        delay(50)
        assertEquals(listOf("small"), shown)
        big.complete("big")
        showing.join()
        assertEquals(listOf("small", "big"), shown)
    }

    @Test fun `it stays when the big picture never comes`() = runBlocking {
        val shown = mutableListOf<String>()
        smallFirst("small", { null }) { shown += it }
        assertEquals(listOf("small"), shown)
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
}
