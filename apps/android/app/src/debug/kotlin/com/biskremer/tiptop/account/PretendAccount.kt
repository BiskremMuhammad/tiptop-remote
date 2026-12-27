package com.biskremer.tiptop.account

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.biskremer.tiptop.account.Account.Device
import com.biskremer.tiptop.account.Account.Phase
import com.biskremer.tiptop.account.Account.Request
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * `back`: after how many seconds it is connected again when the app comes back. Away from the screen it isn't, and then nobody is online. Null: it always is.
 *
 * `ownEnds`: how "Start your own" and "Take off" end, `made`, `closed`, `failed`, `offline`, `unsure`, `once` or `pairs`. Null: well.
 *
 * Every account screen without a server. The same scenes as `AccountService.Scene` in Swift, and `lost`: taken off the account, `only`: no other device can say yes.
 */
class PretendAccount(scene: Scene, private val back: Long? = null, private val scope: CoroutineScope? = null, private val ownEnds: String? = null, private val changed: () -> Unit = {}) : Account {
    @Suppress("EnumEntryName") enum class Scene { signin, waiting, code, agreed, ended, unsure, request, approve, recovery, unsaved, devices, lost, only }

    override var phase by mutableStateOf<Phase>(Phase.Active); private set
    override var devices by mutableStateOf(listOf(
        Device("this", "My Android", "My Android", "android", null, isThis = true, isOnline = true, isHosting = false, lastSeen = null),
        Device("a", "Travel Mac", "MacBook Air", "mac", "laptop-slim", isThis = false, isOnline = true, isHosting = true, lastSeen = System.currentTimeMillis()),
        Device("phone", "iPhone", "iPhone", "ios", null, isThis = false, isOnline = false, isHosting = false, lastSeen = System.currentTimeMillis() - 7_200_000),
    )); private set
    override var request by mutableStateOf<Request?>(null); private set
    override var hasAgreed by mutableStateOf(false); private set
    override var requestEnded by mutableStateOf(false); private set
    override var needsRecoveryCode by mutableStateOf(false); private set
    override var mayBeListed by mutableStateOf(false); private set
    override var isAdding by mutableStateOf(false); private set
    override val isOwnerAsked = false
    override var recoveryCode by mutableStateOf<List<String>?>(null); private set
    override var needsNewRecoveryCode by mutableStateOf(false); private set
    override var person by mutableStateOf<String?>("you@example.com"); private set
    override var name by mutableStateOf<String?>("Alex Morgan"); private set
    override var photo by mutableStateOf<ByteArray?>(null); private set
    override var isConnected by mutableStateOf(back == null); private set
    private var coming: Job? = null
    override val lastChecked: Long? = null
    override val isOnlyDevice get() = devices.size == 1
    override var problem by mutableStateOf<String?>(null); private set
    override var trouble by mutableStateOf<Trouble?>(null); private set
    override val signedInWith = "google"
    private var isClosed by mutableStateOf(false)
    override val canStartOwn get() = phase is Phase.Waiting && !isClosed
    override var own by mutableStateOf(StartingOwn()); private set
    private var ways = listOf(Account.Way("apple", false), Account.Way("google", true))
    private var mustRenew by mutableStateOf(false)
    private var isFirstAsNew = true
    override val hasLeft get() = own.asNew?.let { if (it.hadPairs) Left.PairsGone else Left.NoPairs } ?: if (!mustRenew) null else if (ownEnds == "pairs") Left.PairsStay else Left.NoPairs
    override fun renewKeys() { own.renews(); scope?.launch { delay(1500); phase = Phase.SignedOut; mustRenew = false; own = StartingOwn(AsNew("demo", "google", hadPairs = ownEnds == "pairs")) } }
    override fun problemSeen() { problem = null; trouble = null }
    private fun fails(why: Trouble, words: String = "The Tiptop server had a problem. Try again in a moment.") { trouble = why; problem = words }

    override suspend fun startOwn(provider: Account.Provider) = own.run({ trouble }) {
        requestEnded = true
        delay(2500)
        // As if they had closed Google's page, once.
        if (own.asNew != null && isFirstAsNew) { isFirstAsNew = false; return@run }
        when (ownEnds.takeIf { own.asNew == null }) {
            "made" -> fails(Trouble.MadeAccount)
            "closed" -> { isClosed = true; fails(Trouble.NoNewAccounts) }
            "failed" -> fails(Trouble.Other)
            "offline" -> fails(Trouble.Known, OFFLINE)
            "unsure" -> { mayBeListed = true; scope?.launch { delay(5000); mayBeListed = false } }
            "once", "pairs" -> { mustRenew = true }
            else -> {
                phase = Phase.Working; own.phaseIs(phase); delay(1200)
                phase = Phase.Active; own.phaseIs(phase); requestEnded = false; devices = devices.take(1); recoveryCode = RECOVERY
            }
        }
    }
    override suspend fun startOwnWithApple(browser: AppleInBrowser, open: (String) -> Unit) = startOwn(Account.Provider("apple") { "" })
    override suspend fun signIns(): List<Account.Way>? { delay(300); return ways }
    override suspend fun takeOffSignIn(provider: String): Boolean {
        delay(2000)
        when (ownEnds) { "made" -> { ways = ways.map { it.copy(made = true) }; fails(Trouble.MadeAccount) }; "failed" -> fails(Trouble.Other); "offline" -> fails(Trouble.Known, OFFLINE); else -> { ways = ways.filter { it.provider != provider }; return true } }
        return false
    }

    init {
        when (scene) {
            Scene.signin -> phase = Phase.SignedOut
            Scene.waiting -> phase = Phase.Waiting(null)
            Scene.code -> phase = Phase.Waiting(CODE)
            Scene.agreed -> { phase = Phase.Waiting(CODE); hasAgreed = true }
            Scene.ended -> { phase = Phase.Waiting(null); requestEnded = true }
            Scene.unsure -> { phase = Phase.Waiting(null); requestEnded = true; mayBeListed = true }
            Scene.only -> { phase = Phase.Waiting(null); requestEnded = true; needsRecoveryCode = true }
            Scene.request -> request = Request("demo", "ios", null, null)
            Scene.approve -> request = Request("demo", "ios", "New iPhone", CODE)
            Scene.recovery -> recoveryCode = RECOVERY
            Scene.unsaved -> needsNewRecoveryCode = true
            Scene.devices -> {}
            Scene.lost -> { phase = Phase.SignedOut; problem = "This device isn’t on your account any more. Sign in again to add it." }
        }
    }

    override suspend fun signIn(provider: Account.Provider) = signIn()
    override suspend fun signInWithApple(browser: AppleInBrowser, open: (String) -> Unit) = signIn()
    private suspend fun signIn() { phase = Phase.Working; delay(1200); wait() }
    private suspend fun wait() {
        phase = Phase.Waiting(null); requestEnded = false; mayBeListed = false; hasAgreed = false
        delay(3000)
        if (phase is Phase.Waiting && !requestEnded) phase = Phase.Waiting(CODE)
    }
    override suspend fun codesMatch(): Boolean { delay(1000); hasAgreed = true; return true }
    /** It takes two seconds until it is known. */
    override fun refuse() { phase = Phase.Waiting(null); requestEnded = true; mayBeListed = true; hasAgreed = false; scope?.launch { delay(2000); mayBeListed = false } }
    override suspend fun askAgain() { delay(500); scope?.launch { wait() } }
    override fun cancelJoining() { phase = Phase.SignedOut }
    override fun isRecoveryCode(typed: String) = typed.count(Char::isLetterOrDigit) == 25
    override suspend fun recover(code: String) { delay(1000); phase = Phase.Active; requestEnded = false; needsRecoveryCode = false; devices = devices.take(1); recoveryCode = RECOVERY }
    /** Another device signs in, whatever is on the screen here. */
    fun requestArrives() { request = Request("demo", "ios", null, null) }
    override suspend fun look(request: Request) { delay(500); this.request = request.copy(name = "New iPhone", code = CODE) }
    override suspend fun approve() { isAdding = true; delay(1000); request = null; isAdding = false }
    override fun decline(request: Account.Request) { if (this.request?.id == request.id) this.request = null }
    override suspend fun rename(name: String) { this.name = name.trim().ifEmpty { null } }
    override suspend fun setPhoto(photo: ByteArray?) { this.photo = photo }
    override suspend fun rename(device: String, name: String) { devices = devices.map { if (it.id == device) it.copy(name = name.trim().ifEmpty { it.ownName }) else it } }
    override suspend fun remove(device: Device) { devices = devices - device }
    override suspend fun newRecoveryCode() { delay(500); recoveryCode = RECOVERY; needsNewRecoveryCode = false }
    override fun recoveryCodeSaved() { recoveryCode = null }
    override suspend fun signOut() { phase = Phase.SignedOut }
    override suspend fun deleteAccount() = signOut()
    override fun resume() { if (back != null) coming = scope?.launch { delay(back * 1000); connect(true) } }
    override fun pause() { if (back != null) { coming?.cancel(); connect(false) } }
    private fun connect(on: Boolean) { isConnected = on; devices = devices.map { if (it.id == "a") it.copy(isOnline = on) else it }; changed() }

    private companion object { const val OFFLINE = "Can’t reach the Tiptop server. Check your internet connection."; const val CODE = "402917"; val RECOVERY = listOf("7K2QX", "9MDT4", "HVB3N", "CRW8Z", "PF6JA") }
}
