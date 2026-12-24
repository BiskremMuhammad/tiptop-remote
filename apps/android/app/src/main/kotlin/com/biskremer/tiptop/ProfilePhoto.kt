package com.biskremer.tiptop

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Paint
import android.graphics.RectF
import androidx.core.graphics.createBitmap
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/** The owner's picture: a small square JPEG, the same as `ProfilePhoto` in Swift. Both ways are slow, so not for the main thread. */
object ProfilePhoto {
    const val SIDE = 256
    const val LARGEST = 64 * 1024
    /** A picture much longer than wide would need a lot of memory for a middle that shows nothing. */
    private const val LONGEST = 8192

    /** The middle of any picture. Leaves out everything else in the file, such as where it was taken. Null if it can't be read. */
    fun make(source: ImageDecoder.Source): ByteArray? {
        val picture = decode(source) { width, height ->
            val scale = SIDE.toFloat() / min(width, height)
            (ceil(width * scale).toInt() to ceil(height * scale).toInt()).takeIf { max(it.first, it.second) <= LONGEST }
        } ?: return null
        val small = createBitmap(SIDE, SIDE)
        // Pictures may be see-through.
        small.eraseColor(Color.WHITE)
        val left = (SIDE - picture.width) / 2f
        val top = (SIDE - picture.height) / 2f
        Canvas(small).drawBitmap(picture, null, RectF(left, top, left + picture.width, top + picture.height), Paint(Paint.FILTER_BITMAP_FLAG))
        for (quality in listOf(85, 60, 30)) {
            val file = ByteArrayOutputStream()
            if (small.compress(Bitmap.CompressFormat.JPEG, quality, file) && file.size() <= LARGEST) return file.toByteArray()
        }
        return null
    }

    /** One that came from the server, which may say it is huge. */
    fun read(photo: ByteArray): Bitmap? = decode(ImageDecoder.createSource(ByteBuffer.wrap(photo))) { width, height -> (SIDE to SIDE).takeIf { max(width, height) <= 1024 } }

    /** `size`: how large to make it, or null to leave it. */
    private fun decode(source: ImageDecoder.Source, size: (Int, Int) -> Pair<Int, Int>?): Bitmap? = try {
        ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            val (width, height) = size(info.size.width, info.size.height) ?: throw IOException("Not a size to show")
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.setTargetSize(width, height)
        }
    } catch (_: IOException) { null } catch (_: RuntimeException) { null }   // other apps hand out broken files and take permissions back
}
