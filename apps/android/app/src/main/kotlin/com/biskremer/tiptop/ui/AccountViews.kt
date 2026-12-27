package com.biskremer.tiptop.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.account.Account.Phase
import com.biskremer.tiptop.account.SignIn
import com.biskremer.tiptop.codeTitle
import com.biskremer.tiptop.notices.Notices
import com.biskremer.tiptop.screen.ClipboardSync
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** What to call the device in your hands. */
val thisDevice: String @Composable get() = if (LocalConfiguration.current.smallestScreenWidthDp >= 600) "tablet" else "phone"

private enum class Shown { Nothing, RecoveryCode, Request, Waiting, StartOwn, Recover, SignIn, AfterTap, UnsavedCode, Offer }

/** Everything about the account that needs an answer now, one card or page at a time, over whatever is on screen. */
@Composable
internal fun AccountCards(account: Account, signing: SigningIn, signingIn: Boolean, isWelcome: Boolean, codeCanWait: Boolean, notices: Notices?, offers: Boolean, codeLater: () -> Unit, close: () -> Unit) {
    var recovering by remember { mutableStateOf(false) }
    val phase = account.phase
    // Any app can send such a link. It never opens the card, and is forgotten where that doesn't show.
    SignIn.apple?.let { apple -> LaunchedEffect(apple.isLate, signingIn, isWelcome, phase) { if (!(signingIn || isWelcome) || phase != Phase.SignedOut) apple.lateSeen() } }
    LaunchedEffect(phase) {
        if (phase == Phase.Active) close()
        // However a sign-in ends, the next one starts from its first card.
        if (phase !is Phase.Waiting) recovering = false
    }
    /** What went wrong on one of these pages has nothing to say on the other. */
    fun recover(now: Boolean) { account.problemSeen(); recovering = now }
    val own = if (signing.canStartOwn) signing::openOwn else null
    val shown = when {
        account.recoveryCode != null -> Shown.RecoveryCode
        account.request != null -> Shown.Request
        // Before the six digits: whoever chose that moment there must not get a yes here.
        phase != Phase.Active && account.own.isOpen -> Shown.StartOwn
        phase is Phase.Waiting -> if (recovering || stepOf(account) == WaitingStep.OnlyCode) Shown.Recover else Shown.Waiting
        signingIn && phase != Phase.Active -> Shown.SignIn
        notices?.card != null -> Shown.AfterTap
        phase == Phase.Active && account.needsNewRecoveryCode && !codeCanWait -> Shown.UnsavedCode
        offers -> Shown.Offer
        else -> Shown.Nothing
    }
    AnimatedContent(shown, transitionSpec = { fadeIn(tween(300)) togetherWith fadeOut(tween(200)) }, label = "account") {
        when (it) {
            Shown.RecoveryCode -> RecoveryCodeCard(remember { account.recoveryCode.orEmpty() }) { account.recoveryCodeSaved() }
            Shown.Request -> RequestPage(account, account.request ?: return@AnimatedContent)
            Shown.Waiting -> WaitingPage(account, (account.phase as? Phase.Waiting)?.code, own) { recover(true) }
            Shown.StartOwn -> StartOwnPage(account, signing)
            Shown.Recover -> RecoverPage(account, if (stepOf(account) == WaitingStep.OnlyCode) null else fun() { recover(false) }, own)
            Shown.SignIn -> SignInCard(signing) { close(); signing.stop() }
            Shown.UnsavedCode -> UnsavedCodeCard(account, codeLater)
            Shown.AfterTap -> notices?.let { AfterTapCard(it) }
            Shown.Offer -> notices?.let { OfferCard(it) }
            Shown.Nothing -> {}
        }
    }
}

@Composable
private fun SignInCard(signing: SigningIn, close: () -> Unit) {
    if (signing.isInBrowser) Card(IN_BROWSER, IN_BROWSER_NOTE) { BrowserWays(signing) }
    else Card("Sign in", "Use the same account on all your devices. They find each other by themselves.") {
        BackHandler(onBack = close)
        Problem(signing.problem)
        if (signing.linksAreOff) LinkButton("Open settings", action = signing::openSettings)
        SignInWays(signing, Modifier.padding(top = 6.dp))
        LinkButton("Not now", action = close)
    }
}

/**
 * One step of adding a device, in place of everything else. It begins at the same place whatever is on it, and scrolls when that is too much.
 * `cancel`: leaves all of it, and signs out.
 */
@Composable
internal fun StepPage(title: String, cancel: (() -> Unit)? = null, content: @Composable () -> Unit) = Backdrop(Modifier.fillMaxSize().pointerInput(Unit) {}.semantics { paneTitle = title }) {
    BoxWithConstraints(Modifier.fillMaxSize().safeDrawingPadding()) {
        // In a low window the words begin beside "Cancel", or right under it where there is no room beside it.
        val top = if (maxHeight >= 500.dp) maxHeight * 0.23f else if (maxWidth >= 600.dp) 24.dp else 48.dp
        Column(
            Modifier.padding(top = top).fillMaxSize().scrolls(rememberScrollState(), Theme.colors.base).padding(start = 24.dp, end = 24.dp, bottom = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) { content() }
        if (cancel != null) QuietButton("Cancel", Modifier.align(Alignment.TopEnd).padding(end = 6.dp), action = cancel)
    }
}

@Composable
private fun Trouble(account: Account) { account.problem?.let { PageNote(it, isProblem = true) } }

/** The last thing on a page that waits. */
@Composable
private fun OwnLink(own: (() -> Unit)?, enabled: Boolean) { if (own != null) LinkButton(START_OWN, enabled = enabled, action = own) }

/** In the place of the main button, as high as that. */
@Composable
private fun Working(modifier: Modifier) = Box(modifier.height(50.dp), Alignment.Center) { Busy() }

/** This device is new on the account. The code stays until somebody has said yes or no. */
@Composable
private fun WaitingPage(account: Account, code: String?, own: (() -> Unit)?, recover: () -> Unit) {
    /** For the owner's biometric, or a new request. */
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    fun askAgain() { busy = true; scope.launch { account.askAgain(); busy = false } }
    val step = stepOf(account)
    BackHandler { account.cancelJoining() }
    StepPage(step.title, account::cancelJoining) {
        val lost = @Composable { LinkButton("I don’t have my other devices", Modifier.padding(top = 8.dp), enabled = !busy, action = recover); OwnLink(own, !busy) }
        when (step) {
            WaitingStep.Compare, WaitingStep.Agreed -> {
                PageTitle(step.title)
                Trouble(account)
                Box(Modifier.padding(top = 12.dp)) { CodeText(code.orEmpty()) }
                if (step == WaitingStep.Agreed) Working(Modifier.padding(top = 8.dp))
                else MainButton("Yes, same code", Modifier.padding(top = 8.dp), enabled = !busy) { busy = true; scope.launch { account.codesMatch(); busy = false } }
                // Not while the yes is on its way.
                LinkButton("No", Modifier.padding(top = 8.dp), enabled = !busy, action = account::refuse)
            }
            WaitingStep.Unsure -> Unsure(account, step.title, busy, ::askAgain)
            WaitingStep.Ended -> {
                PageTitle(step.title)
                PageNote("You’re still signed in.")
                Trouble(account)
                MainButton("Ask again", Modifier.padding(top = 16.dp), enabled = !busy, action = ::askAgain)
                lost()
            }
            // Has a page of its own: RecoverPage.
            WaitingStep.OnlyCode -> {}
            WaitingStep.Open -> {
                Busy(Modifier.padding(bottom = 12.dp))
                PageTitle(step.title)
                PageNote("It asks if this is you.")
                Trouble(account)
                lost()
            }
        }
    }
}

internal enum class WaitingStep(val title: String) { Open("Open Tiptop on your other device"), Compare("Same code there?"), Agreed("Now say yes there"), Unsure("Not finished yet"), Ended("Not added"), OnlyCode("Use your recovery code") }

private fun stepOf(account: Account) = waitingStep((account.phase as? Phase.Waiting)?.code != null, account.hasAgreed, account.mayBeListed, account.requestEnded, account.needsRecoveryCode)

/** "Not added" is said only once it is known, however the request ended. */
internal fun waitingStep(hasCode: Boolean, hasAgreed: Boolean, mayBeListed: Boolean, hasEnded: Boolean, needsCode: Boolean) = when {
    hasCode -> if (hasAgreed) WaitingStep.Agreed else WaitingStep.Compare
    mayBeListed -> WaitingStep.Unsure
    hasEnded -> if (needsCode) WaitingStep.OnlyCode else WaitingStep.Ended
    else -> WaitingStep.Open
}

/** After a request has ended, until it is known that this device is off the list. Mostly that takes no time, so for a second it says nothing. */
@Composable
private fun Unsure(account: Account, title: String, busy: Boolean, askAgain: () -> Unit) {
    AfterASecond {
        Busy(Modifier.padding(bottom = 12.dp))
        PageTitle(title)
        PageNote("This $thisDevice may still be on your account. Taking it off.")
        Trouble(account)
        LinkButton("Ask again", Modifier.padding(top = 16.dp), enabled = !busy, action = askAgain)
    }
}

/** What the code does. It always stands above the field, however the person came there: nobody types it without knowing. */
internal fun recoverNote(device: String) = "This $device becomes your only device. The others are removed, and you get a new code."

/** Every other device is lost. `back`: null when there is no other way, because no other device can say yes. */
@Composable
private fun RecoverPage(account: Account, back: (() -> Unit)?, own: (() -> Unit)?) {
    // Not in saved state: the code opens the whole account.
    var typed by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var hasKeyboard by remember { mutableStateOf(false) }
    val focus = remember { FocusRequester() }
    val scope = rememberCoroutineScope()
    // Their own question has its own way out.
    val canLeave = !account.isOwnerAsked
    val title = if (back == null) WaitingStep.OnlyCode.title else "Enter your recovery code"
    BackHandler { if (!busy && back != null) back() else if (canLeave) account.cancelJoining() }
    StepPage(title, if (back == null && canLeave) account::cancelJoining else null) {
        PageTitle(title)
        PageNote(recoverNote(thisDevice))
        Trouble(account)
        BasicTextField(
            typed, { typed = it.take(60) },
            Modifier.padding(top = 24.dp).widthIn(max = 360.dp).fillMaxWidth().heightIn(min = 50.dp).focusRequester(focus).semantics { contentDescription = "Recovery code" }.onFocusChanged { hasKeyboard = it.isFocused }.background(Theme.colors.fill, RoundedCornerShape(14.dp)).border(1.5.dp, if (hasKeyboard) Theme.colors.accent else Color.Transparent, RoundedCornerShape(14.dp)).padding(horizontal = 12.dp, vertical = 14.dp),
            enabled = !busy, textStyle = TextStyle(Theme.colors.text, Theme.small, fontFamily = FontFamily.Monospace, textAlign = TextAlign.Center, textDirection = ownDirection), cursorBrush = SolidColor(Theme.colors.accent),
            keyboardOptions = KeyboardOptions(KeyboardCapitalization.Characters, autoCorrectEnabled = false, keyboardType = KeyboardType.Password, imeAction = ImeAction.Done),
            decorationBox = { field ->
                Box(contentAlignment = Alignment.Center) {
                    if (typed.isEmpty()) Text("XXXXX-XXXXX-XXXXX-XXXXX-XXXXX", Modifier.fillMaxWidth(), size = Theme.small, color = Theme.colors.soft.copy(alpha = 0.55f), align = TextAlign.Center, lines = 1, mono = true, shrinks = true)
                    field()
                }
            },
        )
        if (busy) {
            Working(Modifier.padding(top = 16.dp))
            if (back != null) LinkButton("Cancel", Modifier.padding(top = 8.dp), enabled = canLeave, action = account::cancelJoining)
        } else {
            MainButton("Continue", Modifier.padding(top = 16.dp), enabled = account.isRecoveryCode(typed)) { busy = true; scope.launch { account.recover(typed); busy = false } }
            if (back != null) LinkButton("Back", Modifier.padding(top = 8.dp), action = back)
            OwnLink(own, true)
        }
    }
    LaunchedEffect(busy) { if (!busy) focus.requestFocus() }
}

@Composable
private fun RecoveryCodeCard(groups: List<String>, saved: () -> Unit) = Card("Save your recovery code", "If you ever lose all your devices, this is the only way back in. Keep it somewhere other than this $thisDevice.") {
    val context = LocalContext.current
    var copied by remember { mutableStateOf(false) }
    BackHandler {}   // it is shown only once, so not away by accident
    Column(Modifier.padding(vertical = 10.dp).clearAndSetSemantics { contentDescription = "Recovery code " + groups.joinToString(", ") { it.toList().joinToString(" ") } }, horizontalAlignment = Alignment.CenterHorizontally) {
        for (line in listOf(groups.take(3), groups.drop(3))) Text(line.joinToString("  "), size = Theme.title * 0.72f, weight = FontWeight.SemiBold, lines = 1, mono = true, shrinks = true)
    }
    MainButton("I saved it", action = saved)
    LinkButton(if (copied) "Copied" else "Copy") { ClipboardSync.copySecret(context, groups.joinToString("-")); copied = true }
}

/** Nobody saved the code that works now, and it can't be shown again. */
@Composable
private fun UnsavedCodeCard(account: Account, later: () -> Unit) = Card("Get a recovery code", "If you ever lose all your devices, this is the only way back in. You haven’t saved one yet.") {
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    BackHandler(onBack = later)
    Problem(account.problem)
    MainButton("Show my code", Modifier.padding(top = 6.dp), enabled = !busy) { busy = true; scope.launch { account.newRecoveryCode(); busy = false } }
    LinkButton("Later", action = later)
}

/** Another device is new, and this one can let it in. Its name stands only in the second question: before that, nothing has proved it. The owner's biometric comes after "Yes, add it". */
@Composable
private fun RequestPage(account: Account, request: Account.Request) {
    var asking by remember(request.id) { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val code = request.code
    val title = if (code != null) codeTitle(request.name ?: "it") else "Is this new ${kind(request.platform)} yours?"
    // Once they said yes, the way out is the question of the system. Afterwards it may be on its way already.
    val busy = asking || account.isAdding
    BackHandler { if (!busy) account.decline(request) }
    StepPage(title) {
        PageTitle(title)
        if (code == null) PageNote("Someone signed in to your account there.")
        Trouble(account)
        if (code != null) {
            Box(Modifier.padding(top = 12.dp)) { CodeText(code) }
            MainButton("Yes, add it", Modifier.padding(top = 8.dp), enabled = !busy) { asking = true; scope.launch { account.approve(); asking = false } }
        } else MainButton("Yes, it’s mine", Modifier.padding(top = 16.dp), enabled = !busy) { asking = true; scope.launch { account.look(request); asking = false } }
        LinkButton("No", Modifier.padding(top = 8.dp), enabled = !busy) { account.decline(request) }
    }
}

private fun kind(platform: String) = when (platform) {
    "ios" -> "iPhone"; "android" -> "Android device"; "windows" -> "Windows PC"; "linux" -> "Linux PC"; "mac" -> "Mac"; else -> "device"
}

// MARK: Settings

sealed interface AccountQuestion {
    data object SignOut : AccountQuestion
    data object Delete : AccountQuestion
    data class Remove(val device: Account.Device) : AccountQuestion
    data class TakeOff(val provider: String, val note: String) : AccountQuestion
}

/** "Are you sure?", for the questions above. `scope` outlives the question, because the work goes on after it closes. */
@Composable
internal fun AccountConfirmation(account: Account, signIns: WaysToSignIn, question: AccountQuestion, scope: CoroutineScope, close: () -> Unit) {
    BackHandler(onBack = close)
    when (question) {
        AccountQuestion.SignOut -> Question("Sign out of Tiptop on this $thisDevice?", "This $thisDevice and your other devices stop finding each other.", "Sign out", close) { scope.launch { account.signOut() } }
        AccountQuestion.Delete -> Question(
            "Delete your Tiptop account?",
            if (account.isOnlyDevice) "This is your only device, so signing out deletes your account." else "Your devices will no longer find each other. This can’t be undone.", "Delete account", close,
        ) { scope.launch { account.deleteAccount() } }
        is AccountQuestion.TakeOff -> Question("Take ${wayName(question.provider)} off your account?", question.note, "Take off", close) { scope.launch { signIns.takeOff(question.provider) } }
        is AccountQuestion.Remove -> Question("Remove ${question.device.fullName}?", "It stops working with your other devices right away.", "Remove", close) { scope.launch { account.remove(question.device) } }
    }
}
