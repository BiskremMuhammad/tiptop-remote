package com.biskremer.tiptop.security

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import com.biskremer.tiptop.OpeningProblem
import com.biskremer.tiptop.engine.PlatformException
import com.biskremer.tiptop.engine.SignReason
import com.biskremer.tiptop.engine.SigningKey
import com.biskremer.tiptop.engine.publicKeyFromSpki
import com.biskremer.tiptop.engine.signatureFromDer
import java.security.InvalidAlgorithmParameterException
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** The security chip of this device. Private keys never leave it. */
internal object Chip {
    const val NAME = "AndroidKeyStore"
    val store: KeyStore = KeyStore.getInstance(NAME).apply { load(null) }

    /** In the separate StrongBox chip where there is one. */
    fun newKey(name: String, strongBox: Boolean, more: KeyGenParameterSpec.Builder.() -> Unit) {
        fun make(strongBox: Boolean) = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, NAME).run {
            initialize(
                KeyGenParameterSpec.Builder(name, KeyProperties.PURPOSE_SIGN).setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1")).setDigests(KeyProperties.DIGEST_SHA256)
                    .setIsStrongBoxBacked(strongBox).apply(more).build(),
            )
            generateKeyPair()
        }
        if (strongBox) try { make(true); return } catch (_: StrongBoxUnavailableException) {}
        make(false)
    }

    fun publicKey(name: String): ByteArray =
        store.getCertificate(name)?.publicKey?.encoded?.let(::publicKeyFromSpki) ?: throw OpeningProblem.OwnKey.thrown("the key $name is missing")

    /** Ready to sign once. */
    fun signature(name: String): Signature = Signature.getInstance("SHA256withECDSA").apply { initSign(store.getKey(name, null) as PrivateKey) }

    fun finish(signature: Signature, message: ByteArray): ByteArray {
        signature.update(message)
        return signatureFromDer(signature.sign()) ?: throw OpeningProblem.OwnKey.thrown("it made no valid signature")
    }
}

/** Says which device this is. Signs unattended. */
class DeviceKey : SigningKey {
    init { if (!Chip.store.containsAlias(NAME)) Chip.newKey(NAME, strongBox = false) {} }

    private val public = Chip.publicKey(NAME)
    override fun publicKey() = public
    override fun existingPublicKey() = public
    override suspend fun sign(message: ByteArray, reason: SignReason): ByteArray = withContext(Dispatchers.IO) {
        try { Chip.finish(Chip.signature(NAME), message) } catch (error: Exception) { throw error as? PlatformException ?: OpeningProblem.OwnKey.thrown(error.message) }
    }

    companion object {
        private const val NAME = "device"
        internal val exists get() = Chip.store.containsAlias(NAME)
        internal fun forget() = Chip.store.deleteEntry(NAME)
    }
}

/**
 * Opens computers. The chip itself refuses to sign unless a fingerprint, a face or this device's own PIN was given for this one
 * signature: there is no time in which a second one would work. The prompt is new every time.
 */
class ViewerKey(private val asker: Asker, private val watcher: Watcher) : SigningKey {
    interface Watcher {
        /** The prompt is about to appear, or it is gone again. `reason`: what for. */
        fun asks(isAsking: Boolean, reason: SignReason)
        /** It went away without a yes, and the person should know why. */
        fun refused(why: OpeningProblem, reason: SignReason)
        /** The screen lock was removed, which destroyed the key. Computers know this device by it, so they need the new one: see [lostWords]. */
        fun lost()
        /** What the prompt's own button says. Only before Android 11. */
        val other: String
    }

    init { if (!Chip.store.containsAlias(NAME)) make() }

    private val public = Chip.publicKey(NAME)
    override fun publicKey() = public
    override fun existingPublicKey() = public

    override suspend fun sign(message: ByteArray, reason: SignReason): ByteArray = sign(
        message,
        when (reason) {
            is SignReason.Open -> "Open ${reason.device}"
            is SignReason.Pair -> "Pair with ${reason.device}"
            SignReason.StartAccount -> "Start your account with this device"
            is SignReason.AddDevice -> "Add ${reason.device} to your account"
            is SignReason.RemoveDevice -> "Remove ${reason.device} from your account"
            SignReason.NewRecoveryCode -> "Make a new recovery code"
            SignReason.Join -> "Add this device to your account"
            SignReason.Recover -> "Make this your only device"
            SignReason.DeleteAccount -> "Delete your account"
            is SignReason.TakeOffSignIn -> "Take ${reason.provider.replaceFirstChar(Char::uppercase)} off your account"
            SignReason.SetPin -> "Set your PIN"
            SignReason.ChangePin -> "Change your PIN"
            SignReason.Unattended -> "Tiptop Remote"
        },
        reason,
    )

    /** `title` says what the person is agreeing to. */
    private suspend fun sign(message: ByteArray, title: String, reason: SignReason): ByteArray {
        asker.untilUnlocked()
        val signature = try { Chip.signature(NAME) } catch (_: KeyPermanentlyInvalidatedException) {
            watcher.lost()
            throw OpeningProblem.OwnKey.thrown("the screen lock was removed")
        } catch (error: Exception) { throw OpeningProblem.OwnKey.thrown(error.message) }
        watcher.asks(true, reason)
        return when (val answer = try { asker.ask(signature, title, watcher.other) } finally { watcher.asks(false, reason) }) {
            is Asker.Answer.Yes -> withContext(Dispatchers.IO) {
                try { Chip.finish(answer.signature, message) } catch (error: Exception) { throw error as? PlatformException ?: OpeningProblem.OwnKey.thrown(error.message) }
            }
            is Asker.Answer.No -> { answer.why?.let { watcher.refused(it, reason) }; throw PlatformException.Cancelled() }
        }
    }

    /** Before Android 11 only a fingerprint or face can unlock this key, so without one there is no key. */
    class NoFingerprint : Exception()

    companion object {
        private const val NAME = "viewer"
        /** `hasAccount`: signing in again brings back the computers on it. */
        internal fun lostWords(hasAccount: Boolean) = "This device’s screen lock was changed. " + if (hasAccount) "Sign in again." else "Pair your computers again."

        /** Both keys, so that to everyone else this is a new device. The old one can't open anything any more. */
        fun forget() { Chip.store.deleteEntry(NAME); DeviceKey.forget() }

        /** Before any key is made. The app may have been ended between the two: then the one that is left goes too, and never stands beside a new one. */
        fun finishForgetting() { if (Chip.store.containsAlias(NAME) != DeviceKey.exists) forget() }

        private fun make() = try { newKey() } catch (error: InvalidAlgorithmParameterException) {
            throw if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) NoFingerprint() else error
        }

        private fun newKey() = Chip.newKey(NAME, strongBox = true) {
            setUserAuthenticationRequired(true)
            // Zero seconds: every use needs its own yes.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG or KeyProperties.AUTH_DEVICE_CREDENTIAL)
            else @Suppress("DEPRECATION") setUserAuthenticationValidityDurationSeconds(-1)
            setUnlockedDeviceRequired(true)
        }
    }
}
