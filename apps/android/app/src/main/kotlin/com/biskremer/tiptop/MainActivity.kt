package com.biskremer.tiptop

import android.Manifest
import android.annotation.SuppressLint
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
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
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.graphics.toArgb
import androidx.core.net.toUri
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.biskremer.tiptop.account.SignIn
import com.biskremer.tiptop.screen.Picked
import com.biskremer.tiptop.screen.RemoteScreenView
import com.biskremer.tiptop.screen.SharedFiles
import com.biskremer.tiptop.ui.CannotStart
import com.biskremer.tiptop.ui.MainView
import com.biskremer.tiptop.ui.TiptopTheme
import com.biskremer.tiptop.ui.isDark

class MainActivity : ComponentActivity() {
    private val app get() = application as TiptopApp
    private var screen: RemoteScreenView? = null
    private var isOnScreen = false
    private var isDark = false
    /** Only asked for when the person taps Allow, or on the first start. */
    private val askForNetwork = registerForActivityResult(ActivityResultContracts.RequestPermission()) { app.model?.cameBack(this) }
    private val pickFiles = registerForActivityResult(OpenFiles()) { files -> app.model?.viewer?.send(files.map { Picked(applicationContext, it) }) }
    /** Only up to Android 10. Since then an app may put files in Downloads, and touch only its own there. */
    private val askForStorage = registerForActivityResult(ActivityResultContracts.RequestPermission()) { if (it) toSave?.let { what -> app.model?.viewer?.session?.files?.save(what) }; toSave = null }
    /** What the button said when it was tapped. */
    private var toSave: SharedFiles.Copied? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        app.asker.attach(this)
        isLink(intent)
        setContent {
            val start = app.start
            val dark = isDark((start as? TiptopApp.Start.Ready)?.model?.settings?.appearance ?: "auto")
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
                    is TiptopApp.Start.Failed -> CannotStart("Tiptop can’t start", start.why, "Try again") { app.begin(intent, ready = ::ready) }
                    is TiptopApp.Start.Ready -> {
                        MainView(start.model, ::allowNetwork, ::sendFiles, ::saveFiles, secret = ::keepOutOfPictures, full = ::fillScreen) { screen = it }
                        LaunchedEffect(start) { if (start.model.isBlocked) Finder.PERMISSION?.let(askForNetwork::launch) }
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (isLink(intent)) return
        setIntent(intent)
        app.begin(intent)
    }

    /** The way back from Apple's page. It only ever answers a sign-in that waits for it. */
    private fun isLink(intent: Intent): Boolean {
        if (intent.action != Intent.ACTION_VIEW) return false
        intent.dataString?.let { SignIn.apple?.came(it) }
        return true
    }

    override fun onStart() {
        super.onStart()
        isOnScreen = true
        app.asker.attach(this)
        val running = app.model
        if (running != null) ready(running) else app.begin(intent, ready = ::ready)
    }

    private fun ready(model: AppModel) { if (isOnScreen) model.cameBack(this) }

    /** Not visible any more: another app, the home screen, or the screen went off. */
    override fun onStop() {
        super.onStop()
        isOnScreen = false
        app.model?.wentAway()
    }

    /** Android asks once or twice. After that only its settings can change the answer. */
    private fun allowNetwork() {
        val permission = Finder.PERMISSION ?: return
        if (shouldShowRequestPermissionRationale(permission)) askForNetwork.launch(permission)
        else startActivity(Intent(ACTION_APPLICATION_DETAILS_SETTINGS, "package:$packageName".toUri()))
    }

    private fun sendFiles() {
        app.model?.viewer?.willPick()
        try { pickFiles.launch(arrayOf("*/*")) } catch (_: ActivityNotFoundException) {}
    }

    private fun saveFiles(what: SharedFiles.Copied) {
        val permission = Manifest.permission.WRITE_EXTERNAL_STORAGE
        if (Build.VERSION.SDK_INT <= 29 && checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) { toSave = what; askForStorage.launch(permission) }
        else app.model?.viewer?.session?.files?.save(what)
    }

    /** Without what is only a link to something, such as a contact. */
    private class OpenFiles : ActivityResultContracts.OpenMultipleDocuments() {
        override fun createIntent(context: Context, input: Array<String>) = super.createIntent(context, input).addCategory(Intent.CATEGORY_OPENABLE)
    }

    /** Screenshots, recordings and the list of recent apps get nothing, and no other app may draw over it. */
    private fun keepOutOfPictures(on: Boolean) {
        val hide = on && !RemoteScreenView.showsInPictures
        if (hide) window.addFlags(LayoutParams.FLAG_SECURE) else window.clearFlags(LayoutParams.FLAG_SECURE)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) window.setHideOverlayWindows(on)
        window.decorView.filterTouchesWhenObscured = on
    }

    /** The buttons for home and back stay: hiding them too makes Android cover the first picture with a lesson about it. */
    private fun fillScreen(on: Boolean) = WindowCompat.getInsetsController(window, window.decorView).run {
        systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        isAppearanceLightNavigationBars = !on && !isDark
        if (on) hide(WindowInsetsCompat.Type.statusBars()) else show(WindowInsetsCompat.Type.statusBars())
    }

    /** Inside a computer, keys belong to that computer. */
    @SuppressLint("RestrictedApi")   // lint mistakes the activity's own method for androidx.core's
    override fun dispatchKeyEvent(event: KeyEvent): Boolean = screen?.key(event) == true || super.dispatchKeyEvent(event)
}
