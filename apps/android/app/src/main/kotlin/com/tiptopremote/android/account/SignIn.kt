package com.tiptopremote.android.account

import android.app.Activity
import androidx.credentials.CredentialManager
import androidx.credentials.GetCredentialRequest
import androidx.credentials.exceptions.GetCredentialCancellationException
import com.google.android.libraries.identity.googleid.GetSignInWithGoogleOption
import com.google.android.libraries.identity.googleid.GoogleIdTokenCredential
import com.tiptopremote.android.BuildConfig
import java.net.InetAddress
import java.net.URI
import kotlinx.coroutines.CancellationException
import org.json.JSONObject

/** What this copy of the app was built to sign in with. */
object SignIn {
    val google: String? = BuildConfig.GOOGLE_CLIENT.ifEmpty { null }

    /** A development server on this device or this network, and a debug build. Never in a copy anyone else gets. */
    val test: Boolean get() = BuildConfig.DEBUG && isPrivate(BuildConfig.SERVER)

    /** The system's own sheet. The token only counts for this one `nonce`. */
    fun google(activity: Activity, client: String) = Account.Provider("google") { nonce ->
        val request = GetCredentialRequest.Builder().addCredentialOption(GetSignInWithGoogleOption.Builder(client).setNonce(nonce).build()).build()
        try {
            GoogleIdTokenCredential.createFrom(CredentialManager.create(activity).getCredential(activity, request).credential.data).idToken
        } catch (_: GetCredentialCancellationException) { throw CancellationException("The person closed it") }
    }

    fun test(name: String) = Account.Provider("test") { nonce -> JSONObject().put("sub", name).put("nonce", nonce).toString() }

    internal fun isPrivate(server: String): Boolean {
        val host = runCatching { URI(server).host }.getOrNull() ?: return false
        if (host == "localhost") return true
        // Only a number: a name could lead anywhere, and looking it up would already ask the network.
        if (!host.matches(Regex("[0-9.]+|\\[[0-9a-fA-F:]+]"))) return false
        return InetAddress.getByName(host.trim('[', ']')).run { isLoopbackAddress || isSiteLocalAddress || isLinkLocalAddress }
    }
}
