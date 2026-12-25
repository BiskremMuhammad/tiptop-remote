package com.biskremer.tiptop.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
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

    /** Where the computer itself is in its picture, as fractions of it. The rest is air. `foot`: the middle of its lower edge once it faces you. */
    class Edges(val rest: Rect, val foot: Offset)
    private val edges by lazy { readEdges(assets.open("edges.txt").bufferedReader().use { it.readText() }) }
    fun edges(look: DeviceLook) = edges[look.id] ?: Edges(Rect(0.12f, 0.16f, 0.86f, 0.88f), Offset(0.49f, 0.88f))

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
    val picture = remember(look) { Loading(art.ready(look), { art.small(look) }) { art.still(look) } }
    LaunchedEffect(picture) { picture.load() }
    return picture.now
}

/** Begins with the big picture if it is there already, or else the small one, and keeps that when the big one never comes. */
class Loading<T : Any>(ready: T?, small: () -> T?, private val big: suspend () -> T?) {
    var now by mutableStateOf(ready ?: small()); private set
    suspend fun load() { big()?.let { now = it } }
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
