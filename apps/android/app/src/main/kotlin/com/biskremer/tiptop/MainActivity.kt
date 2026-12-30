package com.biskremer.tiptop

import android.Manifest
import android.annotation.SuppressLint
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS
import android.provider.Settings.ACTION_SECURITY_SETTINGS
import android.view.KeyEvent
import android.view.WindowManager.LayoutParams
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.graphics.toArgb
import androidx.core.net.toUri
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.Lifecycle
import com.biskremer.tiptop.account.SignIn
import com.biskremer.tiptop.notices.SystemNotices
import com.biskremer.tiptop.screen.Picked
import com.biskremer.tiptop.screen.RemoteScreenView
import com.biskremer.tiptop.screen.SharedFiles
import com.biskremer.tiptop.security.LockKeeper
import com.biskremer.tiptop.security.OwnQuestions
import com.biskremer.tiptop.ui.CannotStart
import com.biskremer.tiptop.ui.LockPage
import com.biskremer.tiptop.ui.LockWindow
import com.biskremer.tiptop.ui.MainView
import com.biskremer.tiptop.ui.TiptopTheme
import com.biskremer.tiptop.ui.isDark
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val app get() = application as TiptopApp
    private var screen: RemoteScreenView? = null
    private var isOnScreen = false
    private var isDark = false
    /** Only asked for when the person taps Allow, or on the first start. */
    private val askForNetwork = registerForActivityResult(ActivityResultContracts.RequestPermission()) { permissionAnswered(); app.model?.cameBack(this) }
    private val askForNotices = registerForActivityResult(ActivityResultContracts.RequestPermission()) { permissionAnswered(); app.model?.notices?.answered() }
    private val share = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { permissionAnswered() }
    /** They wait until the app is unlocked. Then the computer opens again, which asks for itself. Who cancels the unlock doesn't send them. */
    private val pickFiles = registerForActivityResult(OpenFiles()) { files ->
        val model = app.model ?: return@registerForActivityResult
        val picked = files.map { Picked(applicationContext, it) }
        model.scope.launch { model.viewer.send(if (app.lock.isUnlockedNow()) picked else emptyList()) }
    }
    /** Only up to Android 10. Since then an app may put files in Downloads, and touch only its own there. */
    private val askForStorage = registerForActivityResult(ActivityResultContracts.RequestPermission()) { permissionAnswered(); if (it) toSave?.let { what -> app.model?.viewer?.session?.files?.save(what) }; toSave = null }
    /** What the button said when it was tapped. */
    private var toSave: SharedFiles.Copied? = null
    /** Each question has a launcher of its own, so that no answer reaches another question. */
    private fun passcodeLauncher(name: String) = activityResultRegistry.register("passcode $name", ActivityResultContracts.StartActivityForResult()) { app.asker.passcode.answered(name, it.resultCode == RESULT_OK) }
    private var permission: OwnQuestions.Ticket? = null
    private lateinit var lock: LockWindow
    private val cover = { look: LockKeeper.Look -> lock.show(look, isProtected()); protect() }
    /** Something on screen that no picture of the screen may show. */
    private var isSecret = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        app.asker.attach(this)
        // Android also starts it with an old link: when it makes the page again, and from the list of recent apps.
        val isNew = savedInstanceState == null && intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0
        isLink(intent, isNew)
        if (isNew) isTap(intent)
        // Asked by the page before this one, which Android has replaced meanwhile.
        app.asker.passcode.name?.let(::passcodeLauncher)
        if (app.model == null) Demo.prepare(intent)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) setRecentsScreenshotEnabled(false)
        // Nothing of the app exists before the lock lies over it.
        lock = LockWindow(this, { content ->
            val dark = isDark(appearance)
            SideEffect { lock.setDark(dark) }
            TiptopTheme(dark, content)
        }) { look -> LockPage(look, app.lock::unlock, app.lock::usePin, app.lock::typed) { startActivity(Intent(ACTION_SECURITY_SETTINGS)) } }
        app.lock.show = cover
        app.page.begins(this)
        setContent {
            val start = app.start
            val dark = isDark(appearance)
            LaunchedEffect(start) { snapshotFlow { app.model?.viewer?.session == null }.collect { app.lock.update() } }
            TiptopTheme(dark) {
                SideEffect {
                    isDark = dark
                    val clear = androidx.compose.ui.graphics.Color.Transparent.toArgb()
                    val style = if (dark) SystemBarStyle.dark(clear) else SystemBarStyle.light(clear, clear)
                    enableEdgeToEdge(style, style)
                }
                when (start) {
                    TiptopApp.Start.Waiting -> CannotStart(null, null, null) {}
                    TiptopApp.Start.NoLock -> CannotStart("Set a screen lock first", "Tiptop opens your computers with this device’s fingerprint, face or PIN. Set one up in the device’s settings.", "Open settings") { startActivity(Intent(ACTION_SECURITY_SETTINGS)) }
                    TiptopApp.Start.NoFingerprint -> CannotStart("Add a fingerprint first", "Tiptop opens your computers with it. Add one in the device’s settings.", "Open settings") { startActivity(Intent(ACTION_SECURITY_SETTINGS)) }
                    TiptopApp.Start.Failed -> CannotStart("Tiptop can’t start", OpeningProblem.Failed.words, "Try again") { app.begin(intent) }
                    is TiptopApp.Start.Ready -> {
                        MainView(start.model, ::allowNetwork, ::sendLink, ::sendFiles, ::saveFiles, secret = ::keepOutOfPictures, full = ::fillScreen) { screen = it; it?.beforeKeyboard = ::toComputer }
                        LaunchedEffect(start) { app.lock.untilUnlocked(); if (start.model.isBlocked) Finder.PERMISSION?.let { ask(askForNetwork, it) } }
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (isLink(intent, isNew = true)) return
        isTap(intent)
        setIntent(intent)
        app.begin(intent)
    }

    /** The way back from Apple's page. It only ever answers a sign-in that waits for it, or says that none does. */
    private fun isLink(intent: Intent, isNew: Boolean): Boolean {
        if (intent.action != Intent.ACTION_VIEW) return false
        intent.dataString?.let { SignIn.apple?.came(it, isNew) }
        return true
    }

    /** On our notification. Any app can pretend one, and gets no further than the lock. */
    private fun isTap(intent: Intent) { if (intent.action == SystemNotices.TAPPED) app.tapped() }

    override fun onStart() {
        super.onStart()
        isOnScreen = true
        // Before the page, which may lock.
        if (!app.page.isIt(this)) app.lock.show = cover
        app.page.visible(this)
        app.asker.attach(this)
        app.asker.openPasscodePage = { name, page -> passcodeLauncher(name).launch(page) }
        app.lock.visible()
        app.ready = ::ready
        app.askForNotices = ::askForNotices
        val running = app.model
        if (running != null) ready(running) else app.begin(intent)
    }

    private fun ready(model: AppModel) { if (isOnScreen) model.cameBack(this) }

    override fun onResume() { super.onResume(); if (app.page.isIt(this)) app.lock.toFront(); app.model?.notices?.refresh() }
    /** Also when someone looks at the recent apps, where the app goes on being drawn for a while. */
    override fun onPause() { if (app.page.isIt(this)) app.lock.behind(); super.onPause() }
    /**
     * A swipe up to the recent apps doesn't pause the app: it is only not the first one any more, and goes on being drawn there.
     * Beside another app it stays visible, whichever of the two is used.
     */
    override fun onTopResumedActivityChanged(isTop: Boolean) {
        super.onTopResumedActivityChanged(isTop)
        if (!app.page.isIt(this)) return
        if (isTop) app.lock.toFront() else if (!isInMultiWindowMode) app.lock.behind()
    }
    /** Split screen begins in the recent apps, where the app was covered. */
    override fun onMultiWindowModeChanged(isIn: Boolean, newConfig: Configuration) {
        super.onMultiWindowModeChanged(isIn, newConfig)
        if (isIn && app.page.isIt(this) && lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) app.lock.toFront()
    }

    /** Not visible any more: another app, the home screen, or the screen went off. */
    override fun onStop() {
        super.onStop()
        isOnScreen = false
        app.page.stopped(this)
    }

    override fun onDestroy() {
        super.onDestroy()
        // A new one may already have taken over.
        if (app.lock.show === cover) app.lock.show = {}
        app.page.ended(this)
        lock.close()
    }

    private val appearance get() = app.model?.settings?.appearance ?: "auto"

    /** The app stays visible under Android's question. */
    private fun ask(launcher: ActivityResultLauncher<String>, what: String) { permission = app.asker.questions.begin(); launcher.launch(what) }
    private fun permissionAnswered() { app.asker.questions.end(permission); permission = null }

    /** Android asks once or twice. After that only its settings can change the answer. */
    private fun allowNetwork() {
        val permission = Finder.PERMISSION ?: return
        if (shouldShowRequestPermissionRationale(permission)) ask(askForNetwork, permission)
        else startActivity(Intent(ACTION_APPLICATION_DETAILS_SETTINGS, "package:$packageName".toUri()))
    }

    private fun askForNotices(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || permission != null) return false
        ask(askForNotices, Manifest.permission.POST_NOTIFICATIONS)
        return true
    }

    /** To the other computer, with whatever app the person takes. */
    private fun sendLink() {
        if (permission != null) return
        permission = app.asker.questions.begin()
        share.launch(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, TiptopLink.ADDRESS), null))
    }

    private fun sendFiles() {
        app.model?.viewer?.willPick()
        try { pickFiles.launch(arrayOf("*/*")) } catch (_: ActivityNotFoundException) {}
    }

    private fun saveFiles(what: SharedFiles.Copied) {
        val permission = Manifest.permission.WRITE_EXTERNAL_STORAGE
        if (Build.VERSION.SDK_INT <= 29 && checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) { toSave = what; ask(askForStorage, permission) }
        else app.model?.viewer?.session?.files?.save(what)
    }

    /** Without what is only a link to something, such as a contact. */
    private class OpenFiles : ActivityResultContracts.OpenMultipleDocuments() {
        override fun createIntent(context: Context, input: Array<String>) = super.createIntent(context, input).addCategory(Intent.CATEGORY_OPENABLE)
    }

    /** Screenshots, recordings and the list of recent apps get nothing, and no other app may draw over it. */
    private fun keepOutOfPictures(on: Boolean) {
        isSecret = on
        protect()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) window.setHideOverlayWindows(on)
        window.decorView.filterTouchesWhenObscured = on
    }

    /** Before Android 13 only this keeps the app out of the list of recent apps, so there it is always on. Later versions have `setRecentsScreenshotEnabled`. */
    private fun isProtected() = !RemoteScreenView.showsInPictures && (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || isSecret || app.lock.isLocked)
    private fun protect() = window.setFlags(if (isProtected()) LayoutParams.FLAG_SECURE else 0, LayoutParams.FLAG_SECURE)

    /** The buttons for home and back stay: hiding them too makes Android cover the first picture with a lesson about it. */
    private fun fillScreen(on: Boolean) = WindowCompat.getInsetsController(window, window.decorView).run {
        systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        isAppearanceLightNavigationBars = !on && !isDark
        if (on) hide(WindowInsetsCompat.Type.statusBars()) else show(WindowInsetsCompat.Type.statusBars())
    }

    /** Inside a computer, keys belong to that computer. Behind the lock, to nobody. */
    private fun toComputer(event: KeyEvent) = lock.isCovering || screen?.key(event) == true
    @SuppressLint("RestrictedApi")   // lint mistakes the activity's own method for androidx.core's
    override fun dispatchKeyEvent(event: KeyEvent): Boolean = toComputer(event) || super.dispatchKeyEvent(event)
}
