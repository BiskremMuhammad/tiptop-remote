package com.biskremer.tiptop

import android.util.Log
import com.biskremer.tiptop.engine.barPictureOf
import com.biskremer.tiptop.engine.lightScreens
import com.biskremer.tiptop.engine.screenPictureOf
import com.biskremer.tiptop.ui.DeviceArt
import kotlin.random.Random
import kotlin.system.measureTimeMillis
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext

/**
 * How long this device takes to light the screens in one turn, with made-up pictures as large as the real ones. The turn shows a
 * step every 34 ms, so with two at a time each may take 68. Only the engine is measured, not reading the files.
 */
internal object LightTiming {
    /** A flat screen that turns, and one bent into twelve pieces that is also much wider. */
    private val list = run {
        fun row(pieces: Int, step: Int, left: Float, right: Float) = (0..pieces).joinToString(",", "[", "]") {
            val x = left + (right - left) * it / pieces
            "$x, ${0.22f - 0.0065f * step + 0.02f * it / pieces}, $x, ${0.62f - 0.005f * step}"
        }
        fun shape(ratio: Float, pieces: Int, left: Float, right: Float) = """[{"ratio": $ratio, "corner": 0.05, "bar": null, "points": [${(0 until DeviceArt.FRAMES).joinToString { row(pieces, it, left, right) }}]}]"""
        """{"flat": ${shape(1.6f, 1, 0.2f, 0.75f)}, "bent": ${shape(2.48f, 12, 0.14f, 0.86f)}}"""
    }

    suspend fun run() = withContext(Dispatchers.Default) {
        fun noise(width: Int, height: Int) = Random(1).nextBytes(width * height * 4)
        val wallpaper = screenPictureOf(1280u, 800u, noise(1280, 800))
        for ((name, shape) in DeviceArt.readShapes(list)) {
            val wide = (720 * shape.places[0][0].ratio).toInt()
            val bar = barPictureOf(wide.toUInt(), 720u, noise(wide, 720))
            for (together in listOf(1, 2, 4)) {
                val each = LongArray(DeviceArt.FRAMES)
                val room = Semaphore(together)
                val all = measureTimeMillis {
                    withContext(Dispatchers.IO) {
                        for (step in 1 until DeviceArt.FRAMES) launch {
                            room.withPermit {
                                // The last one stays on the screen, so it is larger.
                                val (width, height) = if (step == DeviceArt.FRAMES - 1) 1350 to 1080 else 800 to 640
                                val black = ByteArray(width * height * 4) { if (it % 4 == 3) -1 else 0 }
                                each[step] = measureTimeMillis { lightScreens(width.toUInt(), height.toUInt(), black, shape.places[step], wallpaper, listOf(bar)) }
                            }
                        }
                    }
                }
                val steps = each.slice(1..DeviceArt.FRAMES - 2).sorted()
                Log.i("tiptop-time", "$name, $together at a time: $all ms for the turn; a step ${steps[steps.size / 2]} ms, at most ${steps.last()}; the last one ${each.last()} ms")
            }
        }
        Log.i("tiptop-time", "done")
    }
}
