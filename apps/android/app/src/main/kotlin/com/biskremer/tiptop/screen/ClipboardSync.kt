package com.biskremer.tiptop.screen

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import com.biskremer.tiptop.Settings
import com.biskremer.tiptop.WeeklyNote

/** Copy on one side, paste on the other. Text only, and only while the setting is on. */
class ClipboardSync(context: Context, private val session: RemoteSession, private val settings: Settings) : ClipboardManager.OnPrimaryClipChangedListener {
    private val clipboard = context.getSystemService(ClipboardManager::class.java)
    /** When what was last sent had been copied, so the same text isn't read again. */
    private var sent = 0L
    /** What was copied before this goes over too, but isn't what the weekly report means. It never hears what it was. */
    private val began = System.currentTimeMillis()

    fun start() {
        session.received = ::receive
        clipboard.addPrimaryClipChangedListener(this)
        send()
    }
    fun stop() { session.received = null; clipboard.removePrimaryClipChangedListener(this) }

    override fun onPrimaryClipChanged() = send()

    /** Android only lets the app in front read the clipboard. Call it again when this one comes to the front. */
    fun send() {
        if (!settings.sharesClipboard) return
        // The description comes first: what is marked as secret isn't even read.
        val about = clipboard.primaryClipDescription ?: return
        if (!mayBeSent(about) || about.timestamp == sent) return
        val text = clipboard.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.text ?: return
        sent = about.timestamp
        if (session.computer.sendClipboard(text.toString()) && about.timestamp > began) session.used?.invoke(WeeklyNote.Use.Clipboard)
    }

    private fun receive(text: String) {
        if (!settings.sharesClipboard) return
        clipboard.setPrimaryClip(ClipData.newPlainText(LABEL, text))
        session.used?.invoke(WeeklyNote.Use.Clipboard)
    }

    companion object {
        /** Marks what came from the other computer, so it isn't sent straight back. */
        private const val LABEL = "Tiptop Remote"
        /** `ClipDescription.EXTRA_IS_SENSITIVE`, which only has a name since Android 13. Older apps and systems use it too. */
        const val SENSITIVE = "android.content.extra.IS_SENSITIVE"

        fun mayBeSent(about: ClipDescription) =
            about.label != LABEL && about.extras?.getBoolean(SENSITIVE) != true && (about.hasMimeType(ClipDescription.MIMETYPE_TEXT_PLAIN) || about.hasMimeType(ClipDescription.MIMETYPE_TEXT_HTML))

        /** For a secret of our own: other apps don't preview it, and it is never sent. */
        fun copySecret(context: Context, text: String) = context.getSystemService(ClipboardManager::class.java).setPrimaryClip(
            ClipData.newPlainText("", text).apply { description.extras = android.os.PersistableBundle().apply { putBoolean(SENSITIVE, true) } },
        )
    }
}
