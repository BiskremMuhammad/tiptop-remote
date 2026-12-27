package com.biskremer.tiptop

import java.nio.ByteBuffer
import java.io.ByteArrayOutputStream
import androidx.core.graphics.createBitmap
import android.graphics.ImageDecoder
import android.graphics.Color
import android.graphics.Bitmap
import android.content.ClipData
import android.content.ClipDescription
import android.content.Context
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.PersistableBundle
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.biskremer.tiptop.screen.ClipboardSync
import com.biskremer.tiptop.screen.Picked
import com.biskremer.tiptop.security.Asker
import com.biskremer.tiptop.security.DeviceKey
import com.biskremer.tiptop.security.SealedStorage
import com.biskremer.tiptop.security.ViewerKey
import com.biskremer.tiptop.engine.HostSystem
import com.biskremer.tiptop.engine.PlatformException
import com.biskremer.tiptop.engine.ScreenPlace
import com.biskremer.tiptop.engine.SignReason
import com.biskremer.tiptop.engine.lightScreens
import com.biskremer.tiptop.engine.screenPictureOf
import com.biskremer.tiptop.ui.DeviceArt
import com.biskremer.tiptop.ui.DeviceLook
import com.biskremer.tiptop.ui.Lit
import java.security.KeyFactory
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/** What only a device can tell. The device needs a screen lock. */
@RunWith(AndroidJUnit4::class)
class OnDeviceTest {
    private val context: Context = InstrumentationRegistry.getInstrumentation().targetContext

    @Test fun theDeviceKeySignsUnattended() = runBlocking {
        val key = DeviceKey()
        assertEquals(65, key.publicKey().size)
        assertEquals(64, key.sign("hello".toByteArray(), SignReason.Unattended).size)
        assertArrayEquals(key.publicKey(), DeviceKey().publicKey())
    }

    @Test fun theViewerKeyNeverSignsWithoutThePerson() {
        assumeTrue("Set a screen lock first", Asker.hasScreenLock(context))
        val watcher = object : ViewerKey.Watcher { override fun asks(isAsking: Boolean, reason: com.biskremer.tiptop.engine.SignReason?) {}; override fun refused(why: com.biskremer.tiptop.OpeningProblem, reason: com.biskremer.tiptop.engine.SignReason?) {}; override fun lost() {}; override val other = "" }
        assertEquals(65, ViewerKey(Asker(), watcher).publicKey().size)
        val key = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.getKey("viewer", null) as PrivateKey
        val info = KeyFactory.getInstance(key.algorithm, "AndroidKeyStore").getKeySpec(key, KeyInfo::class.java)
        assertTrue(info.isUserAuthenticationRequired)
        assertTrue(info.userAuthenticationValidityDurationSeconds <= 0)
        assertEquals(KeyProperties.ORIGIN_GENERATED, info.origin)
        assertNull(key.encoded)
        // Straight to the chip, around the prompt.
        assertThrows(Exception::class.java) { Signature.getInstance("SHA256withECDSA").apply { initSign(key); update(1) }.sign() }
    }

    @Test fun storageIsSealed() {
        val folder = context.noBackupFilesDir.resolve("test").apply { deleteRecursively() }
        SealedStorage(folder).save("pin", "a secret".toByteArray())
        assertArrayEquals("a secret".toByteArray(), SealedStorage(folder).load("pin"))
        assertNull(SealedStorage(folder).load("other"))
        assertFalse(folder.walk().filter { it.isFile }.any { "a secret" in it.readBytes().decodeToString() })
        SealedStorage(folder).run { remove("pin"); remove("never there") }
        assertNull(SealedStorage(folder).load("pin"))
        // A folder with something in it can't be deleted like a file.
        folder.resolve("stuck/inside").mkdirs()
        assertThrows(PlatformException::class.java) { SealedStorage(folder).remove("stuck") }
        folder.deleteRecursively()
    }

    /** Android and the engine have to mean the same by a pixel. */
    @Test fun aScreenIsLitInTheRightColours() {
        fun of(colour: Int) = createBitmap(10, 10).apply { eraseColor(colour) }.run { ByteArray(byteCount).also { copyPixelsToBuffer(ByteBuffer.wrap(it)) } }
        val orange = screenPictureOf(10u, 10u, of(Color.rgb(200, 100, 0)))
        val screen = ScreenPlace(1f, 0f, listOf(0f, 0f, 0f, 1f, 1f, 0f, 1f, 1f))
        val lit = createBitmap(10, 10).apply { copyPixelsFromBuffer(ByteBuffer.wrap(lightScreens(10u, 10u, of(Color.BLACK), listOf(screen), orange, listOf(null)))) }
        assertEquals(Color.rgb(188, 94, 0), lit.getPixel(5, 5))
    }

    /** The older list and the new one. */
    @Test fun bothListsOfScreensCanBeRead() {
        val old = DeviceArt.readShapes("""{"laptop-slim": {"x": 0.1, "y": 0.2, "w": 0.5, "h": 0.4}}""").getValue("laptop-slim")
        assertTrue(old.places.isEmpty() && old.screen.left == 0.1f && old.screen.width in 0.499f..0.501f)
        val rows = List(DeviceArt.FRAMES) { "[0.1, 0.2, 0.1, 0.6, 0.6, 0.2, 0.6, 0.5]" }
        val new = DeviceArt.readShapes("""{"laptop-duo": [{"ratio": 1.6, "corner": 0.1, "bar": "1.60-0.10", "points": $rows}, {"ratio": 1.6, "corner": 0.1, "bar": null, "points": $rows}]}""").getValue("laptop-duo")
        assertEquals(listOf("1.60-0.10", null), new.bars)
        assertTrue(new.places.size == DeviceArt.FRAMES && new.places.all { it.size == 2 && it[0].points.size == 8 })
        assertTrue(new.screen.left == 0.1f && new.screen.top == 0.2f && new.screen.right == 0.6f && new.screen.bottom == 0.6f)
    }

    /** The list that the app comes with. In the new form every screen has its place in each step, and every bar it names is there. */
    @Test fun everyShapeCanBeReadAndHasItsBars() {
        val files = context.assets.list("")!!.toSet()
        val shapes = DeviceArt.readShapes(context.assets.open("screens.json").bufferedReader().use { it.readText() })
        assertTrue(shapes.isNotEmpty())
        for ((name, shape) in shapes.filterValues { it.places.isNotEmpty() }) {
            assertEquals(name, DeviceArt.FRAMES, shape.places.size)
            for (screens in shape.places) {
                assertEquals(name, shape.bars.size, screens.size)
                for (screen in screens) assertTrue(name, screen.ratio > 0 && screen.points.size >= 8 && screen.points.size % 4 == 0 && screen.points.all { it in -0.1f..1.1f })
            }
            val every = listOf(Lit(null, HostSystem.MAC), Lit(null, HostSystem.LINUX), Lit(null, HostSystem.WINDOWS), Lit(null, HostSystem.WINDOWS, hasLightBar = false))
            for (bar in shape.bars.filterNotNull()) for (lit in every) assertTrue("$name: ${lit.bar(bar)}", lit.bar(bar) in files)
        }
    }

    /** Whatever is wrong with the list, the shadow is where it always was, and the app goes on. */
    @Test fun theShadowIsUnderEveryShape() {
        val floors = DeviceArt.readFloors(context.assets.open("floor.json").bufferedReader().use { it.readText() })
        assertEquals(DeviceLook.Kind.entries.flatMap { kind -> kind.shapes.keys.map { "${kind.id}-$it" } }.toSet(), floors.keys)
        val good = List(DeviceArt.FRAMES) { 0.9 }
        for (broken in listOf("", "[]", "nothing", """{"laptop-pro": $good""")) assertTrue(broken, DeviceArt.readFloors(broken).isEmpty())
        for (row in listOf("1", "null", "[]", "${good.drop(1)}", "${good + 0.9}", "${good.drop(1) + 1.2}", "${good.drop(1) + 0}", "${good.drop(1) + "null"}", "${good.drop(1) + "\"a\""}"))
            assertEquals(row, setOf("laptop-slim"), DeviceArt.readFloors("""{"laptop-pro": $row, "laptop-slim": $good}""").keys)
    }

    @Test fun aPickedFileIsReadOnceAndToItsEnd() {
        val file = context.cacheDir.resolve("Été 🏝️.bin").apply { writeBytes(ByteArray(100_000) { it.toByte() }) }
        val picked = Picked(context, Uri.fromFile(file)).prepare()!!
        assertEquals("Été 🏝️.bin", picked.name)
        assertEquals(100_000uL, picked.size)
        val read = generateSequence { picked.content.read(65_536u).takeIf { it.isNotEmpty() } }.fold(ByteArray(0)) { all, piece -> all + piece }
        assertArrayEquals(file.readBytes(), read)
        picked.content.finished()
        file.delete()
        assertNull(Picked(context, Uri.fromFile(file)).prepare())
    }

    @Test fun anyPictureBecomesASmallSquare() {
        fun file(width: Int, height: Int) = ByteArrayOutputStream().also { createBitmap(width, height).compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
        fun make(file: ByteArray) = ProfilePhoto.make(ImageDecoder.createSource(ByteBuffer.wrap(file)))
        for ((width, height) in listOf(900 to 300, 40 to 700, 1 to 1, 3000 to 4000)) {
            val photo = make(file(width, height))!!
            assertTrue("$width x $height", photo.size <= ProfilePhoto.LARGEST && photo[0] == 0xFF.toByte() && photo[1] == 0xD8.toByte())
            val picture = ProfilePhoto.read(photo)!!
            assertEquals(ProfilePhoto.SIDE to ProfilePhoto.SIDE, picture.width to picture.height)
            // See-through becomes white, not black.
            assertEquals(Color.WHITE, picture.getPixel(128, 128))
        }
        assertNull(make(file(1, 2000)))
        assertNull(make("nonsense".toByteArray()))
        // The server could send one that is small to send and huge to show.
        assertNull(ProfilePhoto.read(file(1025, 10)))
        assertNull(ProfilePhoto.read(ByteArray(0)))
    }

    @Test fun secretsStayOnThisDevice() {
        val clip = ClipData.newPlainText(null, "hunter2")
        assertTrue(ClipboardSync.mayBeSent(clip.description))
        clip.description.extras = PersistableBundle().apply { putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true) }
        assertFalse(ClipboardSync.mayBeSent(clip.description))
        // What came from the other computer doesn't go straight back.
        assertFalse(ClipboardSync.mayBeSent(ClipData.newPlainText("Tiptop Remote", "hello").description))
    }

    /** A pretend computer. Real devices on the same network see it too, for a second. Allow the network permission first on Android 17. */
    @Test fun aComputerOnTheNetworkIsFound() {
        assumeTrue(Finder.isAllowed(context))
        val service = NsdServiceInfo().apply { serviceName = "Test Mac"; serviceType = "_tiptop._tcp"; port = 47110; setAttribute("id", ID); setAttribute("look", "laptop-pro") }
        val manager = context.getSystemService(NsdManager::class.java)
        val registration = object : NsdManager.RegistrationListener {
            override fun onRegistrationFailed(info: NsdServiceInfo, error: Int) {}
            override fun onUnregistrationFailed(info: NsdServiceInfo, error: Int) {}
            override fun onServiceRegistered(info: NsdServiceInfo) {}
            override fun onServiceUnregistered(info: NsdServiceInfo) {}
        }
        manager.registerService(service, NsdManager.PROTOCOL_DNS_SD, registration)
        val seen = CountDownLatch(1)
        var found: Nearby? = null
        val finder = Finder(context) { all -> all.find { it.id == ID }?.let { found = it; seen.countDown() } }
        InstrumentationRegistry.getInstrumentation().runOnMainSync(finder::start)
        try { assertTrue("Android ${Build.VERSION.SDK_INT}", seen.await(20, TimeUnit.SECONDS)) }
        finally { InstrumentationRegistry.getInstrumentation().runOnMainSync(finder::stop); manager.unregisterService(registration) }
        val computer = found!!
        assertEquals("Test Mac", computer.name)
        assertEquals("laptop-pro", computer.look)
        assertEquals(47110, computer.port)
        assertTrue(computer.address.isNotEmpty())
    }

    private companion object { const val ID = "0123456789abcdef0123456789abcdef" }
}
