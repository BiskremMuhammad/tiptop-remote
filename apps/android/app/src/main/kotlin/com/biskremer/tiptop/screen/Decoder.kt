package com.biskremer.tiptop.screen

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.view.Surface
import com.biskremer.tiptop.engine.PictureFormat
import java.nio.ByteBuffer
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/** What takes the pictures. Between it and the engine stands [EngineComputer]. */
interface PictureDecoder : AutoCloseable {
    val hasFailed: Boolean
    /** Waits until the decoder can take a picture. Null if it can't any more, or not in time. */
    fun awaitRoom(milliseconds: Long = Long.MAX_VALUE): Int?
    /** False if it doesn't fit. */
    fun feed(index: Int, picture: ByteArray): Boolean
    override fun close()
}

/** The phone's own video chip, drawing straight onto the screen. It keeps no pictures back: what comes out is shown at once. `coming`: just before that. */
class Decoder(format: PictureFormat, surface: Surface, private val coming: () -> Unit, private val shown: () -> Unit, private val failed: () -> Unit) : PictureDecoder {
    @Volatile override var hasFailed = false; private set
    private val room = LinkedBlockingQueue<Int>()
    private val thread = HandlerThread("tiptop-decoder", android.os.Process.THREAD_PRIORITY_DISPLAY).apply { start() }
    private val codec: MediaCodec

    init {
        val type = types[format.codec] ?: throw IllegalArgumentException("an unknown codec")
        val size = MediaFormat.createVideoFormat(type, format.width.toInt(), format.height.toInt())
        // The usual one, unless the picture is too large for it and another one can do it.
        val name = MediaCodecList(MediaCodecList.REGULAR_CODECS).findDecoderForFormat(size)
        codec = if (name != null) MediaCodec.createByCodecName(name) else MediaCodec.createDecoderByType(type)
        try {
            size.setByteBuffer("csd-0", ByteBuffer.wrap(format.parameterSets))
            size.setInteger(MediaFormat.KEY_PRIORITY, 0)
            // Room for the largest single picture: a sharp keyframe of a big screen.
            size.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, (format.width.toInt() * format.height.toInt()).coerceIn(1 shl 20, 8 shl 20))
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && codec.codecInfo.getCapabilitiesForType(type).isFeatureSupported(MediaCodecInfo.CodecCapabilities.FEATURE_LowLatency))
                size.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
            codec.setCallback(object : MediaCodec.Callback() {
                override fun onInputBufferAvailable(codec: MediaCodec, index: Int) { room.put(index) }
                override fun onOutputBufferAvailable(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
                    try { coming(); codec.releaseOutputBuffer(index, true); shown() } catch (_: IllegalStateException) { fail() }
                }
                override fun onError(codec: MediaCodec, error: MediaCodec.CodecException) { fail() }
                override fun onOutputFormatChanged(codec: MediaCodec, format: MediaFormat) {}
            }, Handler(thread.looper))
            codec.configure(size, surface, null, 0)
            codec.start()
        } catch (error: Exception) { close(); throw error }
    }

    /** Not when it was closed: that is no failure. */
    private fun fail() { if (!hasFailed) { hasFailed = true; failed() } }

    override fun awaitRoom(milliseconds: Long): Int? {
        var left = milliseconds
        while (!hasFailed && left > 0) { room.poll(100, TimeUnit.MILLISECONDS)?.let { return it }; left -= 100 }
        return null
    }

    override fun feed(index: Int, picture: ByteArray): Boolean {
        val space = codec.getInputBuffer(index)?.takeIf { it.remaining() >= picture.size }
        if (space == null) { room.put(index); return false }
        space.put(picture)
        codec.queueInputBuffer(index, 0, picture.size, System.nanoTime() / 1000, 0)
        return true
    }

    override fun close() {
        hasFailed = true
        try { codec.release() } catch (_: IllegalStateException) {}
        thread.quitSafely()
    }

    companion object {
        private val types = mapOf("hevc" to MediaFormat.MIMETYPE_VIDEO_HEVC, "h264" to MediaFormat.MIMETYPE_VIDEO_AVC)
        /** What this device can show, best first. Every one of them can show H.264. */
        val codecs by lazy {
            val known = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter { !it.isEncoder }.flatMap { it.supportedTypes.toList() }.map(String::lowercase)
            types.filter { (name, type) -> name == "h264" || type in known }.keys.toList()
        }
    }
}
