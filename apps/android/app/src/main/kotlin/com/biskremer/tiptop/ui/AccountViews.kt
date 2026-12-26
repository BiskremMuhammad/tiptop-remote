package com.biskremer.tiptop.ui

import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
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
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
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
import com.biskremer.tiptop.screen.ClipboardSync
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** What to call the device in your hands. */
val thisDevice: String @Composable get() = if (LocalConfiguration.current.smallestScreenWidthDp >= 600) "tablet" else "phone"

private enum class Shown { Nothing, RecoveryCode, Request, Waiting, Recover, SignIn, UnsavedCode }

/** Everything about the account that needs an answer now, one card at a time, over whatever is on screen. */
@Composable
fun AccountCards(account: Account, signingIn: Boolean, codeCanWait: Boolean, codeLater: () -> Unit, close: () -> Unit) {
    var recovering by remember { mutableStateOf(false) }
    /** The code that the person said is the same on both. A new request has another one. */
    var matched by remember { mutableStateOf<String?>(null) }
    val phase = account.phase
    // Any app can send such a link. It never opens the card, and is forgotten where that doesn't show.
    SignIn.apple?.let { apple -> LaunchedEffect(apple.isLate, signingIn, phase) { if (!signingIn || phase != Phase.SignedOut) apple.lateSeen() } }
    LaunchedEffect(phase) {
        if (phase == Phase.Active) close()
        // However a sign-in ends, the next one starts from its first card.
        if (phase !is Phase.Waiting) { recovering = false; matched = null }
    }
    /** What went wrong on one of these cards has nothing to say on the other. */
    fun recover(now: Boolean) { account.problemSeen(); recovering = now }
    val shown = when {
        account.recoveryCode != null -> Shown.RecoveryCode
        account.request != null -> Shown.Request
        phase is Phase.Waiting -> if (recovering) Shown.Recover else Shown.Waiting
        signingIn && phase != Phase.Active -> Shown.SignIn
        phase == Phase.Active && account.needsNewRecoveryCode && !codeCanWait -> Shown.UnsavedCode
        else -> Shown.Nothing
    }
    AnimatedContent(shown, transitionSpec = { fadeIn(tween(300)) togetherWith fadeOut(tween(200)) }, label = "account") {
        when (it) {
            Shown.RecoveryCode -> RecoveryCodeCard(remember { account.recoveryCode.orEmpty() }) { account.recoveryCodeSaved() }
            Shown.Request -> RequestCard(account, account.request ?: return@AnimatedContent)
            Shown.Waiting -> WaitingCard(account, (account.phase as? Phase.Waiting)?.code, matched, { code -> matched = code }) { recover(true) }
            Shown.Recover -> RecoverCard(account) { recover(false) }
            Shown.SignIn -> SignInCard(account) {
                close()
                SignIn.apple?.stop()
                SignIn.apple?.run { problemSeen(); lateSeen() }
                // Also in the moments when the browser isn't open yet, or has just answered.
                if (account.phase == Phase.Working) account.cancelJoining()
                account.problemSeen()
            }
            Shown.UnsavedCode -> UnsavedCodeCard(account, codeLater)
            Shown.Nothing -> {}
        }
    }
}

@Composable
private fun SignInCard(account: Account, close: () -> Unit) {
    val apple = SignIn.apple
    // Outside of both cards, because it lasts from one to the other.
    val scope = rememberCoroutineScope()
    if (apple?.isAsking == true) Card("Finish in your browser", "Sign in there, then tap Back to Tiptop.") {
        val activity = LocalActivity.current
        BackHandler(onBack = apple::stop)
        Box(Modifier.heightIn(min = 50.dp), Alignment.Center) { Busy() }
        if (activity != null) QuietButton("Open the page again") { apple.openAgain { SignIn.openPage(activity, it) } }
        LinkButton("Cancel", action = apple::stop)
    } else WaysToSignIn(account, scope, close)
}

@Composable
private fun WaysToSignIn(account: Account, scope: CoroutineScope, close: () -> Unit) = Card("Sign in", "Use the same account on all your devices. They find each other by themselves.") {
    BackHandler(onBack = close)
    val activity = LocalActivity.current
    var linksAreOff by remember { mutableStateOf(false) }
    // Back from Android's settings, where that may have changed.
    val isInFront = LocalWindowInfo.current.isWindowFocused
    LaunchedEffect(isInFront) { if (isInFront && linksAreOff && activity != null) linksAreOff = !SignIn.getsLinks(activity) }
    fun signIn(provider: Account.Provider) { linksAreOff = false; SignIn.apple?.run { problemSeen(); lateSeen() }; scope.launch { account.signIn(provider) } }
    Problem(when {
        linksAreOff -> "First let Tiptop open its supported links."
        SignIn.apple?.isLate == true -> "Signing in didn’t work. Try again."
        else -> SignIn.apple?.problem ?: account.problem
    })
    if (linksAreOff && activity != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) LinkButton("Open settings") { SignIn.openLinkSettings(activity) }
    if (account.phase == Phase.Working) Box(Modifier.heightIn(min = 50.dp), Alignment.Center) { Busy() }
    else Column(Modifier.padding(top = 6.dp), Arrangement.spacedBy(10.dp)) {
        val wide = Modifier.widthIn(max = 300.dp).fillMaxWidth()
        SignIn.apple?.let { apple -> if (activity != null) AppleButton(wide) {
            apple.problemSeen(); apple.lateSeen(); account.problemSeen()
            linksAreOff = !SignIn.getsLinks(activity)
            if (!linksAreOff) scope.launch { account.signInWithApple(apple) { SignIn.openPage(activity, it) } }
        } }
        SignIn.google?.let { client -> if (activity != null) GoogleButton(wide) { signIn(SignIn.google(activity, client)) } }
        if (SignIn.test) MainButton("Continue with a test account", wide) { signIn(SignIn.test("test@example.com")) }
    }
    LinkButton("Not now", action = close)
}

/** This device is new on the account. */
@Composable
private fun WaitingCard(account: Account, code: String?, matched: String?, match: (String) -> Unit, recover: () -> Unit) {
    val isMatched = code != null && matched == code
    /** For the owner's biometric. */
    var asking by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    BackHandler { account.cancelJoining() }
    if (code != null && !isMatched) Card("Does your other device show this code?") {
        Problem(account.problem)
        CodeText(code)
        MainButton("Yes, they match", enabled = !asking) { asking = true; scope.launch { if (account.codesMatch()) match(code); asking = false } }
        // Whoever has a lost device can say yes there as often as they like.
        LinkButton("I don’t have my other devices", enabled = !asking, action = recover)
        LinkButton("No, cancel") { account.cancelJoining() }
    } else if (account.requestEnded) Card("Not added", listOfNotNull(account.endReason, "Your recovery code still works.").joinToString(" ")) {
        LinkButton("I don’t have my other devices", action = recover)
        LinkButton("Ask again") { account.cancelJoining() }
    } else Card(
        if (isMatched) "Now approve it there" else "One more step",
        if (isMatched) "This screen goes on by itself." else "Open Tiptop on a device you already use. It will ask if this $thisDevice is yours.",
    ) {
        Problem(account.problem)
        Box(Modifier.padding(vertical = 8.dp)) { Busy() }
        LinkButton("I don’t have my other devices", action = recover)
        LinkButton("Cancel") { account.cancelJoining() }
    }
}

/** Every other device is lost. */
@Composable
private fun RecoverCard(account: Account, back: () -> Unit) = Card("Enter your recovery code", "This $thisDevice becomes your only device. The others are removed, and you get a new code.") {
    // Not in saved state: the code opens the whole account.
    var typed by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    val focus = remember { FocusRequester() }
    val scope = rememberCoroutineScope()
    // Their own question has its own way out.
    val canLeave = !account.isOwnerAsked
    BackHandler { if (!busy) back() else if (canLeave) account.cancelJoining() }
    Problem(account.problem)
    BasicTextField(
        typed, { typed = it.take(60) },
        Modifier.fillMaxWidth().heightIn(min = 50.dp).focusRequester(focus).semantics { contentDescription = "Recovery code" }.background(Theme.colors.fill, RoundedCornerShape(14.dp)).padding(horizontal = 12.dp, vertical = 14.dp),
        enabled = !busy, textStyle = TextStyle(Theme.colors.text, Theme.small, fontFamily = FontFamily.Monospace, textAlign = TextAlign.Center, textDirection = ownDirection), cursorBrush = SolidColor(Theme.colors.accent),
        keyboardOptions = KeyboardOptions(KeyboardCapitalization.Characters, autoCorrectEnabled = false, keyboardType = KeyboardType.Password, imeAction = ImeAction.Done),
        decorationBox = { field ->
            if (typed.isEmpty()) Text("XXXXX-XXXXX-XXXXX-XXXXX-XXXXX", Modifier.fillMaxWidth(), size = Theme.small, color = Theme.colors.soft.copy(alpha = 0.55f), align = TextAlign.Center, lines = 1, mono = true, shrinks = true)
            field()
        },
    )
    if (busy) {
        Box(Modifier.heightIn(min = 50.dp), Alignment.Center) { Busy() }
        LinkButton("Cancel", enabled = canLeave) { account.cancelJoining() }
    } else {
        MainButton("Continue", enabled = account.isRecoveryCode(typed)) { busy = true; scope.launch { account.recover(typed); busy = false } }
        LinkButton("Back", action = back)
    }
    LaunchedEffect(Unit) { focus.requestFocus() }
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

/** Another device is new, and this one can let it in. */
@Composable
private fun RequestCard(account: Account, request: Account.Request) {
    var busy by remember(request.id) { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    BackHandler { account.decline() }
    val code = request.code
    if (code != null) Card("Does ${request.name ?: "it"} show this code?", "Approve only if both codes are the same.") {
        Problem(account.problem)
        CodeText(code)
        MainButton("Approve", enabled = !busy) { busy = true; scope.launch { account.approve(); busy = false } }
        LinkButton("No, they’re different") { account.decline() }
    } else Card("Are you adding ${kind(request.platform)}?", "Someone signed in to your account there. If it isn’t you, say no.") {
        Problem(account.problem)
        MainButton("Yes, it’s me", Modifier.padding(top = 6.dp), enabled = !busy) { busy = true; scope.launch { account.look(request); busy = false } }
        LinkButton("No, it’s not me") { account.decline() }
    }
}

private fun kind(platform: String) = when (platform) {
    "ios" -> "an iPhone"; "android" -> "an Android device"; "windows" -> "a Windows PC"; "linux" -> "a Linux PC"; "mac" -> "a Mac"; else -> "a device"
}

// MARK: Settings

sealed interface AccountQuestion {
    data object SignOut : AccountQuestion
    data object Delete : AccountQuestion
    data class Remove(val device: Account.Device) : AccountQuestion
}

/** "Are you sure?", for the questions above. `scope` outlives the question, because the work goes on after it closes. */
@Composable
fun AccountConfirmation(account: Account, question: AccountQuestion, scope: CoroutineScope, close: () -> Unit) {
    BackHandler(onBack = close)
    when (question) {
        AccountQuestion.SignOut -> Question("Sign out of Tiptop on this $thisDevice?", "This $thisDevice and your other devices stop finding each other.", "Sign out", close) { scope.launch { account.signOut() } }
        AccountQuestion.Delete -> Question(
            "Delete your Tiptop account?",
            if (account.isOnlyDevice) "This is your only device, so signing out deletes your account." else "Your devices will no longer find each other. This can’t be undone.", "Delete account", close,
        ) { scope.launch { account.deleteAccount() } }
        is AccountQuestion.Remove -> Question("Remove ${question.device.fullName}?", "It stops working with your other devices right away.", "Remove", close) { scope.launch { account.remove(question.device) } }
    }
}
