package com.biskremer.tiptop.account

/**
 * Signing in, adding devices and keeping the list of them: the names and states of `AccountService` in Swift. It decides which devices
 * are the owner's. It never opens one: that still takes a fingerprint, a face or the PIN, every time.
 *
 * Implementations keep these values in Compose state, so the screens follow them.
 */
interface Account {
    sealed interface Phase {
        data object SignedOut : Phase
        data object Working : Phase
        /** Signed in, but a device already on the account must say yes. There is no code until someone looks at the request there. */
        data class Waiting(val code: String?) : Phase
        data object Active : Phase
    }

    /** `ownName` is what it calls itself, which is signed. */
    data class Device(val id: String, val name: String, val ownName: String, val platform: String, val look: String?, val isThis: Boolean, val isOnline: Boolean, val isHosting: Boolean, val lastSeen: Long?) {
        /** For questions where a wrong name could do harm. */
        val fullName get() = if (name == ownName) name else "$name ($ownName)"
        val canBeOpened get() = platform != "ios" && platform != "android"
    }

    /** Someone signed in on a new device and wants to be added. Name and code come once the person here chose to look. */
    data class Request(val id: String, val platform: String, val name: String?, val code: String?)

    /** How the app asks Google who this is. Returns the ID token made for `nonce`. */
    class Provider(val id: String, val ask: suspend (nonce: String) -> String)

    /** One way to sign in to the account. `made`: with it the account was started, and it stays. */
    data class Way(val provider: String, val made: Boolean)

    val phase: Phase
    val devices: List<Device>
    val request: Request?
    /** The person here has said that the codes are the same. Now the other device has to say yes. */
    val hasAgreed: Boolean
    /** This device still waits, but nobody can add it any more. The recovery code still works, and `askAgain` makes a new request. */
    val requestEnded: Boolean
    /** With `requestEnded`: no other device can say yes, so asking again doesn't help. Only the recovery code does. */
    val needsRecoveryCode: Boolean
    /** After a request ended: it isn't known yet that this device is off the account's list. It goes on trying. */
    val mayBeListed: Boolean
    /** `approve` runs, from the yes to its end. A no may come too late then. */
    val isAdding: Boolean
    /** This device asks its owner something right now. Leaving can wait until they answered. */
    val isOwnerAsked: Boolean
    /** Five groups of five characters, set once, right after it is made. Forgotten when the person says they saved it. */
    val recoveryCode: List<String>?
    /** Nobody saved the code that works now, and it can't be shown again. */
    val needsNewRecoveryCode: Boolean
    /** Who signed in, as the provider named them. */
    val person: String?
    /** The owner's name and picture, the same on all their devices. */
    val name: String?
    val photo: ByteArray?
    val isConnected: Boolean
    /** When the list of devices was last checked, in milliseconds since 1970. */
    val lastChecked: Long?
    val isOnlyDevice: Boolean
    val problem: String?
    /** The kind of `problem`. */
    val trouble: Trouble?
    /** "apple" or "google", since the app was started. */
    val signedInWith: String?
    /** While this device waits: the person may say that this isn't their account. The server decides that. */
    val canStartOwn: Boolean
    val own: StartingOwn
    /** The other account had added this device and knows its keys, so nothing goes on with them. Null: that isn't so. */
    val hasLeft: Left?
    /** Both keys and every computer paired by hand go for good, and the app begins again. Then `own` goes on. */
    fun renewKeys()
    fun problemSeen()

    suspend fun signIn(provider: Provider)
    /** `open` shows a page in the browser. */
    suspend fun signInWithApple(browser: AppleInBrowser, open: (String) -> Unit)
    /** Leaves the account that this device waits at for one of their own. They sign in once more, in the way they came with. */
    suspend fun startOwn(provider: Provider)
    suspend fun startOwnWithApple(browser: AppleInBrowser, open: (String) -> Unit)
    /** The person says the other device shows the same code. Asks for the owner of this device. False when it didn't come to that, so that they can try again. */
    suspend fun codesMatch(): Boolean
    /** The person here says no to this request. This device stays signed in. */
    fun refuse()
    /** A new request with a new code, after the last one ended. Nobody has to sign in again for it. */
    suspend fun askAgain()
    /** Signs out. Also stops a sign-in that isn't done yet. */
    fun cancelJoining()
    /** Whether what was typed can be a recovery code at all. */
    fun isRecoveryCode(typed: String): Boolean
    /** Every other device is lost: the code makes this the only one on the account. */
    suspend fun recover(code: String)

    suspend fun look(request: Request)
    suspend fun approve()
    fun decline(request: Request)

    /** An empty name takes it away. */
    suspend fun rename(name: String)
    /** From `ProfilePhoto.make`. Null takes it away. */
    suspend fun setPhoto(photo: ByteArray?)
    /** On all the owner's devices. An empty name gives it back its own. */
    suspend fun rename(device: String, name: String)

    suspend fun remove(device: Device)
    suspend fun newRecoveryCode()
    fun recoveryCodeSaved()
    /** Null when it can't be known now. Empty from an older server. */
    suspend fun signIns(): List<Way>?
    /** Nobody gets to this account by it any more. Asks for the owner of this device, every time. */
    suspend fun takeOffSignIn(provider: String): Boolean
    suspend fun signOut()
    suspend fun deleteAccount()

    /** While the app is on screen it hears about changes. */
    fun resume()
    fun pause()
}
