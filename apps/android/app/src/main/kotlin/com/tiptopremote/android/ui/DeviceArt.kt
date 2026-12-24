package com.tiptopremote.android.ui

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
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import java.io.IOException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.coroutineScope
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

    companion object { const val FRAMES = 16 }
}

/** The pictures on their soft shadow. Five wide and four high; anything below that is only for the shadow. */
@Composable
fun DevicePicture(image: ImageBitmap?, modifier: Modifier = Modifier) {
    val shadow = Theme.colors.shadow
    Canvas(modifier) {
        val size = Size(size.width, size.width * 0.8f)
        // Faded and wide, under where the computer stands.
        val center = Offset(size.width / 2, size.height * 0.895f)
        val radius = size.width * 0.47f
        scale(1f, 0.32f, center) {
            drawCircle(Brush.radialGradient(0f to shadow, 0.35f to shadow.copy(alpha = shadow.alpha * 0.78f), 0.7f to shadow.copy(alpha = shadow.alpha * 0.22f), 1f to shadow.copy(alpha = 0f), center = center, radius = radius), radius, center)
        }
        if (image != null) drawImage(image, IntOffset.Zero, IntSize(image.width, image.height), IntOffset.Zero, IntSize(size.width.toInt(), size.height.toInt()), filterQuality = FilterQuality.High)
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
