package com.biskremer.tiptop.ui

import android.app.ActivityManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Paint
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.util.lerp
import androidx.core.graphics.scale as scaled
import com.biskremer.tiptop.engine.BarPicture
import com.biskremer.tiptop.engine.HostSystem
import com.biskremer.tiptop.engine.ScreenPicture
import com.biskremer.tiptop.engine.ScreenPlace
import com.biskremer.tiptop.engine.barPictureOf
import com.biskremer.tiptop.engine.lightScreens
import com.biskremer.tiptop.engine.openScreenPicture
import com.biskremer.tiptop.engine.screenPictureOf
import java.io.IOException
import java.nio.ByteBuffer
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/** What is on a computer's screens: its own `wallpaper`, a JPEG, or ours when that is null, and the bar of its system over it. `hasLightBar`: on Windows it may be dark. */
data class Lit(val wallpaper: ByteArray?, val system: HostSystem, val hasLightBar: Boolean = true) {
    /** The bar that `fits` a screen, as its picture is called. */
    fun bar(fits: String) = "bar-${system.name.lowercase()}${if (system == HostSystem.WINDOWS && !hasLightBar) "-dark" else ""}-$fits.webp"
    // Two are the same when it is the very same file, which is quick to say.
    override fun equals(other: Any?) = other is Lit && other.wallpaper === wallpaper && other.system == system && other.hasLightBar == hasLightBar
    override fun hashCode() = System.identityHashCode(wallpaper) * 31 + system.hashCode() * 2 + hasLightBar.hashCode()
}

/** So many pictures at a time, away from the main thread. Each is copied a few times while its screens are lit. */
internal class Lamp(most: Int) {
    private val room = Semaphore(most)
    /** Who gives up keeps the room until the work is really over. */
    suspend fun <T> light(work: () -> T): T = room.withPermit { withContext(Dispatchers.IO) { work() } }
}

/** Null when the engine fails. It keeps the wallpaper, so the app would otherwise end at every start. */
internal inline fun <T> unlessItBreaks(work: () -> T): T? = try { work() } catch (cancelled: CancellationException) { throw cancelled } catch (_: Exception) { null }

/** Without the wallpaper when it can't be drawn with it, and null when even that fails. */
internal inline fun <W : Any, P : Any> litOrDark(wallpaper: W?, draw: (W?) -> P): P? {
    for (one in listOf(wallpaper, null).distinct()) unlessItBreaks { draw(one) }?.let { return it }
    return null
}

/** Null when there isn't enough memory for it. That is no Exception, and would end the app. */
internal inline fun <T> ifItFits(work: () -> T?): T? = try { work() } catch (_: OutOfMemoryError) { null }

/** The last few pictures. What was drawn with a file that isn't `here` any more goes too, and isn't taken when it only comes later. */
internal class LastFew<K, V>(private val most: Int, private val file: (K) -> ByteArray?) {
    private val all = object : LinkedHashMap<K, V>(16, 0.75f, true) { override fun removeEldestEntry(eldest: MutableMap.MutableEntry<K, V>?) = size > most }
    private var here = emptyList<ByteArray>()
    @Synchronized operator fun get(key: K): V? = all[key]
    @Synchronized operator fun set(key: K, value: V) { if (isHere(key)) all[key] = value }
    @Synchronized fun keep(files: Collection<ByteArray>) { here = files.toList(); all.keys.toList().filterNot(::isHere).forEach { all.remove(it) } }
    @Synchronized fun clear() = all.clear()
    private fun isHere(key: K) = file(key).let { mine -> mine == null || here.any { it === mine } }
}

/**
 * Loads the rendered pictures, which Gradle takes from the Mac app. With nothing `lit` the screens in them are dark.
 * The engine draws what is on the screens, never on the main thread. `hasRoom`: only for the demo, to be a phone with more or less memory.
 */
class DeviceArt(context: Context, hasRoom: Boolean? = null) {
    private data class Key(val look: DeviceLook, val lit: Lit?)

    private val assets = context.applicationContext.assets
    private val isSmall = hasRoom?.not() ?: context.getSystemService(ActivityManager::class.java).run { isLowRamDevice || ActivityManager.MemoryInfo().also(this::getMemoryInfo).totalMem < 3L shl 30 }
    /** Each has almost six megabytes, and up to five are on the home page at once. */
    private val stills = LastFew<Key, ImageBitmap>(if (isSmall) 3 else 6) { it.lit?.wallpaper }
    /** Apart, so that choosing a look doesn't push out the big ones. */
    private val thumbnails = LastFew<Key, ImageBitmap>(if (isSmall) 20 else 48) { it.lit?.wallpaper }
    /** For the rows of the home screen, each with less than a megabyte. */
    private val rows = LastFew<Key, ImageBitmap>(if (isSmall) 12 else 24) { it.lit?.wallpaper }
    private val outlines = LruCache<DeviceLook, ImageBitmap>(12)
    private val resting = Lamp(if (isSmall) 1 else 2)
    /** The small ones, of which twelve come at once. The big one of a new kind would wait for all of them. */
    private val listed = Lamp(if (isSmall) 1 else 2)
    private val turning = Lamp(2)
    /** By their file, or by the name of ours. */
    private val wallpapers = LastFew<Any, ScreenPicture>(if (isSmall) 1 else 3) { it as? ByteArray }
    private fun opened(file: ByteArray?) = (file ?: OURS).let { key ->
        wallpapers[key] ?: (if (file != null) unlessItBreaks { openScreenPicture(file) } else read(OURS, ::screenPictureOf))?.also { wallpapers[key] = it }
    }
    private val bars = object : LruCache<String, BarPicture>(4) { override fun create(key: String) = read(key, ::barPictureOf) }

    private val shapes by lazy { readShapes(assets.open("screens.json").bufferedReader().use { it.readText() }) }
    /** Where the main screen is in the last frame, as fractions of the picture. Computers without a screen use their middle. */
    fun screen(look: DeviceLook) = shapes[look.hint]?.screen ?: Rect(0.35f, 0.35f, 0.65f, 0.65f)
    /** The pictures have black screens, for what the computers really show. Reading this the first time takes a moment. */
    val hasScreens by lazy { shapes.values.any { it.places.isNotEmpty() } }

    /** Where the computer itself is in its picture, as fractions of it. The rest is air. `foot`: the middle of its lower edge once it faces you. */
    class Edges(val rest: Rect, val foot: Offset)
    private val edges by lazy { readEdges(assets.open("edges.txt").bufferedReader().use { it.readText() }) }
    fun edges(look: DeviceLook) = edges[look.id] ?: Edges(Rect(0.12f, 0.16f, 0.86f, 0.88f), Offset(0.49f, 0.88f))

    private val floors by lazy { try { readFloors(assets.open("floor.json").bufferedReader().use { it.readText() }) } catch (_: IOException) { emptyMap() } }
    /** The computer's lower edge at this step of the turn, as a fraction of the picture's height. Null when the list doesn't say. */
    fun floor(look: DeviceLook, step: Int) = floors[look.hint]?.get(step)
    /** Where the middle of the shadow is then. */
    fun shadow(look: DeviceLook, step: Int) = shadowUnder(floor(look, step))

    /** Only these files are left. Nothing stays that was drawn with another one. */
    fun keep(files: Collection<ByteArray>) { stills.keep(files); thumbnails.keep(files); rows.keep(files); wallpapers.keep(files) }

    fun ready(look: DeviceLook, lit: Lit?): ImageBitmap? = stills[Key(look, lit)]
    suspend fun still(look: DeviceLook, lit: Lit?) = ready(look, lit) ?: resting.light { load("${look.id}-00", look, 0, lit) { stills[Key(look, lit)] = it } }
    suspend fun thumbnail(look: DeviceLook, lit: Lit?) = thumbnails[Key(look, lit)] ?: listed.light { load("s-${look.id}", look, 0, lit) { thumbnails[Key(look, lit)] = it } }
    fun readyRow(look: DeviceLook, lit: Lit?): ImageBitmap? = rows[Key(look, lit)]
    /** As sharp as the largest row needs it. */
    suspend fun row(look: DeviceLook, lit: Lit?) = readyRow(look, lit) ?: listed.light { readyRow(look, lit) ?: load("${look.id}-00", look, 0, lit, ROW) { rows[Key(look, lit)] = it } }
    /** For the moment until the big one is there. */
    fun small(look: DeviceLook, lit: Lit?) = thumbnails[Key(look, lit)] ?: outline(look)
    /** The same view, but small, and with nothing on its screens. A few kilobytes, so it is there right away. In the usual memory, so that one can look into it. */
    fun outline(look: DeviceLook) = outlines[look] ?: decode("s-${look.id}.webp") { inPreferredConfig = Bitmap.Config.ARGB_8888 }?.asImageBitmap()?.also { outlines.put(look, it) }

    /** The steps that are drawn on this phone. All together have about 35 megabytes, or 20 where there is less room. */
    val turn = turn(isSmall)
    /** One step of the computer turning to face you. Large, so only the computer in front has them. */
    suspend fun step(look: DeviceLook, lit: Lit?, step: Int) = turning.light { load("%s-%02d".format(java.util.Locale.ROOT, look.id, step), look, step, lit) }

    /** Dark when there isn't enough memory for its screens. That one isn't kept, so the next time may do better. */
    private fun load(name: String, look: DeviceLook, step: Int, lit: Lit?, most: Int? = null, keep: (ImageBitmap) -> Unit = {}): ImageBitmap? {
        ifItFits { light(name, look, step, lit, most) }?.let { keep(it); return it }
        wallpapers.clear()
        return ifItFits { asItIs(name, most) }
    }

    /** Straight to the graphics memory. `most`: at least this wide is enough. */
    private fun asItIs(name: String, most: Int?) = decode("$name.webp") { inPreferredConfig = Bitmap.Config.HARDWARE; if (most != null) inSampleSize = 2 }?.asImageBitmap()

    private fun light(name: String, look: DeviceLook, step: Int, lit: Lit?, most: Int?): ImageBitmap? {
        val shape = shapes[look.hint]
        val places = shape?.places?.getOrNull(step).orEmpty()
        if (shape == null || places.isEmpty()) return asItIs(name, most)
        // A quarter of the points is quicker to light, and still more than a row has.
        val picture = decode("$name.webp") { inPreferredConfig = Bitmap.Config.ARGB_8888; inMutable = true; if (most != null) inSampleSize = 2 } ?: return null
        val wallpaper = lit?.let { opened(it.wallpaper) }
        val over = if (lit == null) emptyList() else shape.bars.map { fits -> fits?.let { bars[lit.bar(it)] } }
        val pixels = litOrDark(wallpaper) { lightScreens(picture.width.toUInt(), picture.height.toUInt(), picture.bytes(), places, it, over) }
        if (pixels != null) picture.copyPixelsFromBuffer(ByteBuffer.wrap(pixels))
        val drawn = if (most != null && picture.width > most) picture.scaled(most, most * picture.height / picture.width).also { picture.recycle() } else picture
        return (drawn.copy(Bitmap.Config.HARDWARE, false)?.also { drawn.recycle() } ?: drawn).asImageBitmap()
    }

    /** For the engine: with the colours as they are, not dimmed by the opacity. */
    private fun <T> read(name: String, make: (UInt, UInt, ByteArray) -> T?): T? =
        decode(name) { inPreferredConfig = Bitmap.Config.ARGB_8888; inPremultiplied = false }?.let { unlessItBreaks { make(it.width.toUInt(), it.height.toUInt(), it.bytes()) } }

    private fun decode(name: String, options: BitmapFactory.Options.() -> Unit): Bitmap? = try {
        assets.open(name).use { BitmapFactory.decodeStream(it, null, BitmapFactory.Options().apply(options)) }
    } catch (_: IOException) { null }

    /** Red, green, blue and opacity for each pixel. */
    private fun Bitmap.bytes() = ByteArray(byteCount).also { copyPixelsToBuffer(ByteBuffer.wrap(it)) }

    /** `places`: all screens in each frame, or empty when the pictures have something on them already. `bars`: which one fits each screen, or null where none belongs, as above a keyboard. */
    class Shape(val screen: Rect, val places: List<List<ScreenPlace>>, val bars: List<String?>)

    companion object {
        const val FRAMES = 16
        private const val ROW = 480
        /** Every step after the still picture, or every second one, and always the last. */
        fun turn(isSmall: Boolean) = (1 until FRAMES step if (isSmall) 2 else 1).toList()
        /** For a Mac whose own isn't here. Windows and Linux have none like it. */
        private const val OURS = "wall-mac.webp"

        /** For each shape a list of screens, the main one first, each with a row of points for every frame. The older pictures only have the box around their screen. */
        fun readShapes(text: String): Map<String, Shape> {
            val all = JSONObject(text)
            return all.keys().asSequence().associateWith { key -> all.optJSONArray(key)?.let(::withScreens) ?: withoutScreens(all.getJSONObject(key)) }
        }

        private fun withoutScreens(box: JSONObject): Shape {
            fun part(name: String) = box.getDouble(name).toFloat()
            return Shape(Rect(Offset(part("x"), part("y")), Size(part("w"), part("h"))), emptyList(), emptyList())
        }

        private fun withScreens(list: JSONArray): Shape {
            val screens = List(list.length(), list::getJSONObject)
            val places = List(FRAMES) { frame ->
                screens.map { screen ->
                    val row = screen.getJSONArray("points").getJSONArray(frame)
                    ScreenPlace(screen.getDouble("ratio").toFloat(), screen.getDouble("corner").toFloat(), List(row.length()) { row.getDouble(it).toFloat() })
                }
            }
            val (across, down) = places.last().first().points.chunked(2).let { points -> points.map { it[0] } to points.map { it[1] } }
            return Shape(Rect(across.min(), down.min(), across.max(), down.max()), places, screens.map { if (it.isNull("bar")) null else it.getString("bar") })
        }

        /**
         * The lower edge of each shape at every step of its turn, as fractions of the picture's height and the same for all finishes:
         * `{"laptop-pro": [16 numbers], ...}`. What can't be read is left out.
         */
        fun readFloors(text: String): Map<String, List<Float>> {
            val all = try { JSONObject(text) } catch (_: JSONException) { return emptyMap() }
            return buildMap {
                for (key in all.keys()) {
                    val row = all.optJSONArray(key) ?: continue
                    val edges = List(row.length()) { row.optDouble(it).toFloat() }
                    if (edges.size == FRAMES && edges.all { it > 0 && it <= 1 }) put(key, edges)
                }
            }
        }

        /** A little under the lower edge of the computer. Without one, where most of them stand. */
        fun shadowUnder(edge: Float?) = if (edge == null) 0.895f else edge + 0.02f

        /** What `design/devices/edges.py` measured in the pictures. */
        fun readEdges(text: String) = text.trim().lines().associate { line ->
            val parts = line.split(" ")
            val (left, top, right, bottom) = parts.subList(1, 5).map(String::toFloat)
            parts[0] to Edges(Rect(left, top, right, bottom), Offset(parts[5].toFloat(), parts[6].toFloat()))
        }
    }
}

/** The light a tap leaves on a computer. `at` in fractions of the picture's width, `far` from 0, just touched, to 1, gone. */
class Ring(val at: Offset, val far: () -> Float)

/** Half as wide as the shadow, for a picture that is 1 wide, and how flat it lies. */
internal const val SHADOW_WIDE = 0.47f
internal const val SHADOW_FLAT = 0.32f

/** The pictures on their soft shadow. Five wide and four high; anything below that is only for the shadow. `shadow`: see [DeviceArt.shadow]. `below`: what `image` fades in over, `far` from 0 to 1.
 * `edges`: where the computer is in its picture. So small as in a row, its shadow lies closer to the feet: `near` goes from 0, on the stage, to 1. */
@Composable
fun DevicePicture(image: ImageBitmap?, shadow: Float, modifier: Modifier = Modifier, ring: Ring? = null, below: ImageBitmap? = null, edges: Rect? = null, near: () -> Float = { 1f }, far: () -> Float = { 1f }) {
    val dark = Theme.colors.shadow
    Canvas(modifier) {
        // No shadow without a computer.
        if (image == null) return@Canvas
        val size = Size(size.width, size.width * 0.8f)
        // Faded and wide, under where the computer stands.
        val close = if (edges == null) 0f else near()
        val device = edges ?: Rect(0f, 0f, 1f, 1f)
        val center = Offset(size.width * lerp(0.5f, device.center.x, close), size.height * lerp(shadow, shadow - 0.02f + device.width * 0.019f, close))
        val radius = size.width * lerp(SHADOW_WIDE, device.width * 0.6f, close)
        scale(1f, lerp(SHADOW_FLAT, 0.24f, close), center) {
            drawCircle(Brush.radialGradient(0f to dark, 0.35f to dark.copy(alpha = dark.alpha * 0.78f), 0.7f to dark.copy(alpha = dark.alpha * 0.22f), 1f to dark.copy(alpha = 0f), center = center, radius = radius), radius, center)
        }
        fun draw(image: ImageBitmap, alpha: Float = 1f) = drawImage(image, IntOffset.Zero, IntSize(image.width, image.height), IntOffset.Zero, IntSize(size.width.toInt(), size.height.toInt()), alpha, filterQuality = FilterQuality.High)
        fun picture() { if (below != null) draw(below); draw(image, if (below == null) 1f else far()) }
        val gone = ring?.far?.invoke() ?: 1f
        if (ring == null || gone >= 1f) return@Canvas picture()
        // In a layer of its own, so that the light stays on the computer.
        drawIntoCanvas { it.saveLayer(Rect(Offset.Zero, size), Paint()) }
        picture()
        val wide = size.width * 0.14f * lerp(0.4f, 1f, gone)
        val light = Color(1f, 0.93f, 0.86f, 0.42f * (1 - gone) * (1 - gone))
        val none = light.copy(alpha = 0f)
        val at = ring.at * size.width
        drawCircle(Brush.radialGradient(0.55f to none, 0.86f to light, 1f to none, center = at, radius = wide), wide, at, blendMode = BlendMode.SrcAtop)
        drawIntoCanvas { it.restore() }
    }
}

/** Never nothing while the big picture is on its way. `id`: of the computer, because another one with the same look has something else on its screen. `isSmall`: as large as a row needs it. */
@Composable
fun stillOf(art: DeviceArt, look: DeviceLook, lit: Lit?, id: String = "", isSmall: Boolean = false): Still<ImageBitmap> {
    // Only at first. Another look for the same computer shows at once.
    val isNew = remember(id) { booleanArrayOf(true) }
    val still = remember(id, look) { Still(art.ready(look, lit) ?: art.readyRow(look, lit), lit, waits = isNew[0] && art.hasScreens) { art.small(look, it) }.also { isNew[0] = false } }
    LaunchedEffect(still, lit, isSmall) { still.show(lit) { if (isSmall) art.row(look, lit) else art.still(look, lit) } }
    return still
}

/**
 * Begins with the big picture if it is there already, or else the small one, and keeps that when the big one never comes.
 * It never stays with a wallpaper that isn't the right one any more.
 * `waits`: the small one has nothing on its screen, so it only comes when the big one takes longer than a moment, which then fades in.
 */
@Stable
class Still<T : Any>(ready: T?, private var lit: Lit?, waits: Boolean = false, private val small: (Lit?) -> T?) {
    var now by mutableStateOf(ready ?: if (waits) null else small(lit)); private set
    private var isDark = false
    /** What was there before, while `now` fades in over it. */
    var before by mutableStateOf<T?>(null); private set
    private val fade = Animatable(1f)
    /** From 0, only `before`, to 1, only `now`. */
    val far get() = fade.value

    /** The same computer in the same look. When something else is on its screen, that fades in together with the bar of its system. */
    suspend fun show(lit: Lit?, big: suspend () -> T?) = coroutineScope {
        val coming = async { big() }
        if (now == null) withTimeoutOrNull(MOMENT) { coming.await() }
        if (now == null && !coming.isCompleted) { now = small(lit); isDark = true }
        val next = coming.await()
        if (next != null) {
            if (next !== now) {
                if ((isDark || lit != this@Still.lit) && now != null) { fade.snapTo(0f); before = now }
                now = next
            }
            isDark = false
            this@Still.lit = lit
        } else if (now == null || lit != this@Still.lit) { now = small(lit); before = null; isDark = true; this@Still.lit = lit }
        // Also what another change cut off half way.
        if (fade.value < 1f) fade.animateTo(1f, tween(600))
        before = null
    }

    private companion object { const val MOMENT = 400L }
}

/**
 * Plays the computer turning to face you, and back. `steps`: the ones that this phone draws, up to the last. They are drawn while
 * the computer in front stands still. The turn goes by the clock: it shows what is there by then and leaves out the rest.
 */
@Stable
class TurnPlayer(private val scope: CoroutineScope, steps: List<Int> = DeviceArt.turn(isSmall = false), private val load: suspend (DeviceLook, Lit?, Int) -> ImageBitmap?) {
    private val order = evenly(steps)
    private val frames = mutableStateMapOf<Int, ImageBitmap>()
    /** Being drawn. Whoever needs the step next takes it from here, because drawing doesn't stop half way. */
    private val coming = mutableMapOf<Int, Deferred<ImageBitmap?>>()
    /** Of the computer. Another one with the same look stays as it is. */
    private var id by mutableStateOf("")
    private var look by mutableStateOf<DeviceLook?>(null)
    private var lit: Lit? = null
    private var frame by mutableIntStateOf(0)
    private var preparing: Job? = null
    private var playing: Job? = null

    /** Null while the still picture is the right one. */
    fun image(id: String, look: DeviceLook): ImageBitmap? = if (id == this.id && look == this.look && frame > 0) frames[frame] else null
    /** Which picture of the turn it is at. 0: at rest. */
    fun step(id: String, look: DeviceLook): Int = if (id == this.id && look == this.look) frame else 0
    /** From 0, at rest, to 1, facing you. */
    fun turned(id: String, look: DeviceLook): Float = step(id, look) / LAST.toFloat()

    /** Has the turn at hand before somebody taps. */
    fun prepare(id: String, look: DeviceLook, lit: Lit? = null) {
        if (frame > 0 || preparing?.isActive == true && isFor(id, look, lit)) return
        take(id, look, lit)
        preparing = scope.launch { fetch(order) }
    }

    fun face(id: String, look: DeviceLook, lit: Lit? = null, still: Boolean) {
        preparing?.cancel()
        playing?.cancel()
        take(id, look, lit)
        playing = scope.launch {
            if (still) { fetch(listOf(LAST)); if (LAST in frames) frame = LAST; return@launch }
            val (from, begun) = frame to System.nanoTime()
            fun due() = minOf(LAST.toLong(), from + 1 + since(begun) / PACE).toInt()
            val rest = launch { fetch(order) { it < LAST && it <= due() } }
            while (true) {
                val (due, isAll) = due() to !rest.isActive
                (due downTo frame + 1).firstOrNull { it in frames }?.let { frame = it }
                if (frame == LAST || due == LAST && isAll) break
                delay(PACE - since(begun) % PACE)
            }
            rest.cancel()
        }
    }
    suspend fun finished() { preparing?.join(); playing?.join() }
    fun goBack() {
        playing?.cancel()
        if (frame == 0) return
        playing = scope.launch {
            val (from, begun) = frame to System.nanoTime()
            while (frame > 0) {
                delay(PACE - since(begun) % PACE)
                val due = maxOf(0L, from - since(begun) / PACE).toInt()
                if (due == 0) frame = 0 else (due until frame).firstOrNull { it in frames }?.let { frame = it }
            }
        }
    }

    /** This one stands in front now. Another one that is still turning back ends that first. */
    fun keepOnly(id: String, look: DeviceLook, lit: Lit?) { if (frame == 0 && !isFor(id, look, lit)) forget() }
    /** Nothing stays, and the turn is at its beginning. */
    fun forget() { preparing?.cancel(); playing?.cancel(); drop(); frames.clear(); frame = 0; id = ""; look = null; lit = null }
    /** Memory is short, or the app is out of sight: only what the screen shows stays, and where the turn ends. At rest nothing does, and [prepare] draws it again. */
    fun letGo() {
        preparing?.cancel()
        val isTurned = frame > 0 || playing?.isActive == true
        if (!isTurned) drop()
        frames.keys.toList().forEach { if (!isTurned || it != frame && it != LAST) frames.remove(it) }
    }

    private fun since(begun: Long) = (System.nanoTime() - begun) / 1_000_000
    private fun isFor(id: String, look: DeviceLook, lit: Lit?) = id == this.id && look == this.look && lit == this.lit
    private fun take(id: String, look: DeviceLook, lit: Lit?) {
        if (isFor(id, look, lit)) return
        forget()
        this.id = id; this.look = look; this.lit = lit
    }

    /** Two at a time. All at once, the first would be there no sooner than the last. */
    private suspend fun fetch(steps: List<Int>, isOver: (Int) -> Boolean = { false }) = coroutineScope {
        val left = steps.iterator()
        repeat(2) { launch { for (step in left) if (step !in frames && !isOver(step)) draw(step)?.let { frames[step] = it } } }
    }

    private suspend fun draw(step: Int): ImageBitmap? {
        val (look, lit) = (look ?: return null) to lit
        return coming.getOrPut(step) { scope.async { load(look, lit, step) } }.await().also { coming.remove(step) }
    }
    private fun drop() { coming.values.forEach { it.cancel() }; coming.clear() }

    private companion object { const val LAST = DeviceArt.FRAMES - 1; const val PACE = 34L }
}

/** The last one first, and then always the middle of a gap. However many are there, they are spread evenly. */
internal fun evenly(steps: List<Int>): List<Int> {
    val order = mutableListOf(steps.last())
    val gaps = ArrayDeque(listOf(0 until steps.lastIndex))
    while (gaps.isNotEmpty()) {
        val gap = gaps.removeFirst()
        if (gap.isEmpty()) continue
        val middle = (gap.first + gap.last) / 2
        order += steps[middle]
        gaps += gap.first until middle
        gaps += middle + 1..gap.last
    }
    return order
}
