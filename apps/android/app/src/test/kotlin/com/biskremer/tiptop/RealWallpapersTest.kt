package com.biskremer.tiptop

import com.biskremer.tiptop.engine.EngineException
import com.biskremer.tiptop.engine.HostSystem
import com.biskremer.tiptop.engine.KeptWallpaper
import com.biskremer.tiptop.engine.NearHost
import com.biskremer.tiptop.engine.Verdict
import com.biskremer.tiptop.engine.WallpaperEvents
import com.biskremer.tiptop.engine.WallpapersInterface
import com.biskremer.tiptop.security.AppLock.Answer
import com.biskremer.tiptop.security.LockKeeper
import com.biskremer.tiptop.security.OwnQuestions
import com.biskremer.tiptop.security.PhonePin
import com.biskremer.tiptop.ui.LEAST
import com.biskremer.tiptop.ui.LOOKS
import com.biskremer.tiptop.ui.Lit
import com.biskremer.tiptop.ui.looksRoom
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** With an engine that only remembers. */
class RealWallpapersTest {
    private class Engine(private val events: WallpaperEvents) : WallpapersInterface {
        val files = ConcurrentHashMap<String, ByteArray>()
        val off = ConcurrentHashMap.newKeySet<String>()!!
        @Volatile var isAllOn = true
        @Volatile var isFull = false
        @Volatile var hasLightBar = true
        val uses = mutableListOf<Boolean>()
        /** Just before what was read is handed over. */
        @Volatile var whileReading: () -> Unit = {}
        /** As in the engine: it begins when somebody uses the app, and ends the moment nobody does. */
        var isVisiting = false
        override fun setInUse(isInUse: Boolean) { uses += isInUse; isVisiting = isInUse }
        override fun setNear(computers: List<NearHost>) {}
        // Read from the disk again each time, so never the same object.
        override fun wallpaper(id: String) = files[id]?.takeIf { isAllOn && id !in off }?.let { KeptWallpaper(it.copyOf(), null, hasLightBar) }
        override fun isOn(): Boolean { whileReading(); return isAllOn }
        override fun setOn(on: Boolean) { isAllOn = on; saved() }
        override fun isOnFor(id: String) = id !in off
        override fun setOnFor(id: String, on: Boolean) { if (on) off -= id else off += id; saved() }
        private fun saved() { events.changed(); if (isFull) throw EngineException.Closed() }
        fun arrives(id: String, vararg file: Byte) { files[id] = file; events.changed() }
    }

    private val scope = CoroutineScope(Dispatchers.Unconfined + Job())
    private lateinit var engine: Engine
    private fun wallpapers(scope: CoroutineScope, hasScreens: Boolean = true, files: Map<String, ByteArray> = emptyMap()) =
        RealWallpapers(hasScreens, scope, { listOf("mac", "pc") }) { events -> Engine(events).also { engine = it; it.files += files } }
    /** This thread is the main one. */
    private fun test(hasScreens: Boolean = true, files: Map<String, ByteArray> = emptyMap(), check: suspend RealWallpapers.() -> Unit) = runBlocking {
        wallpapers(this, hasScreens, files).check()
        coroutineContext.cancelChildren()
    }
    /** What is read comes from another thread. */
    private suspend fun soon(what: String, check: () -> Boolean) {
        val end = System.nanoTime() + 5_000_000_000
        while (!check()) { assertTrue(what, System.nanoTime() < end); delay(2) }
    }
    @After fun stop() = scope.cancel()

    @Test fun `before one arrives a Mac has ours, and the others are dark`() = test {
        assertEquals(Lit(null, HostSystem.MAC), on("mac", HostSystem.MAC))
        assertNull(on("pc", HostSystem.WINDOWS))
        assertNull(on("pc", HostSystem.LINUX))
        assertNull("Nobody knows its bar", on("mac", null))
    }

    @Test fun `with the old pictures nothing is drawn`() = test(hasScreens = false) { assertNull(on("mac", HostSystem.MAC)) }

    @Test fun `without an engine there are no switches`() = RealWallpapers(true, scope, { emptyList() }, null).run {
        assertTrue(!hasSwitches && isOn && isOnFor("mac"))
        assertNotNull(on("mac", HostSystem.MAC))
        inUse(true); set(false); found(emptyList())
        assertTrue(isOn)
    }

    @Test fun `one that is here already shows at once`() = test(files = mapOf("pc" to byteArrayOf(1))) {
        assertArrayEquals(byteArrayOf(1), on("pc", HostSystem.WINDOWS)!!.wallpaper)
    }

    @Test fun `whoever keeps pictures hears which files are left`() = test(files = mapOf("pc" to byteArrayOf(1))) {
        var here = listOf<ByteArray>()
        whenKept = { here = it.toList() }
        assertTrue("At once", here.single() === on("pc", HostSystem.WINDOWS)!!.wallpaper)
        engine.arrives("pc", 2)
        soon("The new one") { here.singleOrNull().contentEquals(byteArrayOf(2)) }
        engine.files.clear(); engine.setOn(true)
        soon("Gone") { here.isEmpty() }
    }

    @Test fun `the bar may change under the same wallpaper`() = test(files = mapOf("pc" to byteArrayOf(1), "mac" to byteArrayOf(2))) {
        val light = on("pc", HostSystem.WINDOWS)!!
        assertEquals("bar-windows-1.60-0.14.webp", light.bar("1.60-0.14"))
        engine.hasLightBar = false; engine.setOn(true)
        soon("Dark") { on("pc", HostSystem.WINDOWS)?.hasLightBar == false }
        val dark = on("pc", HostSystem.WINDOWS)!!
        assertTrue("Drawn again, with the same file", dark != light && dark.wallpaper === light.wallpaper)
        assertEquals("bar-windows-dark-1.60-0.14.webp", dark.bar("1.60-0.14"))
        assertEquals("Only Windows has two", "bar-mac-1.60-0.14.webp", on("mac", HostSystem.MAC)!!.bar("1.60-0.14"))
    }

    /** Here the main thread hears of it at once, in the middle of making it. */
    @Test fun `the engine may call before it is ready`() {
        val made = RealWallpapers(true, scope, { listOf("pc") }) { events -> events.changed(); Engine(events).also { it.files["pc"] = byteArrayOf(1) } }
        assertArrayEquals(byteArrayOf(1), made.on("pc", HostSystem.WINDOWS)!!.wallpaper)
    }

    @Test fun `one that arrives during the first look isn't lost`() {
        val made = RealWallpapers(true, scope, { listOf("pc") }) { events ->
            Engine(events).also {
                it.files["pc"] = byteArrayOf(1)
                it.whileReading = { it.whileReading = {}; it.arrives("pc", 2); Thread.sleep(200) }
            }
        }
        runBlocking { soon("The older one stayed") { made.on("pc", HostSystem.WINDOWS)?.wallpaper.contentEquals(byteArrayOf(2)) } }
    }

    @Test fun `one that arrives shows, and stays the same until it is another one`() = test {
        engine.arrives("pc", 1)
        soon("It arrived") { on("pc", HostSystem.WINDOWS) != null }
        val first = on("pc", HostSystem.WINDOWS)
        engine.arrives("mac", 2)
        soon("The other one too") { on("mac", HostSystem.MAC)?.wallpaper != null }
        assertEquals("Nothing to draw again", first, on("pc", HostSystem.WINDOWS))
        engine.arrives("pc", 3)
        soon("Another one") { on("pc", HostSystem.WINDOWS) != first }
    }

    @Test fun `a switch counts at once, also when it cannot be saved`() = test(files = mapOf("mac" to byteArrayOf(1), "pc" to byteArrayOf(2))) {
        engine.isFull = true
        set("pc", false)
        assertTrue(!isOnFor("pc") && isOnFor("mac"))
        assertNull(on("pc", HostSystem.WINDOWS))
        assertNotNull(on("mac", HostSystem.MAC)!!.wallpaper)
        set(false)
        assertTrue(!isOn && on("mac", HostSystem.MAC) == Lit(null, HostSystem.MAC))
        soon("The engine heard it") { !engine.isAllOn && "pc" in engine.off }
    }

    @Test fun `the last tap on a switch counts`() = test {
        repeat(51) { set(it % 2 == 0); set("pc", it % 2 == 1) }
        soon("All were heard") { engine.isAllOn && "pc" in engine.off }
        delay(50)
        assertTrue(isOn && !isOnFor("pc") && engine.isAllOn && "pc" in engine.off)
    }

    // MARK: Asking other computers

    private val questions = mutableListOf<CompletableDeferred<Answer>>()
    private val lock = LockKeeper(scope, OwnQuestions(), object : LockKeeper.Phone {
        override val isReady = true
        override val pin = object : PhonePin {
            override val hasPin = false
            override val isPinLocked = false
            override suspend fun isThePin(typed: String) = Verdict.Locked
            override suspend fun forgivePin() {}
        }
        override val computerIsOpen = false
        override val isOff = false
        override suspend fun ask(offersPin: Boolean, ownPage: () -> Boolean) = CompletableDeferred<Answer>().also(questions::add).await()
    }) { 0L }
    private fun unlocked(): RealWallpapers = wallpapers(scope).also {
        lock.used = it::inUse
        lock.visible(); lock.toFront()
        assertTrue("It is still locked", !engine.isVisiting && engine.uses.isEmpty())
        questions.last().complete(Answer.Yes)
        assertTrue(engine.isVisiting)
    }

    @Test fun `it asks only once the owner opened the lock, and a visit ends when that closes`() {
        unlocked()
        lock.behind(); lock.left()
        assertTrue("The visit goes on behind the lock", !engine.isVisiting)
        lock.visible(); lock.toFront()
        assertTrue("In front, but locked", !engine.isVisiting)
        questions.last().complete(Answer.Cancelled)
        assertTrue(!engine.isVisiting)
        lock.unlock(); questions.last().complete(Answer.Yes)
        assertEquals(listOf(true, false, true), engine.uses)
    }

    @Test fun `in the list of recent apps it asks nobody`() {
        unlocked()
        lock.behind()
        assertTrue(!engine.isVisiting)
        lock.toFront()
        assertTrue("It wasn't locked", engine.isVisiting)
    }

    @Test fun `when the app starts anew the old one stops asking`() {
        unlocked()
        val old = engine
        lock.used = {}
        assertTrue(!old.isVisiting)
        lock.used = wallpapers(scope)::inUse
        assertTrue(engine.isVisiting && !old.isVisiting)
    }

    // MARK: Room for the looks

    @Test fun `the looks leave some room for the computer`() {
        assertEquals(LOOKS, looksRoom(5, hasSwitch = true, isPhone = true, free = 800f))
        assertEquals(516f, looksRoom(12, hasSwitch = false, isPhone = true, free = 800f))
        assertEquals(569f, looksRoom(12, hasSwitch = true, isPhone = true, free = 800f))
        assertEquals(400f, looksRoom(12, hasSwitch = true, isPhone = true, free = 600f))
        assertEquals("In half a phone the computer gives way first", 290f, looksRoom(12, hasSwitch = true, isPhone = true, free = 400f))
        assertEquals("But it keeps its least", 300f - LEAST, looksRoom(12, hasSwitch = true, isPhone = true, free = 300f))
        for (free in 221..900) for (shapes in listOf(5, 12)) assertTrue("$shapes in $free", free - looksRoom(shapes, hasSwitch = true, isPhone = true, free.toFloat()) >= LEAST)
    }
}
