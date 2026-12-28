package com.biskremer.tiptop.notices

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import androidx.core.app.NotificationCompat
import com.biskremer.tiptop.BuildConfig
import com.biskremer.tiptop.MainActivity
import com.biskremer.tiptop.R
import com.biskremer.tiptop.TiptopApp
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.tasks.Task
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.installations.FirebaseInstallations
import com.google.firebase.messaging.FirebaseMessaging
import java.util.concurrent.Executor
import kotlin.coroutines.resume
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext

/** Carries out what [Notices] decides. There is only one kind of notification, and nothing in it is ever read. */
class SystemNotices(private val app: TiptopApp, private val memory: NoticeMemory) : NoticeSystem {
    private val manager = app.getSystemService(NotificationManager::class.java)

    /** Asks nobody, and never shows Google's own window about it. */
    override val canCome by lazy { hasProject && GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(app) == ConnectionResult.SUCCESS }

    override val permission get() = when {
        // A new installation isn't allowed to either, before anybody was asked.
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && app.checkSelfPermission(PERMISSION) != PackageManager.PERMISSION_GRANTED && !memory.wasAsked -> NoticeSystem.Permission.NeverAsked
        !manager.areNotificationsEnabled() || manager.getNotificationChannel(CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE -> NoticeSystem.Permission.Refused
        else -> NoticeSystem.Permission.Allowed
    }

    override val isInFront get() = app.isInUse
    override fun ask() = app.askForNotices()
    override fun openSettings() = app.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, app.packageName).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    override fun clear() = manager.cancel(TAG, 0)

    private var listens: Boolean? = null
    override fun listen(on: Boolean) {
        if (listens == on) return
        listens = on
        if (on) makeChannel(app)
        app.packageManager.setComponentEnabledSetting(ComponentName(app, NoticeService::class.java), if (on) PackageManager.COMPONENT_ENABLED_STATE_ENABLED else PackageManager.COMPONENT_ENABLED_STATE_DEFAULT, PackageManager.DONT_KILL_APP)
    }

    override suspend fun register() = atGoogle {
        val worked = FirebaseMessaging.getInstance().register().isDone()
        // It could show notifications in our name, without our service.
        keepToOurselves()
        worked
    }

    override suspend fun forget() = atGoogle {
        // Only tidier. Without the ID nothing arrives either.
        FirebaseMessaging.getInstance().unregister().isDone()
        FirebaseInstallations.getInstance().delete().isDone()
    }

    /** Google's part is started here and nowhere else: only after "Turn on", or to delete what is left from then. */
    private suspend fun atGoogle(work: suspend () -> Boolean) = withContext(Dispatchers.IO) {
        try {
            if (FirebaseApp.getApps(app).isEmpty()) {
                val project = FirebaseOptions.Builder().setApplicationId(BuildConfig.FIREBASE_APP).setApiKey(BuildConfig.FIREBASE_KEY).setProjectId(BuildConfig.FIREBASE_PROJECT).setGcmSenderId(BuildConfig.FIREBASE_NUMBER).build()
                FirebaseApp.initializeApp(app, project)
            }
            keepToOurselves()
            work()
        } catch (stopped: CancellationException) { throw stopped } catch (_: Exception) { false }
    }

    private fun keepToOurselves() { if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && manager.notificationDelegate == GOOGLE) manager.setNotificationDelegate(null) }

    private suspend fun Task<*>.isDone() = suspendCancellableCoroutine { waits -> addOnCompleteListener(Executor { it.run() }) { if (waits.isActive) waits.resume(it.isSuccessful) } }

    companion object {
        private const val PERMISSION = "android.permission.POST_NOTIFICATIONS"
        private const val GOOGLE = "com.google.android.gms"
        const val CHANNEL = "requests"
        const val TAG = "request"
        /** Only that there was a tap. */
        const val TAPPED = "com.biskremer.tiptop.TAPPED"

        val hasProject get() = listOf(BuildConfig.FIREBASE_APP, BuildConfig.FIREBASE_KEY, BuildConfig.FIREBASE_PROJECT, BuildConfig.FIREBASE_NUMBER).none(String::isEmpty)

        /** The one that runs. A message may start the app without it. */
        @Volatile private var current: Pair<Notices, CoroutineScope>? = null

        fun start(app: TiptopApp, account: NoticeAccount, scope: CoroutineScope): Notices {
            val memory = SavedNotices(app)
            return Notices(account, SystemNotices(app, memory), memory, scope).also { current = it to scope; scope.launch(Dispatchers.Main) { it.start() } }
        }

        internal fun makeChannel(context: Context) = context.getSystemService(NotificationManager::class.java).createNotificationChannel(NotificationChannel(CHANNEL, "New device requests", NotificationManager.IMPORTANCE_DEFAULT))

        /** On Google's thread. When the app isn't there, it asks again at its next start. */
        internal fun got(address: String) { current?.let { (notices, scope) -> scope.launch(Dispatchers.Main) { notices.gotAddress(address) } } }

        /** The same words every time, and a new one takes the place of the last one. */
        internal fun show(context: Context) {
            // The request is on the screen already.
            if ((context.applicationContext as? TiptopApp)?.isInUse == true) return
            val open = Intent(context, MainActivity::class.java).setAction(TAPPED).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            val words = context.getString(R.string.something_needs_you)
            val notice = NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(R.drawable.notification).setColor(context.getColor(R.color.notification))
                .setContentText(words)
                // Large text doesn't fit on one line.
                .setStyle(NotificationCompat.BigTextStyle().bigText(words))
                .setContentIntent(PendingIntent.getActivity(context, 0, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
                .setAutoCancel(true)
                .setSilent(!SavedNotices(context).mayRing(System.currentTimeMillis()))
                .build()
            context.getSystemService(NotificationManager::class.java).notify(TAG, 0, notice)
        }
    }
}
