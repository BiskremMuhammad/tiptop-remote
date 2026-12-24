package com.biskremer.tiptop.screen

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import com.biskremer.tiptop.engine.FileContent
import com.biskremer.tiptop.engine.PickedFile
import java.io.File
import java.io.IOException
import java.io.InputStream

/** A file the person picked in Android's own list. This app may read it, but only through the system. */
class Picked(private val context: Context, private val uri: Uri) {
    /** Null if it can't be read. Slow if it has to come from the internet first, so not on the main thread. */
    fun prepare(): PickedFile? = try {
        val name = name()
        val size = try { context.contentResolver.openFileDescriptor(uri, "r")?.use { it.statSize } ?: -1 } catch (_: IOException) { -1 }
        if (size >= 0) PickedFile(name, size.toULong(), Content { open() }) else copied(name)
    } catch (_: Exception) { null }

    /** Whoever keeps the file can't say how big it is before it was read. */
    private fun copied(name: String): PickedFile {
        val copy = File.createTempFile(COPY, null, context.cacheDir)
        try {
            open().use { from -> copy.outputStream().use(from::copyTo) }
        } catch (error: Exception) { copy.delete(); throw error }
        return PickedFile(name, copy.length().toULong(), Content(copy::delete) { copy.inputStream() })
    }

    private fun open(): InputStream = context.contentResolver.openInputStream(uri) ?: throw IOException("nothing there")

    private fun name() = context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
        ?: uri.lastPathSegment ?: "File"

    companion object {
        private const val COPY = "picked"
        /** Call when the app starts: it may have been closed before it could delete them. */
        fun removeLeftovers(context: Context) { context.cacheDir.listFiles { file -> file.name.startsWith(COPY) }?.forEach(File::delete) }
    }

    /** Opened when its turn comes. The engine reads it on its own thread, one piece after the other. */
    private class Content(private val whenOver: () -> Unit = {}, open: () -> InputStream) : FileContent {
        private val opened = lazy(open)
        override fun read(most: UInt): ByteArray {
            val piece = ByteArray(most.toInt())
            val count = opened.value.read(piece)
            return if (count == piece.size) piece else piece.copyOf(count.coerceAtLeast(0))
        }
        override fun finished() { if (opened.isInitialized()) opened.value.close(); whenOver() }
    }
}
