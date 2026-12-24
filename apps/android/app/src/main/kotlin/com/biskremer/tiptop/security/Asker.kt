package com.biskremer.tiptop.security

import android.annotation.SuppressLint
import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.hardware.biometrics.BiometricManager.Authenticators
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import java.lang.ref.WeakReference
import java.security.Signature
import kotlin.coroutines.resume
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext

/**
 * Shows the system's prompt for a fingerprint, a face or this device's own PIN. It unlocks one use of one key: the system hands
 * back the same `Signature`, now allowed to sign once. Nothing here remembers a yes.
 */
class Asker(val questions: OwnQuestions = OwnQuestions()) {
    private var activity = WeakReference<Activity>(null)
    /** Behind the app's lock nothing is asked, and so nothing is opened or approved. */
    var untilUnlocked: suspend () -> Unit = {}
    /** Android's own page for the device's PIN. Only before Android 11. */
    var openPasscodePage: ((Intent) -> Unit)? = null
    private var passcode: CompletableDeferred<Boolean>? = null

    /** The prompt needs a screen to appear on. */
    fun attach(activity: Activity) { this.activity = WeakReference(activity) }

    sealed interface Answer {
        class Yes(val signature: Signature) : Answer
        /** Dismissed, or it can't be used now. `why` only when the person should know more than that. */
        class No(val why: String? = null) : Answer
    }

    /** Cancelling takes the prompt off the screen. `other`: what the button says where the device's own PIN isn't in the prompt. */
    suspend fun ask(signature: Signature, title: String, other: String): Answer = withContext(Dispatchers.Main) {
        inFront { askNow(signature, title, other) }
    }

    /** For every window of the system that the app opens by itself: after the unlock, and the app stays visible under it. */
    suspend fun <T> inFront(question: suspend () -> T): T {
        untilUnlocked()
        return questions.during(question)
    }

    private suspend fun askNow(signature: Signature, title: String, other: String): Answer {
        val screen = activity.get() ?: return Answer.No()
        return suspendCancellableCoroutine { waiting ->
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

    // MARK: The app's own lock

    /**
     * The fingerprint or face, and after it our PIN if `offersPin`. The device's own PIN when there is none of ours, or no fingerprint or face.
     * `ownPage`: see [LockKeeper.Phone.ask].
     */
    suspend fun unlock(offersPin: Boolean, ownPage: () -> Boolean): AppLock.Answer = withContext(Dispatchers.Main) {
        val screen = activity.get() ?: return@withContext AppLock.Answer.Failed
        if (!hasScreenLock(screen)) return@withContext AppLock.Answer.Impossible
        val isNew = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R
        if (offersPin || !isNew) unlockPrompt(screen, false, offersPin)?.let { return@withContext it }
        // Some versions show the device's PIN on a page of its own.
        if (!ownPage()) return@withContext AppLock.Answer.Failed
        if (isNew) unlockPrompt(screen, true, false) ?: AppLock.Answer.Failed else askOnPasscodePage(screen)
    }

    /** Null when a fingerprint or face can't be used now, or the person wants the device's PIN instead. */
    private suspend fun unlockPrompt(screen: Activity, takesPasscode: Boolean, offersPin: Boolean): AppLock.Answer? = suspendCancellableCoroutine { waiting ->
        fun answer(answer: AppLock.Answer?) { if (waiting.isActive) waiting.resume(answer) }
        val prompt = BiometricPrompt.Builder(screen).setTitle("Unlock Tiptop").apply {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) setAllowedAuthenticators(if (takesPasscode) ALLOWED else Authenticators.BIOMETRIC_STRONG)
            if (!takesPasscode) setNegativeButton(if (offersPin) "Use PIN" else "Use screen lock", screen.mainExecutor) { _, _ -> answer(if (offersPin) AppLock.Answer.UsePin else null) }
            // This opens only the app, so looking at it is enough.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) setConfirmationRequired(false)
        }.build()
        val stop = CancellationSignal()
        waiting.invokeOnCancellation { stop.cancel() }
        prompt.authenticate(stop, screen.mainExecutor, object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) = answer(AppLock.Answer.Yes)
            override fun onAuthenticationError(code: Int, message: CharSequence?) = answer(unlockError(code))
        })
    }

    private suspend fun askOnPasscodePage(screen: Activity): AppLock.Answer {
        val open = openPasscodePage ?: return AppLock.Answer.Failed
        @Suppress("DEPRECATION")   // the only way before Android 11
        val page = screen.getSystemService(KeyguardManager::class.java).createConfirmDeviceCredentialIntent("Unlock Tiptop", null) ?: return AppLock.Answer.Impossible
        val waiting = CompletableDeferred<Boolean>().also { passcode = it }
        open(page)
        return try { if (waiting.await()) AppLock.Answer.Yes else AppLock.Answer.Cancelled } finally { passcode = null }
    }
    fun passcodeAnswered(isRight: Boolean) { passcode?.complete(isRight) }

    companion object {
        /** Null: a fingerprint or face can't be used now, so the device's PIN is next. */
        fun unlockError(code: Int): AppLock.Answer? = when (code) {
            BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT, BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT, BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS,
            BiometricPrompt.BIOMETRIC_ERROR_HW_NOT_PRESENT, BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE, SECURITY_UPDATE_REQUIRED -> null
            BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED, BiometricPrompt.BIOMETRIC_ERROR_TIMEOUT -> AppLock.Answer.Cancelled
            BiometricPrompt.BIOMETRIC_ERROR_CANCELED -> AppLock.Answer.TakenAway
            BiometricPrompt.BIOMETRIC_ERROR_NO_DEVICE_CREDENTIAL -> AppLock.Answer.Impossible
            else -> AppLock.Answer.Failed
        }
        /** The sensor may not be trusted until the system is updated. Android sends it but has no public name for it. */
        private const val SECURITY_UPDATE_REQUIRED = 15

        /** What may unlock the viewer key. The key itself says the same: see [ViewerKey]. */
        @SuppressLint("InlinedApi")   // only used from Android 11
        const val ALLOWED = Authenticators.BIOMETRIC_STRONG or Authenticators.DEVICE_CREDENTIAL

        fun hasScreenLock(context: Context) = context.getSystemService(KeyguardManager::class.java).isDeviceSecure
    }
}
