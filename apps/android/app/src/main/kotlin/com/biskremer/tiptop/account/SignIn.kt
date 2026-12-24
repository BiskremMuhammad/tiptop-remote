package com.biskremer.tiptop.account

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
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

    /** In the person's own browser and in a task of its own, never in an app that claims Apple's address. */
    fun openPage(activity: Activity, page: String) = try {
        activity.startActivity(Intent(Intent.ACTION_VIEW, page.toUri()).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).apply {
            selector = Intent(Intent.ACTION_VIEW, Uri.fromParts("https", "", null)).addCategory(Intent.CATEGORY_BROWSABLE)
        })
    } catch (_: ActivityNotFoundException) {
        throw AppleInBrowser.NoBrowser("This ${if (activity.resources.configuration.smallestScreenWidthDp >= 600) "tablet" else "phone"} has no browser. Try another way.")
    }

    /** A development server on this device or this network, and a debug build without Google. Never in a copy anyone else gets. */
    val test: Boolean get() = BuildConfig.DEBUG && google == null && isLocalServer(BuildConfig.SERVER)

    /** The system's own sheet. The token only counts for this one `nonce`. */
    fun google(activity: Activity, client: String) = Account.Provider("google") { nonce ->
        val request = GetCredentialRequest.Builder().addCredentialOption(GetSignInWithGoogleOption.Builder(client).setNonce(nonce).build()).build()
        try {
            val answer = (activity.application as TiptopApp).asker.inFront { CredentialManager.create(activity).getCredential(activity, request) }
            GoogleIdTokenCredential.createFrom(answer.credential.data).idToken
        } catch (_: GetCredentialCancellationException) { throw CancellationException("The person closed it") }
        catch (_: NoCredentialException) { throw IllegalStateException("There is no Google account on this device. Add one in its settings, then try again.") }
    }

    fun test(name: String) = Account.Provider("test") { nonce -> testIdToken(name, nonce) }
}
