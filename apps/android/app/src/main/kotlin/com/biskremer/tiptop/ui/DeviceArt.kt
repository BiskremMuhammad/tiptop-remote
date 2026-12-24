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
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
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
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

/** Loads the rendered pictures, which Gradle takes from the Mac app. */
class DeviceArt(context: Context) {
    private val assets = context.applicationContext.assets
    private val stills = LruCache<String, ImageBitmap>(12)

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

    /** Where the computer itself is in its still picture, as fractions of it. The rest is air. The finish doesn't change it. */
    fun edges(look: DeviceLook) = edges[look.hint] ?: Rect(0.12f, 0.16f, 0.86f, 0.88f)

    /** Small, only to tell the computer from the air around it. */
    suspend fun outline(look: DeviceLook): Bitmap? = withContext(Dispatchers.IO) {
        try {
            assets.open("${look.id}-00.webp").use { BitmapFactory.decodeStream(it, null, BitmapFactory.Options().apply { inSampleSize = 4 }) }
        } catch (_: IOException) { null }
    }

    fun ready(look: DeviceLook): ImageBitmap? = stills["${look.id}-00"]
    suspend fun still(look: DeviceLook) = cached("${look.id}-00")
    suspend fun thumbnail(look: DeviceLook) = cached("s-${look.id}")
    private suspend fun cached(name: String): ImageBitmap? = stills[name] ?: withContext(Dispatchers.IO) { load(name) }?.also { stills.put(name, it) }

    /** The computer turning to face you. Large, so nobody keeps it longer than needed. */
    suspend fun turn(look: DeviceLook): List<ImageBitmap> = coroutineScope { (0 until FRAMES).map { async(Dispatchers.IO) { load("%s-%02d".format(java.util.Locale.ROOT, look.id, it)) } }.awaitAll().filterNotNull() }

    private fun load(name: String): ImageBitmap? = try {
        // Straight to the graphics memory.
        val options = BitmapFactory.Options().apply { inPreferredConfig = Bitmap.Config.HARDWARE }
        assets.open("$name.webp").use { BitmapFactory.decodeStream(it, null, options) }?.asImageBitmap()
    } catch (_: IOException) { null }

    companion object {
        const val FRAMES = 16
        private val edges = mapOf(
            "desktop-duo" to Rect(0.121f, 0.184f, 0.843f, 0.849f), "desktop-frame" to Rect(0.170f, 0.144f, 0.797f, 0.856f), "desktop-round" to Rect(0.164f, 0.178f, 0.800f, 0.879f),
            "desktop-studio" to Rect(0.142f, 0.176f, 0.819f, 0.863f), "desktop-wide" to Rect(0.119f, 0.253f, 0.838f, 0.771f),
            "laptop-classic" to Rect(0.114f, 0.166f, 0.857f, 0.884f), "laptop-fold" to Rect(0.123f, 0.194f, 0.841f, 0.881f), "laptop-power" to Rect(0.110f, 0.162f, 0.865f, 0.872f),
            "laptop-pro" to Rect(0.107f, 0.150f, 0.867f, 0.884f), "laptop-slim" to Rect(0.122f, 0.192f, 0.841f, 0.863f),
            "tower-classic" to Rect(0.293f, 0.163f, 0.733f, 0.912f), "tower-cube" to Rect(0.239f, 0.211f, 0.773f, 0.866f), "tower-glass" to Rect(0.287f, 0.161f, 0.746f, 0.910f),
            "tower-mini" to Rect(0.164f, 0.351f, 0.856f, 0.730f), "tower-slim" to Rect(0.342f, 0.161f, 0.684f, 0.895f),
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
        val size = Size(size.width, size.width * 0.8f)
        // Faded and wide, under where the computer stands.
        val center = Offset(size.width / 2, size.height * 0.895f)
        val radius = size.width * 0.47f
        scale(1f, 0.32f, center) {
            drawCircle(Brush.radialGradient(0f to shadow, 0.35f to shadow.copy(alpha = shadow.alpha * 0.78f), 0.7f to shadow.copy(alpha = shadow.alpha * 0.22f), 1f to shadow.copy(alpha = 0f), center = center, radius = radius), radius, center)
        }
        if (image == null) return@Canvas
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

@Composable
fun stillOf(art: DeviceArt, look: DeviceLook): ImageBitmap? = produceState(art.ready(look), look) { value = art.still(look) }.value

/** Plays the computer turning to face you, and back. */
@Stable
class TurnPlayer(private val art: DeviceArt, private val scope: CoroutineScope) {
    private var frames by mutableStateOf(emptyList<ImageBitmap>())
    private var look: DeviceLook? = null
    private var frame by mutableIntStateOf(0)
    private var playing: Job? = null

    /** Null while the still picture is the right one. */
    fun image(look: DeviceLook): ImageBitmap? = if (look == this.look) frames.getOrNull(frame) else null

    fun face(look: DeviceLook, still: Boolean) {
        playing?.cancel()
        playing = scope.launch {
            val loaded = art.turn(look)
            if (loaded.size != DeviceArt.FRAMES) return@launch
            this@TurnPlayer.look = look
            frame = if (still) loaded.lastIndex else 0
            frames = loaded
            play(loaded.lastIndex)
        }
    }
    suspend fun finished() { playing?.join() }
    fun goBack() {
        playing?.cancel()
        playing = scope.launch { play(0); frames = emptyList(); look = null }   // tens of megabytes; not needed while idle
    }
    private suspend fun play(end: Int) { while (frame != end) { delay(34); frame += if (frame < end) 1 else -1 } }
}
