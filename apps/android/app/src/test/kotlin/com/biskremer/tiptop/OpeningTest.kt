package com.biskremer.tiptop

import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import com.biskremer.tiptop.engine.EngineException
import com.biskremer.tiptop.engine.Verdict
import com.biskremer.tiptop.engine.ViewerPrompts
import com.biskremer.tiptop.screen.Computer
import com.biskremer.tiptop.screen.whyItEnded
import java.lang.reflect.Proxy
import kotlin.random.Random
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Every opening asks the person, once and always anew, however often and wherever somebody taps. */
class OpeningTest {
    private fun <T> pretend(type: Class<T>, answer: (String, Array<Any?>) -> Any? = { _, _ -> null }): T = type.cast(
        Proxy.newProxyInstance(javaClass.classLoader, arrayOf(type)) { self, method, others ->
            when (method.name) { "equals" -> self === others[0]; "hashCode" -> System.identityHashCode(self); "toString" -> "pretend"; else -> answer(method.name, others ?: emptyArray()) }
        },
    )!!

    /** Asks until `yes`. */
    private inner class Asking : Opener {
        var questions = 0
        var atOnce = 0
        var mostAtOnce = 0
        var yes = CompletableDeferred<Unit>()
        var letGo = 0
        override val hosts = listOf("a", "b", "gone").map { Opener.Host(it, it, it.toByteArray(), "laptop-slim") }
        override val hasPin = true
        override val isPinLocked = false
        override suspend fun isThePin(typed: String) = Verdict.Locked
        override suspend fun forgivePin() {}
        override suspend fun setPin(pin: String) {}
        override fun forget(host: Opener.Host) {}
        override fun rename(host: Opener.Host, name: String) {}
        override suspend fun open(host: Opener.Host?, nearby: Nearby?, prompts: ViewerPrompts, listener: Computer.Listener): Computer {
            questions++; atOnce++
            mostAtOnce = maxOf(mostAtOnce, atOnce)
            try { yes.await() } finally { atOnce-- }
            return pretend(Computer::class.java) { name, _ -> if (name == "leave") letGo++; null }
        }
    }

    private fun settings(): Settings {
        val empty = pretend(SharedPreferences::class.java) { name, others -> if (name.startsWith("get")) others[1] else null }
        return Settings(object : ContextWrapper(null) {
            override fun getSharedPreferences(name: String?, mode: Int) = empty
            override fun getApplicationContext(): Context = this
        })
    }

    private fun test(check: suspend (ViewerService, Asking, ViewerService.Device, ViewerService.Device) -> Unit) = runBlocking {
        val asking = Asking()
        val viewer = ViewerService(asking, settings(), this)
        viewer.found(listOf(Nearby("a", "a", "", 1, "laptop-slim"), Nearby("b", "b", "", 2, "laptop-slim")))
        val (a, b) = viewer.devices.filter { it.isReachable }
        check(viewer, asking, a, b)
        coroutineContext.cancelChildren()
    }
    private suspend fun settle() = delay(20)

    @Test fun `many taps are one question`() = test { viewer, asking, a, b ->
        repeat(5) { viewer.open(a) }
        viewer.open(b); yield()
        viewer.open(a); yield()
        assertEquals(1, asking.questions)
        // Cancelled, but not gone yet.
        viewer.cancel(); viewer.open(a)
        assertEquals(1, asking.questions)
        settle()
        assertNull(viewer.opening); assertNull(viewer.session)
        assertEquals(0, asking.atOnce)
    }

    @Test fun `with a computer open no other one is asked for`() = test { viewer, asking, a, b ->
        viewer.open(a)
        asking.yes.complete(Unit); settle()
        assertNotNull(viewer.session)
        viewer.open(b); viewer.open(a); settle()
        assertEquals(1, asking.questions)
    }

    @Test fun `a computer that shows nothing or stops answering says so, and can be tried again`() {
        assertEquals("That computer couldn’t show its screen. Try again.", whyItEnded(EngineException.NoPicture(allowed = true)))
        assertEquals("That computer stopped answering. Try again.", whyItEnded(EngineException.TimedOut()))
        assertEquals("The connection to that computer ended.", whyItEnded(EngineException.Closed()))
    }

    @Test fun `opening it again asks again`() = test { viewer, asking, a, _ ->
        viewer.open(a)
        asking.yes.complete(Unit); settle()
        viewer.closeAll()
        assertNull(viewer.session)
        assertEquals("While it holds on, no wallpaper is asked for", 1, asking.letGo)
        asking.yes = CompletableDeferred()
        viewer.open(a); settle()
        assertEquals(2, asking.questions)
        assertNull(viewer.session)
    }

    @Test fun `cancelled in the moment of the yes, it stays closed`() = test { viewer, asking, a, _ ->
        viewer.open(a); settle()
        asking.yes.complete(Unit); viewer.cancel(); settle()
        assertNull(viewer.session)
    }

    @Test fun `cancelled in the moment of the tap, the next tap works`() = test { viewer, asking, a, _ ->
        viewer.open(a); viewer.cancel(); settle()
        assertNull(viewer.opening)
        viewer.open(a); settle()
        assertEquals(1, asking.atOnce)
    }

    @Test fun `one that is away is not asked for`() = test { viewer, asking, _, _ ->
        viewer.open(viewer.devices.first { !it.isReachable }); settle()
        assertEquals(0, asking.questions)
        assertNull(viewer.opening)
    }

    @Test fun `in any order there is never more than one question, and nothing opens without a yes`() = test { viewer, asking, a, b ->
        val random = Random(1)
        repeat(3000) {
            when (random.nextInt(5)) { 0, 1 -> viewer.open(a); 2 -> viewer.open(b); 3 -> viewer.cancel(); else -> yield() }
            assertNull(viewer.session)
        }
        viewer.cancel(); settle()
        assertTrue(asking.questions > 1)
        assertEquals(1, asking.mostAtOnce)
        assertEquals(0, asking.atOnce)
    }
}
