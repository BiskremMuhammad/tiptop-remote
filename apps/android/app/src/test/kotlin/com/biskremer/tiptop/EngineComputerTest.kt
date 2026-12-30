package com.biskremer.tiptop

import android.view.Surface
import com.biskremer.tiptop.engine.Peer
import com.biskremer.tiptop.engine.PictureFormat
import com.biskremer.tiptop.engine.PictureInfo
import com.biskremer.tiptop.engine.SessionInterface
import com.biskremer.tiptop.screen.Computer
import com.biskremer.tiptop.screen.EngineComputer
import com.biskremer.tiptop.screen.EngineEvents
import com.biskremer.tiptop.screen.PictureDecoder
import java.lang.reflect.Proxy
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** What the other computer sends, and a device that can't always show it. */
class EngineComputerTest {
    private enum class Can { Show, Start, Nothing }

    /** The other computer, which sends whole pictures when asked, and a device that can do this much with each codec. */
    private inner class Pair(var codec: String, private val hevc: Can, private val h264: Can) {
        val asked = CopyOnWriteArrayList<String>()
        val made = CopyOnWriteArrayList<String>()
        val shown = LinkedBlockingQueue<String>()
        val ends = CopyOnWriteArrayList<OpeningProblem>()
        val end = CountDownLatch(1)
        private val pictures = LinkedBlockingQueue<PictureInfo>()

        /** What the engine and the app are told, in this order. */
        val told = CopyOnWriteArrayList<String>()
        fun send(whole: Boolean, display: UInt? = null, width: UInt = 5120u, saysFormat: Boolean = whole) { pictures.put(PictureInfo(1u, whole, if (saysFormat) PictureFormat(codec, width, 2880u, byteArrayOf(1)) else null, display)) }

        private val session = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(SessionInterface::class.java)) { _, method, _ ->
            // Kotlin puts something behind the name of what takes a UInt.
            when (method.name.substringBefore('-')) {
                "seen" -> { told += "seen"; null }
                "host" -> Peer(byteArrayOf(1), "Studio", 0, null, null, null, false)
                "nextPicture" -> pictures.poll(5, TimeUnit.SECONDS)
                "readPicture" -> byteArrayOf(1)
                "restartVideo" -> { told += "again"; send(true) }
                "showOnlyH264" -> { asked += "h264"; send(false); send(true); codec = "h264"; send(true) }
                else -> null
            }
        } as SessionInterface

        private val listener = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(Computer.Listener::class.java)) { _, method, others ->
            if (method.name == "cover") told += "cover"
            if (method.name == "size") told += "size ${others[0]}"
            if (method.name.startsWith("sees")) told += "sees"
            if (method.name == "ended") { ends += others[0] as OpeningProblem; end.countDown() }
            null
        } as Computer.Listener

        val computer = EngineComputer(session, EngineEvents {}, listener) { format, _, isComing, isShown, failed ->
            made += format.codec
            val can = if (format.codec == "hevc") hevc else h264
            check(can != Can.Nothing) { "refused" }
            object : PictureDecoder {
                @Volatile override var hasFailed = false
                override fun awaitRoom(milliseconds: Long) = if (hasFailed) null else 0
                override fun feed(index: Int, picture: ByteArray): Boolean {
                    if (can == Can.Show) { isComing(); isShown(); shown.put(format.codec) } else { hasFailed = true; failed() }
                    return true
                }
                override fun close() { hasFailed = true }
            }
        }

        fun sees(codec: String) = assertEquals(codec, shown.poll(5, TimeUnit.SECONDS))
        fun start() { send(true); computer.draw(Surface(null)) }
    }

    @Test fun `a device that refuses HEVC asks once for H264 and goes on`() {
        val pair = Pair("hevc", hevc = Can.Nothing, h264 = Can.Show)
        pair.start()
        pair.sees("h264")
        assertEquals("What still came in HEVC wasn't tried again", listOf("hevc", "h264"), pair.made)
        assertEquals(listOf("h264"), pair.asked)
        assertTrue(pair.ends.isEmpty())
        pair.computer.leave()
    }

    @Test fun `also in the middle of a session, and when the decoder fails only later`() {
        for ((hevc, tries) in listOf(Can.Nothing to 1, Can.Start to 2)) {
            val pair = Pair("h264", hevc, h264 = Can.Show)
            pair.start()
            pair.sees("h264")
            pair.codec = "hevc"
            pair.send(true)
            pair.sees("h264")
            assertEquals(List(tries) { "hevc" }, pair.made.filter { it == "hevc" })
            assertEquals(listOf("h264"), pair.asked)
            assertTrue(pair.ends.isEmpty())
            pair.computer.leave()
        }
    }

    @Test fun `the picture is back after the surface was gone, also when nothing moves over there`() {
        val pair = Pair("h264", hevc = Can.Show, h264 = Can.Show)
        pair.start()
        pair.sees("h264")
        pair.computer.draw(null)
        // Whatever comes meanwhile has nowhere to go.
        Thread.sleep(200)
        pair.computer.draw(Surface(null))
        pair.sees("h264")
        pair.computer.leave()
    }

    @Test fun `it ends when H264 fails too`() {
        for (h264 in listOf(Can.Nothing, Can.Start)) {
            val pair = Pair("hevc", hevc = Can.Nothing, h264)
            pair.start()
            assertTrue(pair.end.await(5, TimeUnit.SECONDS))
            assertEquals(listOf<OpeningProblem>(OpeningProblem.Failed), pair.ends)
            assertEquals(listOf("h264"), pair.asked)
            pair.computer.leave()
        }
    }

    @Test fun `another display has a decoder of its own, and its size counts only once it is seen`() {
        val pair = Pair("h264", hevc = Can.Show, h264 = Can.Show)
        pair.send(true, 1u, 1600u)
        pair.computer.draw(Surface(null))
        pair.sees("h264")
        pair.send(true, 1u, 1600u)
        pair.sees("h264")
        assertEquals("size 1600", pair.told.first())
        assertEquals("Said once", 1, pair.told.count { it == "seen" })
        pair.told.clear()
        pair.made.clear()
        pair.send(true, 2u, 1920u)
        pair.sees("h264")
        assertEquals(listOf("cover", "seen", "size 1920", "sees"), pair.told.toList())
        assertEquals(1, pair.made.size)
        pair.computer.leave()
    }

    /** As when the main one is unplugged. The engine says no format, because the decoder could stay, and until `seen` it sends no click and nothing typed. */
    @Test fun `the computer changes to an equally big display by itself, and the engine hears at once that it is seen`() {
        val pair = Pair("h264", hevc = Can.Show, h264 = Can.Show)
        pair.send(true, 2u)
        pair.computer.draw(Surface(null))
        pair.sees("h264")
        pair.told.clear()
        pair.made.clear()
        pair.send(true, 1u, saysFormat = false)
        pair.sees("h264")
        assertEquals(listOf("cover", "seen", "size 5120", "sees"), pair.told.toList())
        // The next ones go on in the same decoder, and nothing is asked for twice.
        pair.send(false, 1u)
        pair.sees("h264")
        assertEquals(1, pair.made.size)
        assertEquals(listOf("cover", "seen", "size 5120", "sees"), pair.told.toList())
        pair.computer.leave()
    }
}
