package com.biskremer.tiptop

import android.Manifest
import android.app.Notification
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.biskremer.tiptop.notices.NoticeService
import com.biskremer.tiptop.notices.SavedNotices
import com.biskremer.tiptop.notices.SystemNotices
import com.google.android.gms.tasks.Tasks
import com.google.firebase.FirebaseApp
import com.google.firebase.messaging.FcmBroadcastProcessor
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** What the finished app holds of Google's library, and what is left of a message with somebody else's words. */
@RunWith(AndroidJUnit4::class)
class NoticeServiceTest {
    private val test = InstrumentationRegistry.getInstrumentation()
    private val app = test.targetContext.applicationContext as TiptopApp
    private val manager = app.getSystemService(NotificationManager::class.java)
    private val saved = SavedNotices(app)
    private var wasOn = false

    @Before fun begin() {
        wasOn = saved.isOn
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) test.uiAutomation.grantRuntimePermission(app.packageName, Manifest.permission.POST_NOTIFICATIONS)
        SystemNotices.makeChannel(app)
        manager.cancelAll()
    }
    @After fun end() { service(PackageManager.COMPONENT_ENABLED_STATE_DEFAULT); manager.cancelAll(); app.getSharedPreferences("notices", Context.MODE_PRIVATE).edit().putBoolean("on", wasOn).commit() }

    @Test fun onlyOursIsInTheFinishedManifest() {
        val flags = PackageManager.GET_SERVICES or PackageManager.GET_RECEIVERS or PackageManager.GET_PROVIDERS or PackageManager.GET_META_DATA or PackageManager.MATCH_DISABLED_COMPONENTS
        val all = app.packageManager.getPackageInfo(app.packageName, flags)
        val services = all.services.orEmpty().associateBy { it.name }
        val ours = services.getValue(NoticeService::class.java.name)
        assertFalse(ours.exported); assertFalse(ours.enabled); assertFalse(ours.directBootAware)
        val listening = app.packageManager.queryIntentServices(Intent("com.google.firebase.MESSAGING_EVENT").setPackage(app.packageName), PackageManager.MATCH_DISABLED_COMPONENTS)
        assertEquals(listOf(ours.name), listening.map { it.serviceInfo.name })

        val names = services.keys + all.receivers.orEmpty().map { it.name } + all.providers.orEmpty().map { it.name }
        assertEquals("Somebody starts Firebase, shows notifications or sends statistics", emptyList<String>(), names.filter { "FirebaseInitProvider" in it || "FirebaseMessagingService" in it || "datatransport" in it })
        val parts = services.getValue("com.google.firebase.components.ComponentDiscoveryService").metaData.keySet()
        assertTrue(parts.any { "FirebaseMessagingRegistrar" in it })
        assertEquals(emptyList<String>(), parts.filter { "datatransport" in it || "analytics" in it })

        val switches = all.applicationInfo!!.metaData
        for (name in listOf("firebase_messaging_auto_init_enabled", "firebase_analytics_collection_enabled", "delivery_metrics_exported_to_big_query_enabled", "firebase_messaging_notification_delegation_enabled")) assertFalse(name, switches.getBoolean(name, true))
        assertTrue(switches.getBoolean("firebase_messaging_installation_id_enabled", false))
    }

    /** A copy that was never turned on, as every one from the tests is. */
    @Test fun nothingOfGooglesRunsBeforeTheYes() {
        assertEquals(emptyList<FirebaseApp>(), FirebaseApp.getApps(app))
        assertNotEquals(PackageManager.COMPONENT_ENABLED_STATE_ENABLED, app.packageManager.getComponentEnabledSetting(ComponentName(app, NoticeService::class.java)))
        val files = app.filesDir.walk() + app.noBackupFilesDir.walk() + app.dataDir.resolve("shared_prefs").walk()
        assertEquals(emptyList<String>(), files.map { it.name }.filter { "firebase" in it.lowercase() || "com.google.android.gms.appid" in it }.toList())
    }

    @Test fun foreignWordsNeverShow() {
        saved.turnOn()
        for ((number, prefix) in listOf("gcm.n.", "gcm.notification.").withIndex()) {
            arrives(foreign(prefix, "foreign $number ${SystemClock.uptimeMillis()}"))
            val shown = shown()
            assertEquals(prefix, 1, shown.size)
            val said = shown.single().notification
            assertEquals("Are you trying to sign in on a new device?", said.extras.getCharSequence(Notification.EXTRA_TEXT).toString())
            assertNull(said.extras.getCharSequence(Notification.EXTRA_TITLE))
            assertEquals("Are you trying to sign in on a new device?", said.extras.getCharSequence(Notification.EXTRA_BIG_TEXT).toString())
            assertNull(said.getLargeIcon())
            assertEquals(SystemNotices.CHANNEL, said.channelId)
            manager.cancelAll()
        }
    }

    @Test fun offNothingShows() {
        app.getSharedPreferences("notices", Context.MODE_PRIVATE).edit().putBoolean("on", false).commit()
        arrives(foreign("gcm.n.", "off ${SystemClock.uptimeMillis()}"))
        assertEquals(0, shown().size)
    }

    @Test fun onlyAShortListGoesOn() {
        val left = NoticeService.passedOn(foreign("gcm.n.", "1").putExtra("some.new.name", "x"))!!
        assertEquals(setOf("google.message_id", "message_type"), left.extras!!.keySet())
        val numbered = NoticeService.passedOn(foreign("gcm.n.", "2").putExtra("google.product_id", 7))!!
        assertEquals(setOf("google.message_id", "message_type", "google.product_id"), numbered.extras!!.keySet())
        assertEquals(7, numbered.getIntExtra("google.product_id", 0))
        assertEquals(NoticeService.MESSAGE, left.action)
        assertNull(left.data)
        for (other in listOf("com.google.firebase.messaging.RECEIVE_DIRECT_BOOT", "com.google.firebase.messaging.NEW_TOKEN", null)) assertNull(NoticeService.passedOn(Intent(other)))
    }

    private fun service(state: Int) = app.packageManager.setComponentEnabledSetting(ComponentName(app, NoticeService::class.java), state, PackageManager.DONT_KILL_APP)

    /** The way Google's receiver takes when a message comes, with our service on as after "Turn on". */
    private fun arrives(message: Intent) { service(PackageManager.COMPONENT_ENABLED_STATE_ENABLED); Tasks.await(FcmBroadcastProcessor(app).process(message.setPackage(app.packageName)), 10, TimeUnit.SECONDS) }

    private fun foreign(prefix: String, id: String) = Intent(NoticeService.MESSAGE).putExtra("google.message_id", id).putExtra("message_type", "gcm").putExtra("from", "123").putExtra("anything", "Open this")
        .putExtra("${prefix}e", "1").putExtra("${prefix}title", "Your account is in danger").putExtra("${prefix}body", "Call this number").putExtra("${prefix}image", "https://example.invalid/a.png").putExtra("${prefix}link_android", "https://example.invalid")

    private fun shown(): List<android.service.notification.StatusBarNotification> { SystemClock.sleep(700); return manager.activeNotifications.toList() }
}
