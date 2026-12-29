package com.biskremer.tiptop.account

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.biskremer.tiptop.BuildConfig
import com.biskremer.tiptop.OpeningProblem
import com.biskremer.tiptop.engine.AccountEvents
import com.biskremer.tiptop.engine.AccountPhase
import com.biskremer.tiptop.engine.AccountProblem
import com.biskremer.tiptop.engine.AccountService
import com.biskremer.tiptop.engine.AppleBrowser
import com.biskremer.tiptop.engine.AppleWay
import com.biskremer.tiptop.engine.DevicePlatform
import com.biskremer.tiptop.engine.IdTokens
import com.biskremer.tiptop.engine.PlatformException
import com.biskremer.tiptop.engine.PushAnswer
import com.biskremer.tiptop.engine.Tiptop
import com.biskremer.tiptop.notices.NoticeAccount
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** The engine's account, for the screens. `changed` is called on the main thread. */
class EngineAccount(
    context: Context, private val tiptop: Tiptop, server: String, private val scope: CoroutineScope, asNew: AsNew?,
    /** Both keys have to go, and everything that was made with them. */
    private val renew: (AsNew) -> Unit, private val changed: () -> Unit,
) : Account, NoticeAccount {
    /** The engine may already call while this is still being made, on another thread. */
    @Volatile private var isMade = false
    private val service: AccountService = tiptop.account(server, DevicePlatform.ANDROID, null, BuildConfig.VERSION_NAME, BuildConfig.VERSION_CODE.toULong(), object : AccountEvents {
        override fun changed() { if (isMade) scope.launch(Dispatchers.Main.immediate) { read() } }
    })
    private var state by mutableStateOf(service.state())
    override val own = StartingOwn(asNew)
    /** Waiting ends with the app, and so does this. */
    override var signedInWith by mutableStateOf(asNew?.provider); private set
    init { isMade = true }

    /** On the main thread. */
    fun read() {
        state = service.state()
        own.phaseIs(phase)
        if (state.isOwnerAsked) own.ownerAsked()
        changed()
    }

    override val phase get() = when (val phase = state.phase) {
        AccountPhase.SignedOut -> Account.Phase.SignedOut
        AccountPhase.Working -> Account.Phase.Working
        is AccountPhase.Waiting -> Account.Phase.Waiting(phase.code)
        AccountPhase.Active -> Account.Phase.Active
    }
    override val devices get() = state.devices.map { Account.Device(it.id, it.name, it.ownName, it.platform.name.lowercase(), it.look, it.isThis, it.isOnline, it.isHosting, it.lastSeen) }
    override val request get() = state.request?.let { Account.Request(it.id, it.platform, it.name, it.code) }
    override val requestEnded get() = state.requestEnded
    override val needsRecoveryCode get() = state.endReason == AccountProblem.NeedsRecoveryCode
    override val hasAgreed get() = state.hasAgreed
    override val mayBeListed get() = state.mayBeListed
    override val isAdding get() = state.isAdding
    override val isOwnerAsked get() = state.isOwnerAsked
    override val recoveryCode get() = state.recoveryCode
    override val needsNewRecoveryCode get() = state.isRecoveryCodeUnsaved && state.recoveryCode == null
    override val person get() = state.person
    override val name get() = state.name
    override val photo get() = state.photo
    override val isConnected get() = state.isConnected
    override val lastChecked get() = state.lastChecked
    override val isOnlyDevice get() = state.devices.size == 1
    override val problem get() = if (isNotSaved) OpeningProblem.NotSaved.words else state.problem?.let(::explain)
    override val trouble get() = if (isNotSaved) Trouble.Known else when (state.problem) {
        null -> null
        AccountProblem.MadeAccount -> Trouble.MadeAccount
        AccountProblem.NoAccountHere -> Trouble.NoNewAccounts
        AccountProblem.SameAccount -> Trouble.NotDone
        AccountProblem.Busy, AccountProblem.SignInFailed -> Trouble.Refused
        AccountProblem.Offline, is AccountProblem.Device -> Trouble.Known
        else -> Trouble.Other
    }
    /** With `needsNewKeys` they may have gone back, and the page still has to be there for them. */
    override val canStartOwn get() = state.canStartOwn || state.needsNewKeys != null
    override val hasLeft get() = own.asNew?.let { if (it.hadPairs) Left.PairsGone else Left.NoPairs }
        ?: state.needsNewKeys?.let { if (hasPairs) Left.PairsStay else Left.NoPairs }
    private val hasPairs get() = tiptop.hosts().any { !it.fromAccount }
    private var isNotSaved by mutableStateOf(false)
    override fun renewKeys() {
        val notMine = state.needsNewKeys ?: return
        val provider = signedInWith ?: return
        if (!own.isOpen || !own.canLeave) return
        val hadPairs = hasPairs
        // Nothing may still work for the other account from here on.
        pause()
        // They know this device by its old key. While they are still on the list the keys stay too, and this account goes on.
        isNotSaved = try { tiptop.forgetPairings(); false } catch (_: Exception) { true }
        if (isNotSaved) return resume()
        own.renews()
        renew(AsNew(notMine, provider, hadPairs))
    }
    /** Read right away, or the page shows the message for a moment when the card closes. */
    override fun problemSeen() { isNotSaved = false; service.problemSeen(); read() }

    /** The same words as on the Mac. */
    private fun explain(problem: AccountProblem) = when (problem) {
        AccountProblem.UntrustedList -> "The list of your devices doesn’t add up, so nothing was changed. If you didn’t expect this, remove devices you don’t know."
        AccountProblem.NeedsUpdate -> "Another of your devices runs a newer Tiptop. Update this one."
        AccountProblem.NotOnAccount -> "This device isn’t on your account any more. Sign in again to add it."
        AccountProblem.SignInFailed -> "Signing in didn’t work. Try again."
        AccountProblem.Declined -> "The request was declined, so this device was not added."
        AccountProblem.Expired -> "That took too long. Try again."
        AccountProblem.WrongRecoveryCode -> "That recovery code isn’t right. Check it and try again."
        AccountProblem.OnlyDevice -> "This is now your only device. Signing out deletes your account."
        AccountProblem.NeedsRecoveryCode -> "Use your recovery code."
        AccountProblem.Busy -> "Too many tries. Wait a minute, then try again."
        AccountProblem.Offline -> "Can’t reach the Tiptop server. Check your internet connection."
        AccountProblem.NoAppleHere -> "Signing in with Apple doesn’t work here yet. Try another way."
        AccountProblem.NoAccountHere -> "New accounts aren’t open yet. Have one? Sign in as you did before."
        AccountProblem.MadeAccount -> "This account was made with that sign-in, so the two stay together."
        AccountProblem.SameAccount -> "That didn’t work. Nothing was changed."
        is AccountProblem.Server -> "The Tiptop server had a problem. Try again in a moment."
        is AccountProblem.Device -> Told.words(problem.why)
    }

    override suspend fun signIn(provider: Account.Provider) { signedInWith = provider.id; service.signIn(provider.id, tokens(provider)) }
    override suspend fun signInWithApple(browser: AppleInBrowser, open: (String) -> Unit) { signedInWith = "apple"; service.signInWithApple(AppleWay.Android, pages(browser, open)) }
    override suspend fun startOwn(provider: Account.Provider) = startOwn { own.asNew?.let { service.startOwnAsNew(it.notMine, provider.id, tokens(provider)) } ?: service.startOwn(provider.id, tokens(provider)) }
    override suspend fun startOwnWithApple(browser: AppleInBrowser, open: (String) -> Unit) = startOwn {
        own.asNew?.let { service.startOwnAsNewWithApple(it.notMine, AppleWay.Android, pages(browser, open)) } ?: service.startOwnWithApple(AppleWay.Android, pages(browser, open))
    }
    /** It goes on when the page that began it is gone. */
    private suspend fun startOwn(work: suspend () -> Unit) = scope.launch(Dispatchers.Main.immediate) { own.run({ trouble }) { work(); read() } }.join()

    private fun tokens(provider: Account.Provider) = object : IdTokens {
        override suspend fun ask(nonce: String) = answer { provider.ask(nonce).also { own.answered() } }
    }
    private fun pages(browser: AppleInBrowser, open: (String) -> Unit) = object : AppleBrowser {
        override suspend fun ask(page: String, state: String) = answer { browser.ask(page, state, open).also { own.answered() } }
    }
    /** In the words of the engine. */
    private suspend fun answer(ask: suspend () -> String): String = withContext(Dispatchers.Main) {
        try { ask() } catch (_: CancellationException) { throw PlatformException.Cancelled() } catch (told: Told) { throw told.thrown() } catch (_: Exception) { throw Told(explain(AccountProblem.SignInFailed)).thrown() }
    }
    override suspend fun codesMatch() = service.codesMatch()
    override fun refuse() = service.refuse()
    override suspend fun askAgain() = service.askAgain()
    override fun cancelJoining() = service.cancelJoining()
    override fun isRecoveryCode(typed: String) = com.biskremer.tiptop.engine.isRecoveryCode(typed)
    override suspend fun recover(code: String) = service.recover(code)

    override suspend fun look(request: Account.Request) = service.look(request.id)
    override suspend fun approve() = service.approve()
    override fun decline(request: Account.Request) = service.decline(request.id)

    override suspend fun rename(name: String) = service.setName(name)
    override suspend fun setPhoto(photo: ByteArray?) = service.setPhoto(photo)
    override suspend fun rename(device: String, name: String) = service.renameDevice(device, name)

    override suspend fun remove(device: Account.Device) = service.remove(device.id)
    override suspend fun newRecoveryCode() = service.newRecoveryCode()
    override fun recoveryCodeSaved() = service.recoveryCodeSaved()
    override suspend fun signIns() = service.signIns()?.map { Account.Way(it.provider, it.made) }.also { read() }
    override suspend fun takeOffSignIn(provider: String) = service.takeOffSignIn(provider).also { read() }
    override suspend fun signOut() = leaving { service.signOut() }
    /** What has to be done first, while this device is still on the account. */
    var leaving: suspend (goes: suspend () -> Unit) -> Unit = { it() }
    override suspend fun deleteAccount() = service.deleteAccount()

    // MARK: Notifications

    override val isActive get() = phase == Account.Phase.Active
    override val stay get() = state.stay.toLong()
    override val requestId get() = state.request?.id
    override val lastLooked get() = state.lastLooked
    override fun lookAgain() = service.lookAgain()
    override suspend fun setAddress(address: String) = answer(service.setPush(address))
    override suspend fun dropAddress() = answer(service.unsetPush())
    private fun answer(said: PushAnswer) = when (said) { PushAnswer.YES -> NoticeAccount.Answer.Yes; PushAnswer.NOT_HERE -> NoticeAccount.Answer.NotHere; PushAnswer.FAILED -> NoticeAccount.Answer.Failed }

    // MARK: On screen

    private val networks = context.getSystemService(ConnectivityManager::class.java)
    /** From Wi-Fi to mobile data and back: the old connection is dead, but nobody tells it. */
    private val watch = object : ConnectivityManager.NetworkCallback() {
        private var last: Network? = null
        override fun onAvailable(network: Network) {
            if (last != null && last != network) { service.pause(); service.resume() }
            last = network
        }
    }
    private var isWatching = false

    override fun resume() {
        service.resume()
        if (!isWatching) { networks.registerDefaultNetworkCallback(watch); isWatching = true }
    }
    override fun pause() {
        if (isWatching) { networks.unregisterNetworkCallback(watch); isWatching = false }
        service.pause()
    }
}
