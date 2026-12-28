package com.biskremer.tiptop

import android.content.Context
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import android.provider.Settings.Global
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.account.AsNew
import com.biskremer.tiptop.account.EngineAccount
import com.biskremer.tiptop.notices.Notices
import com.biskremer.tiptop.notices.SystemNotices
import com.biskremer.tiptop.screen.Picked
import com.biskremer.tiptop.security.Asker
import com.biskremer.tiptop.security.DeviceKey
import com.biskremer.tiptop.security.PhonePin
import com.biskremer.tiptop.security.SealedStorage
import com.biskremer.tiptop.security.ViewerKey
import com.biskremer.tiptop.ui.DeviceArt
import com.biskremer.tiptop.engine.PlatformException
import com.biskremer.tiptop.engine.SignReason
import com.biskremer.tiptop.engine.Tiptop
import com.biskremer.tiptop.engine.WallpaperEvents
import com.biskremer.tiptop.engine.Wallpapers
import java.security.SecureRandom
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

/** What the screens work with. Lives as long as the app, not as long as one window. */
class AppModel(val settings: Settings, val art: DeviceArt, val viewer: ViewerService, val wallpapers: RealWallpapers, val account: Account?, val scope: CoroutineScope, val pin: PhonePin, private val finder: Finder?, private val isOwner: suspend (String) -> Boolean) {
    /** Someone holding an unlocked device must not be able to give themselves a way back in. Asks for the fingerprint, face or device PIN. */
    suspend fun ownerIsHere(title: String) = isOwner(title)

    var isBlocked by mutableStateOf(false); private set
    /** Null without an account server. */
    var notices: Notices? = null
    /** Off in a test with one fixed computer, so that it can't open a real one nearby. */
    var looksAround = true

    fun cameBack(context: Context) = turns.wake {
        isBlocked = finder != null && !Finder.isAllowed(context)
        if (looksAround) finder?.start()
        account?.resume()
    }

    /** In the background nothing stays open. Opening again asks again. */
    fun wentAway() = turns.sleep()

    /** Another one takes its place, with other keys and the same storage. */
    fun retire() { notices?.stop(); turns.end() }

    private val turns = Turns {
        viewer.closeAll()
        finder?.stop()
        account?.pause()
    }

    /** Awake while the app is on the screen. After its end nothing wakes it again: its engine could still write where the next one keeps its account. */
    internal class Turns(private val rest: () -> Unit) {
        private var isOver = false
        fun wake(work: () -> Unit) { if (!isOver) work() }
        fun sleep() = rest()
        fun end() { isOver = true; rest() }
    }

    companion object {
        /** Slow, and touches the security chip: not on the main thread. Fails if there is no screen lock to protect the key with. */
        fun real(context: Context, asker: Asker, scope: CoroutineScope, asNew: AsNew?, restart: (hadAccount: Boolean) -> Unit, renew: (AsNew) -> Unit): AppModel {
            val settings = Settings(context)
            var viewer: ViewerService? = null
            val storage = SealedStorage(context.noBackupFilesDir.resolve("tiptop"))
            ViewerKey.finishForgetting()
            val key = ViewerKey(asker, object : ViewerKey.Watcher {
                override fun asks(isAsking: Boolean, reason: SignReason?) { viewer?.asks(isAsking, reason) }
                override fun refused(why: OpeningProblem, reason: SignReason?) { viewer?.refused(why, reason) }
                override fun lost() { val hadAccount = (viewer?.account?.phase ?: Account.Phase.SignedOut) != Account.Phase.SignedOut; ViewerKey.forget(); restart(hadAccount) }
                override val other get() = if (viewer?.hasPin == true) "Use PIN instead" else "Cancel"
            })
            val tiptop = Tiptop(name(context), key, DeviceKey(), storage)
            tiptop.setInbox(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS).path)
            Picked.removeLeftovers(context)
            // The engine writes straight into the folder. Without this, a saved photo only shows up in other apps much later.
            val opener = EngineOpener(tiptop) { places -> MediaScannerConnection.scanFile(context, places.toTypedArray(), null, null) }
            val service = ViewerService(opener, settings, scope)
            viewer = service
            val account = BuildConfig.SERVER.ifEmpty { null }?.let {
                EngineAccount(context, tiptop, it, scope, asNew, renew, service::refresh)
            }
            service.account = account
            if (account != null) scope.launch(Dispatchers.Main) { account.read() }
            val art = DeviceArt(context)
            // Nobody is asked for a wallpaper before the pictures have a screen to put it on.
            val make: (WallpaperEvents) -> Wallpapers = tiptop::wallpapers
            val wallpapers = RealWallpapers(art.hasScreens, scope, { tiptop.hosts().map { it.id() } }, make.takeIf { art.hasScreens })
            wallpapers.whenKept = art::keep
            // Computers may also say on a visit which system they run.
            wallpapers.whenChanged = service::refresh
            return AppModel(settings, art, service, wallpapers, account, scope, opener, Finder(context) { service.found(it); wallpapers.found(it) }) { title ->
                try { key.sign("tiptop present v1".toByteArray() + ByteArray(32).also(SecureRandom()::nextBytes), title); true } catch (_: PlatformException) { false }
            }.also { model -> account?.let { SystemNotices.start(context.applicationContext as TiptopApp, it, scope).let { notices -> model.notices = notices; it.leaving = notices::leave } } }
        }

        /** What the person called this device, such as "My Pixel". */
        private fun name(context: Context) = Global.getString(context.contentResolver, Global.DEVICE_NAME)?.ifBlank { null } ?: Build.MODEL
    }
}
