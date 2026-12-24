package com.biskremer.tiptop.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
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
import java.io.IOException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

/** Loads the rendered pictures, which Gradle takes from the Mac app. */
class DeviceArt(context: Context) {
    private val assets = context.applicationContext.assets
    private val stills = LruCache<String, ImageBitmap>(12)
    /** Apart, so that choosing a look doesn't push out the big ones. */
    private val thumbnails = LruCache<String, ImageBitmap>(48)

    /** Where the screen is in the last frame, as fractions of the picture. Computers without a screen use their middle. */
    private val screens: Map<String, Rect> by lazy {
        val all = JSONObject(assets.open("screens.json").bufferedReader().use { it.readText() })
        all.keys().asSequence().associateWith { key ->
            val box = all.getJSONObject(key)
            fun part(name: String) = box.getDouble(name).toFloat()
            Rect(Offset(part("x"), part("y")), Size(part("w"), part("h")))
        }
    }
    fun screen(look: DeviceLook) = screens[look.hint] ?: Rect(0.35f, 0.35f, 0.65f, 0.65f)

    /** Where the computer itself is in its picture, as fractions of it. The rest is air. `foot`: the middle of its lower edge once it faces you. The finish changes neither. */
    class Edges(val rest: Rect, val foot: Offset)
    fun edges(look: DeviceLook) = edges[look.hint] ?: Edges(Rect(0.12f, 0.16f, 0.86f, 0.88f), Offset(0.49f, 0.88f))

    fun ready(look: DeviceLook): ImageBitmap? = stills["${look.id}-00"]
    suspend fun still(look: DeviceLook) = ready(look) ?: withContext(Dispatchers.IO) { load("${look.id}-00") }?.also { stills.put("${look.id}-00", it) }
    /** The same view, but small. A few kilobytes, so it is there right away. In the usual memory, so that one can look into it. */
    fun small(look: DeviceLook) = thumbnails[look.id] ?: load("s-${look.id}", Bitmap.Config.ARGB_8888)?.also { thumbnails.put(look.id, it) }
    suspend fun thumbnail(look: DeviceLook) = thumbnails[look.id] ?: withContext(Dispatchers.IO) { small(look) }

    /** One step of the computer turning to face you. Large, so nobody keeps them all longer than needed. */
    suspend fun step(look: DeviceLook, step: Int) = withContext(Dispatchers.IO) { load("%s-%02d".format(java.util.Locale.ROOT, look.id, step)) }

    /** Usually straight to the graphics memory. */
    private fun load(name: String, kind: Bitmap.Config = Bitmap.Config.HARDWARE): ImageBitmap? = try {
        val options = BitmapFactory.Options().apply { inPreferredConfig = kind }
        assets.open("$name.webp").use { BitmapFactory.decodeStream(it, null, options) }?.asImageBitmap()
    } catch (_: IOException) { null }

    companion object {
        const val FRAMES = 16
        private val edges = mapOf(
            "desktop-duo" to Edges(Rect(0.121f, 0.184f, 0.843f, 0.849f), Offset(0.546f, 0.931f)),
            "desktop-frame" to Edges(Rect(0.170f, 0.144f, 0.797f, 0.856f), Offset(0.500f, 0.948f)),
            "desktop-round" to Edges(Rect(0.164f, 0.178f, 0.800f, 0.879f), Offset(0.500f, 0.949f)),
            "desktop-studio" to Edges(Rect(0.142f, 0.176f, 0.819f, 0.863f), Offset(0.500f, 0.910f)),
            "desktop-wide" to Edges(Rect(0.119f, 0.253f, 0.838f, 0.771f), Offset(0.500f, 0.801f)),
            "laptop-classic" to Edges(Rect(0.114f, 0.166f, 0.857f, 0.884f), Offset(0.500f, 0.876f)),
            "laptop-fold" to Edges(Rect(0.123f, 0.194f, 0.841f, 0.881f), Offset(0.500f, 0.856f)),
            "laptop-power" to Edges(Rect(0.110f, 0.162f, 0.865f, 0.872f), Offset(0.500f, 0.842f)),
            "laptop-pro" to Edges(Rect(0.107f, 0.150f, 0.867f, 0.884f), Offset(0.500f, 0.881f)),
            "laptop-slim" to Edges(Rect(0.122f, 0.192f, 0.841f, 0.863f), Offset(0.500f, 0.853f)),
            "tower-classic" to Edges(Rect(0.293f, 0.163f, 0.733f, 0.912f), Offset(0.500f, 0.884f)),
            "tower-cube" to Edges(Rect(0.239f, 0.211f, 0.773f, 0.866f), Offset(0.500f, 0.828f)),
            "tower-glass" to Edges(Rect(0.287f, 0.161f, 0.746f, 0.910f), Offset(0.499f, 0.878f)),
            "tower-mini" to Edges(Rect(0.164f, 0.351f, 0.856f, 0.730f), Offset(0.500f, 0.657f)),
            "tower-slim" to Edges(Rect(0.342f, 0.161f, 0.684f, 0.895f), Offset(0.500f, 0.873f)),
        )
    }
}

/** The light a tap leaves on a computer. `at` in fractions of the picture's width, `far` from 0, just touched, to 1, gone. */
class Ring(val at: Offset, val far: () -> Float)

/** The pictures on their soft shadow. Five wide and four high; anything below that is only for the shadow. */
@Composable
fun DevicePicture(image: ImageBitmap?, modifier: Modifier = Modifier, ring: Ring? = null) {
    val shadow = Theme.colors.shadow
    Canvas(modifier) {
        // No shadow without a computer.
        if (image == null) return@Canvas
        val size = Size(size.width, size.width * 0.8f)
        // Faded and wide, under where the computer stands.
        val center = Offset(size.width / 2, size.height * 0.895f)
        val radius = size.width * 0.47f
        scale(1f, 0.32f, center) {
            drawCircle(Brush.radialGradient(0f to shadow, 0.35f to shadow.copy(alpha = shadow.alpha * 0.78f), 0.7f to shadow.copy(alpha = shadow.alpha * 0.22f), 1f to shadow.copy(alpha = 0f), center = center, radius = radius), radius, center)
        }
        fun picture() = drawImage(image, IntOffset.Zero, IntSize(image.width, image.height), IntOffset.Zero, IntSize(size.width.toInt(), size.height.toInt()), filterQuality = FilterQuality.High)
        val far = ring?.far?.invoke() ?: 1f
        if (ring == null || far >= 1f) return@Canvas picture()
        // In a layer of its own, so that the light stays on the computer.
        drawIntoCanvas { it.saveLayer(Rect(Offset.Zero, size), Paint()) }
        picture()
        val wide = size.width * 0.14f * lerp(0.4f, 1f, far)
        val light = Color(1f, 0.93f, 0.86f, 0.42f * (1 - far) * (1 - far))
        val none = light.copy(alpha = 0f)
        val at = ring.at * size.width
        drawCircle(Brush.radialGradient(0.55f to none, 0.86f to light, 1f to none, center = at, radius = wide), wide, at, blendMode = BlendMode.SrcAtop)
        drawIntoCanvas { it.restore() }
    }
}

/** Never nothing while the big picture is on its way. */
@Composable
fun stillOf(art: DeviceArt, look: DeviceLook): ImageBitmap? {
    val first = remember(look) { art.ready(look) ?: art.small(look) }
    return produceState(first, look) { smallFirst(first, { art.still(look) }) { value = it } }.value
}

/** Shows the small picture until the big one is there, and keeps it when the big one never comes. */
suspend fun <T : Any> smallFirst(small: T?, big: suspend () -> T?, show: (T) -> Unit) {
    small?.let(show)
    big()?.let(show)
}

/** Plays the computer turning to face you, and back. It doesn't wait for the whole turn to be loaded. */
@Stable
class TurnPlayer(private val scope: CoroutineScope, private val load: suspend (DeviceLook, Int) -> ImageBitmap?) {
    private val frames = mutableStateMapOf<Int, ImageBitmap>()
    private var look by mutableStateOf<DeviceLook?>(null)
    private var frame by mutableIntStateOf(0)
    private var playing: Job? = null

    /** Null while the still picture is the right one. */
    fun image(look: DeviceLook): ImageBitmap? = if (look == this.look && frame > 0) frames[frame] else null
    /** From 0, at rest, to 1, facing you. */
    fun turned(look: DeviceLook): Float = if (look == this.look) frame / LAST.toFloat() else 0f

    /** Has the first steps at hand, so that the turn begins at once. The rest is too large to keep. */
    fun prepare(look: DeviceLook) {
        if (playing?.isActive == true || frame > 0) return
        take(look)
        playing = scope.launch { fetch(1..FIRST) }
    }

    fun face(look: DeviceLook, still: Boolean) {
        playing?.cancel()
        take(look)
        playing = scope.launch {
            if (still) { fetch(LAST..LAST); if (LAST in frames) frame = LAST; return@launch }
            val there = List(LAST + 1) { CompletableDeferred<Unit>() }
            launch { fetch(1..LAST) { there[it].complete(Unit) } }
            for (step in frame + 1..LAST) { there[step].await(); if (step in frames) { frame = step; delay(34) } }
        }
    }
    suspend fun finished() { playing?.join() }
    fun goBack() {
        playing?.cancel()
        playing = scope.launch {
            for (step in frame - 1 downTo 0) { delay(34); if (step == 0 || step in frames) frame = step }
            frames.keys.toList().forEach { if (it > FIRST) frames.remove(it) }
        }
    }

    private fun take(look: DeviceLook) { if (look != this.look) { frames.clear(); frame = 0; this.look = look } }

    /** In order and a few at a time. All at once, the first would be there no sooner than the last. */
    private suspend fun fetch(steps: IntRange, done: (Int) -> Unit = {}) = coroutineScope {
        val left = steps.iterator()
        repeat(4) { launch { while (left.hasNext()) { val step = left.nextInt(); if (step !in frames) look?.let { load(it, step) }?.let { frames[step] = it }; done(step) } } }
    }

    private companion object { const val FIRST = 3; const val LAST = DeviceArt.FRAMES - 1 }
}
