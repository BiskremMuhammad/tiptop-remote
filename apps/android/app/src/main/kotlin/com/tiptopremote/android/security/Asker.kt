package com.tiptopremote.android.security

import android.annotation.SuppressLint
import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.hardware.biometrics.BiometricManager.Authenticators
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import java.lang.ref.WeakReference
import java.security.Signature
import kotlin.coroutines.resume
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext

/**
 * Shows the system's prompt for a fingerprint, a face or this device's own PIN. It unlocks one use of one key: the system hands
 * back the same `Signature`, now allowed to sign once. Nothing here remembers a yes.
 */
class Asker {
    private var activity = WeakReference<Activity>(null)

    /** The prompt needs a screen to appear on. */
    fun attach(activity: Activity) { this.activity = WeakReference(activity) }

    sealed interface Answer {
        class Yes(val signature: Signature) : Answer
        /** Dismissed, or it can't be used now. `why` only when the person should know more than that. */
        class No(val why: String? = null) : Answer
    }

    /** Cancelling takes the prompt off the screen. `other`: what the button says where the device's own PIN isn't in the prompt. */
    suspend fun ask(signature: Signature, title: String, other: String): Answer = withContext(Dispatchers.Main) {
        val screen = activity.get() ?: return@withContext Answer.No()
        suspendCancellableCoroutine<Answer> { waiting ->
            fun answer(answer: Answer) { if (waiting.isActive) waiting.resume(answer) }
            val prompt = BiometricPrompt.Builder(screen).setTitle(title).setSubtitle("Tiptop Remote").apply {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) setAllowedAuthenticators(ALLOWED)
                // Before Android 11 a key for a single use can't be unlocked with the device's PIN.
                else setNegativeButton(other, screen.mainExecutor) { _, _ -> answer(Answer.No()) }
                // A face alone would open the computer without the person meaning to.
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) setConfirmationRequired(true)
            }.build()
            val stop = CancellationSignal()
            waiting.invokeOnCancellation { stop.cancel() }
            prompt.authenticate(BiometricPrompt.CryptoObject(signature), stop, screen.mainExecutor, object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) =
                    answer(result.cryptoObject?.signature?.let(Answer::Yes) ?: Answer.No())

                override fun onAuthenticationError(code: Int, message: CharSequence?) = answer(Answer.No(when (code) {
                    BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT, BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT,
                    BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE, BiometricPrompt.BIOMETRIC_ERROR_UNABLE_TO_PROCESS -> message?.toString()
                    else -> null
                }))
            })
        }
    }

    companion object {
        /** What may unlock the viewer key. The key itself says the same: see [ViewerKey]. */
        @SuppressLint("InlinedApi")   // only used from Android 11
        const val ALLOWED = Authenticators.BIOMETRIC_STRONG or Authenticators.DEVICE_CREDENTIAL

        fun hasScreenLock(context: Context) = context.getSystemService(KeyguardManager::class.java).isDeviceSecure
    }
}
