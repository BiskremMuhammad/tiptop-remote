package com.biskremer.tiptop.ui

import android.app.Activity
import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.account.SignIn
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** One try after another, on the first page or on the card. */
internal class SigningIn(private val account: Account, private val scope: CoroutineScope, private val activity: Activity?) {
    private val browser = SignIn.apple
    /** Android doesn't give our link to this app, so nobody would come back from the browser. */
    var linksAreOff by mutableStateOf(false); private set
    val isInBrowser get() = browser?.isAsking == true
    val isWorking get() = account.phase == Account.Phase.Working
    val problem get() = when {
        linksAreOff -> "First let Tiptop open its supported links."
        browser?.isLate == true -> "Signing in didn’t work. Try again."
        else -> browser?.problem ?: account.problem
    }
    val apple = if (browser == null || activity == null) null else fun() {
        forget()
        linksAreOff = !SignIn.getsLinks(activity)
        if (!linksAreOff) scope.launch { account.signInWithApple(browser) { SignIn.openPage(activity, it) } }
    }
    val google = SignIn.google?.let { client -> activity?.let { fun() { start(SignIn.google(it, client)) } } }
    val test = if (SignIn.test) fun() { start(SignIn.test("test@example.com")) } else null

    private fun start(provider: Account.Provider) { linksAreOff = false; browser?.run { problemSeen(); lateSeen() }; scope.launch { account.signIn(provider) } }
    private fun forget() { browser?.run { problemSeen(); lateSeen() }; account.problemSeen() }

    fun openPageAgain() { if (activity != null) browser?.openAgain { SignIn.openPage(activity, it) } }
    fun closePage() { browser?.stop() }
    fun openSettings() { if (activity != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) SignIn.openLinkSettings(activity) }
    /** Back from Android's settings, where that may have changed. */
    fun lookAgain() { if (linksAreOff && activity != null) linksAreOff = !SignIn.getsLinks(activity) }

    // MARK: Not your account?

    /** Only with the way they came by, and only if this copy of the app has it. */
    val canStartOwn get() = account.canStartOwn && when (account.signedInWith) { "apple" -> apple; "google" -> google; "test" -> test; else -> null } != null
    /** What went wrong on this side, before the engine heard of it. */
    val pageProblem get() = if (linksAreOff) "First let Tiptop open its supported links." else browser?.problem

    fun openOwn() { forget(); account.own.open() }
    fun leaveOwn() { linksAreOff = false; account.own.back(); forget() }
    fun startOwn() {
        forget()
        linksAreOff = false
        val here = activity ?: return
        when (account.signedInWith) {
            "apple" -> if (browser != null) {
                linksAreOff = !SignIn.getsLinks(here)
                if (!linksAreOff) goOn { account.startOwnWithApple(browser) { SignIn.openPage(here, it) } }
            }
            "google" -> SignIn.google?.let { client -> goOn { account.startOwn(SignIn.google(here, client)) } }
            "test" -> if (SignIn.test) goOn { account.startOwn(SignIn.test("test@example.com")) }
        }
    }

    /** With old keys that the other account knows they go first, and the sign-in opens when the new ones are there. */
    private fun goOn(signIn: suspend () -> Unit) { if (account.hasLeft != null && account.own.asNew == null) account.renewKeys() else scope.launch { signIn() } }

    /** "Not now", also in the moments when the browser isn't open yet, or has just answered. */
    fun stop() {
        closePage()
        linksAreOff = false
        if (isWorking) account.cancelJoining()
        forget()
    }
}

@Composable
internal fun rememberSigningIn(account: Account): SigningIn {
    val scope = rememberCoroutineScope()
    val activity = LocalActivity.current
    val signing = remember(account, activity) { SigningIn(account, scope, activity) }
    val isInFront = LocalWindowInfo.current.isWindowFocused
    LaunchedEffect(isInFront) { if (isInFront) signing.lookAgain() }
    return signing
}

/** They keep their place while one of them works. */
@Composable
internal fun SignInWays(signing: SigningIn, modifier: Modifier = Modifier) = Box(modifier, Alignment.Center) {
    val isWorking = signing.isWorking
    val wide = Modifier.widthIn(max = 280.dp).fillMaxWidth()
    Column(Modifier.alpha(if (isWorking) 0f else 1f), Arrangement.spacedBy(10.dp), Alignment.CenterHorizontally) {
        signing.apple?.let { AppleButton(wide, !isWorking, it) }
        signing.google?.let { GoogleButton(wide, !isWorking, it) }
        signing.test?.let { MainButton("Continue with a test account", wide, !isWorking, it) }
    }
    if (isWorking) Busy()
}

/** What there is to do here while the browser is in front. */
@Composable
internal fun BrowserWays(signing: SigningIn) {
    BackHandler(onBack = signing::closePage)
    Box(Modifier.heightIn(min = 50.dp), Alignment.Center) { Busy() }
    QuietButton("Open the page again", action = signing::openPageAgain)
    LinkButton("Cancel", action = signing::closePage)
}
internal const val IN_BROWSER = "Finish in your browser"
internal const val IN_BROWSER_NOTE = "Sign in there, then tap Back to Tiptop."

/** The first page of all: signing in, without a card in between. */
@Composable
internal fun WelcomeWords(signing: SigningIn) = Column(Modifier.padding(horizontal = 28.dp), horizontalAlignment = Alignment.CenterHorizontally) {
    if (signing.isInBrowser) {
        PageTitle(IN_BROWSER)
        PageNote(IN_BROWSER_NOTE)
        BrowserWays(signing)
    } else {
        PageTitle("Your desktops at your fingertips")
        signing.problem?.let { PageNote(it, isProblem = true) }
        if (signing.linksAreOff) LinkButton("Open settings", action = signing::openSettings)
        SignInWays(signing, Modifier.padding(top = 18.dp))
    }
}

/** The one title of a page. */
@Composable
internal fun PageTitle(words: String) = Text(words, Modifier.semantics { heading() }, size = Theme.title, weight = FontWeight.SemiBold, align = TextAlign.Center)

@Composable
internal fun PageNote(words: String, isProblem: Boolean = false) =
    Text(words, Modifier.padding(top = 4.dp).widthIn(max = 420.dp), color = if (isProblem) Theme.colors.accent else Theme.colors.soft, align = TextAlign.Center)
