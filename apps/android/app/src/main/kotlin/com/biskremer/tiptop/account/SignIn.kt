package com.biskremer.tiptop.account

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.verify.domain.DomainVerificationManager
import android.content.pm.verify.domain.DomainVerificationUserState
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.annotation.RequiresApi
import androidx.core.net.toUri
import androidx.credentials.CredentialManager
import androidx.credentials.GetCredentialRequest
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.NoCredentialException
import com.google.android.libraries.identity.googleid.GetSignInWithGoogleOption
import com.google.android.libraries.identity.googleid.GoogleIdTokenCredential
import com.biskremer.tiptop.BuildConfig
import com.biskremer.tiptop.TiptopApp
import com.biskremer.tiptop.engine.isAppleAnswer
import com.biskremer.tiptop.engine.isLocalServer
import com.biskremer.tiptop.engine.testIdToken
import kotlinx.coroutines.CancellationException

/** What this copy of the app was built to sign in with. */
object SignIn {
    val google: String? = BuildConfig.GOOGLE_CLIENT.ifEmpty { null }

    /** Null when this copy was built without it. The server must know it too. */
    val apple: AppleInBrowser? = if (BuildConfig.APPLE) AppleInBrowser(isAnswer = ::isAppleAnswer) else null

    fun openPage(activity: Activity, page: String) {
        if (!showsPage(activity, page)) throw AppleInBrowser.NoBrowser("This ${if (activity.resources.configuration.smallestScreenWidthDp >= 600) "tablet" else "phone"} has no browser. Try another way.")
    }

    /** In the person's own browser and in a task of its own, never in an app that claims the address, unless it `mayBeApp`. False when nothing can open it. */
    fun showsPage(activity: Activity, page: String, mayBeApp: Boolean = false) = try {
        activity.startActivity(Intent(Intent.ACTION_VIEW, page.toUri()).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).apply {
            if (!mayBeApp) selector = Intent(Intent.ACTION_VIEW, Uri.fromParts("https", "", null)).addCategory(Intent.CATEGORY_BROWSABLE)
        })
        true
    } catch (_: ActivityNotFoundException) { false }

    /** Whether Android gives our link to this app. If not, the way back would end in the browser. Before Android 12 nobody can ask. */
    fun getsLinks(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        val state = context.getSystemService(DomainVerificationManager::class.java).getDomainVerificationUserState(context.packageName) ?: return false
        return getsLinks(state.isLinkHandlingAllowed, state.hostToStateMap[BuildConfig.SERVER.toUri().host])
    }

    /** `state`: null when Android doesn't know the address at all. */
    @RequiresApi(Build.VERSION_CODES.S)
    internal fun getsLinks(isAllowed: Boolean, state: Int?) = isAllowed && (state == DomainVerificationUserState.DOMAIN_STATE_VERIFIED || state == DomainVerificationUserState.DOMAIN_STATE_SELECTED)

    /** Where the person can change that. Not every device has that page. The app's own leads there too. */
    @RequiresApi(Build.VERSION_CODES.S)
    fun openLinkSettings(activity: Activity) = openFirst(listOf(Settings.ACTION_APP_OPEN_BY_DEFAULT_SETTINGS, Settings.ACTION_APPLICATION_DETAILS_SETTINGS)) {
        activity.startActivity(Intent(it, "package:${activity.packageName}".toUri()))
    }

    /** The first of these pages that the device has, or none. */
    internal fun openFirst(pages: List<String>, open: (String) -> Unit) = pages.any { try { open(it); true } catch (_: ActivityNotFoundException) { false } }

    /** A development server on this device or this network, and a debug build without Google. Never in a copy anyone else gets. */
    val test: Boolean get() = BuildConfig.DEBUG && google == null && isLocalServer(BuildConfig.SERVER)

    /** The system's own sheet. The token only counts for this one `nonce`. */
    fun google(activity: Activity, client: String) = Account.Provider("google") { nonce ->
        val request = GetCredentialRequest.Builder().addCredentialOption(GetSignInWithGoogleOption.Builder(client).setNonce(nonce).build()).build()
        try {
            val answer = (activity.application as TiptopApp).asker.inFront { CredentialManager.create(activity).getCredential(activity, request) }
            GoogleIdTokenCredential.createFrom(answer.credential.data).idToken
        } catch (_: GetCredentialCancellationException) { throw CancellationException("The person closed it") }
        catch (_: NoCredentialException) { throw Told("There is no Google account on this device. Add one in its settings, then try again.") }
    }

    fun test(name: String) = Account.Provider("test") { nonce -> testIdToken(name, nonce) }
}
