package com.biskremer.tiptop.account

import android.app.Activity
import androidx.credentials.CredentialManager
import androidx.credentials.GetCredentialRequest
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.NoCredentialException
import com.google.android.libraries.identity.googleid.GetSignInWithGoogleOption
import com.google.android.libraries.identity.googleid.GoogleIdTokenCredential
import com.biskremer.tiptop.BuildConfig
import com.biskremer.tiptop.TiptopApp
import com.biskremer.tiptop.engine.isLocalServer
import com.biskremer.tiptop.engine.testIdToken
import kotlinx.coroutines.CancellationException

/** What this copy of the app was built to sign in with. */
object SignIn {
    val google: String? = BuildConfig.GOOGLE_CLIENT.ifEmpty { null }

    /** A development server on this device or this network, and a debug build without Google. Never in a copy anyone else gets. */
    val test: Boolean get() = BuildConfig.DEBUG && google == null && isLocalServer(BuildConfig.SERVER)

    /** The system's own sheet. The token only counts for this one `nonce`. */
    fun google(activity: Activity, client: String) = Account.Provider("google") { nonce ->
        val request = GetCredentialRequest.Builder().addCredentialOption(GetSignInWithGoogleOption.Builder(client).setNonce(nonce).build()).build()
        try {
            val answer = (activity.application as TiptopApp).asker.questions.during { CredentialManager.create(activity).getCredential(activity, request) }
            GoogleIdTokenCredential.createFrom(answer.credential.data).idToken
        } catch (_: GetCredentialCancellationException) { throw CancellationException("The person closed it") }
        catch (_: NoCredentialException) { throw IllegalStateException("There is no Google account on this device. Add one in its settings, then try again.") }
    }

    fun test(name: String) = Account.Provider("test") { nonce -> testIdToken(name, nonce) }
}
