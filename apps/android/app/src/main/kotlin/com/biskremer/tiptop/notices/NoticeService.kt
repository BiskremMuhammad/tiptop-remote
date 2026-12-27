package com.biskremer.tiptop.notices

import android.annotation.SuppressLint
import android.content.Intent
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

/**
 * The only way in for what Google brings. Off in the manifest, and switched on only with "Turn on".
 *
 * By itself Google's library shows whatever a message says: any words, a picture from any address, a link. So whoever stole our server's key could write to
 * people in our name. Here every message is emptied before the library sees it, and what is shown is always the same. The thief could only ring.
 */
@SuppressLint("MissingFirebaseInstanceTokenRefresh")   // We use the installation ID, not the older token.
open class NoticeService : FirebaseMessagingService() {
    /** Google calls this one internal, so look before an update of firebase-messaging whether its messages still come this way. `NoticeServiceTest` calls it itself, and wouldn't notice. */
    override fun handleIntent(intent: Intent) {
        if (!SavedNotices(this).isOn) return
        passedOn(intent)?.let { super.handleIntent(it) }
    }

    /** Nothing in `message` is read. */
    override fun onMessageReceived(message: RemoteMessage) = SystemNotices.show(this)
    override fun onRegistered(installationId: String) = SystemNotices.got(installationId)

    internal companion object {
        const val MESSAGE = "com.google.android.c2dm.intent.RECEIVE"
        private val ABOUT_THE_ADDRESS = setOf("com.google.firebase.messaging.FCM_REGISTERED", "com.google.firebase.messaging.FCM_UNREGISTERED")
        /** What the library needs to know a message again, and to tell Google that it came. */
        private val KEPT = listOf("google.message_id", "message_type")
        /** The same, but a number. */
        private const val PRODUCT = "google.product_id"

        /** A short list of what may go on, not one of what may not: Google can add new names. Null: ignore it. */
        fun passedOn(intent: Intent): Intent? = when (intent.action) {
            MESSAGE -> Intent(MESSAGE).apply {
                for (name in KEPT) intent.getStringExtra(name)?.let { putExtra(name, it) }
                if (intent.hasExtra(PRODUCT)) putExtra(PRODUCT, intent.getIntExtra(PRODUCT, 0))
            }
            in ABOUT_THE_ADDRESS -> intent
            else -> null
        }
    }
}
