package com.biskremer.tiptop.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.account.Left
import com.biskremer.tiptop.account.StartingOwn
import com.biskremer.tiptop.account.Trouble
import kotlinx.coroutines.delay

internal const val START_OWN = "Not your account? Start your own"
private const val TITLE = "Start your own"

/** Our own names for the ways to sign in, never a text from the server. Null: this app doesn't know it. */
internal fun wayName(provider: String?) = when (provider) { "apple" -> "Apple"; "google" -> "Google"; else -> null }

internal enum class OwnStep { Ask, Working, Unsure, Over }

internal fun ownStep(own: StartingOwn, mayBeListed: Boolean) = when {
    own.end != null -> OwnStep.Over
    own.isWorking || own.isRenewing -> OwnStep.Working
    mayBeListed -> OwnStep.Unsure
    else -> OwnStep.Ask
}

internal fun ownNote(name: String) = "You get a new, empty account. $name then opens that one, not the account it leads to now."

/** `problem`: the words of every other page. With new keys nobody may say that nothing changed: the computers paired by hand are gone. */
internal fun ownProblem(trouble: Trouble?, problem: String?, name: String, device: String, hasLeft: Left?) = when (trouble) {
    Trouble.MadeAccount -> "This account was made with your $name sign-in, so $name can’t leave it."
    Trouble.NoNewAccounts -> if (hasLeft == null) "New accounts aren’t open yet. Nothing has changed." else "New accounts aren’t open yet."
    Trouble.NotDone -> if (hasLeft == null) problem else "That didn’t work."
    Trouble.Refused, Trouble.Known, Trouble.Other -> problem
    null -> when (hasLeft) {
        null -> null
        Left.NoPairs -> "This $device was on that account and has left it. Continue with $name once more."
        Left.PairsStay -> "This $device was on that account and has left it. If you continue, you have to pair your other devices again."
        Left.PairsGone -> "Continue with $name once more, then pair your other devices again."
    }
}

/** The account that this device waits at isn't theirs. Only the way they signed in with is offered: another one wouldn't free this sign-in. */
@Composable
internal fun StartOwnPage(account: Account, signing: SigningIn) {
    val own = account.own
    val name = wayName(account.signedInWith) ?: "Your sign-in"
    val step = ownStep(own, account.mayBeListed)
    val back = signing::leaveOwn
    LaunchedEffect(own) { if (own.takeGoesOn()) signing.startOwn() }
    BackHandler { if (own.canLeave) back() }
    if (step == OwnStep.Working && signing.isInBrowser) return StepPage(IN_BROWSER) {
        PageTitle(IN_BROWSER)
        PageNote(IN_BROWSER_NOTE)
        BrowserWays(signing)
    }
    if (step == OwnStep.Unsure) {
        // What went wrong before that has nothing to say afterwards.
        LaunchedEffect(Unit) { account.problemSeen() }
        return StepPage(WaitingStep.Unsure.title) {
            AfterASecond {
                Busy(Modifier.padding(bottom = 12.dp))
                PageTitle(WaitingStep.Unsure.title)
                PageNote("This $thisDevice may still be on that account. Taking it off.")
            }
            LinkButton("Back", Modifier.padding(top = 16.dp), action = back)
        }
    }
    val said = signing.pageProblem ?: ownProblem(own.end ?: account.trouble, account.problem, name, thisDevice, account.hasLeft)
    StepPage(TITLE) {
        PageTitle(TITLE)
        if (step != OwnStep.Over) PageNote(ownNote(name))
        if (said != null) Box(Modifier.padding(top = if (step == OwnStep.Over) 0.dp else 4.dp).semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }) { PageNote(said, isProblem = true) }
        if (signing.linksAreOff) LinkButton("Open settings", action = signing::openSettings)
        if (step != OwnStep.Over) Box(Modifier.padding(top = 24.dp).heightIn(min = 50.dp), Alignment.Center) {
            var isSlow by remember(step) { mutableStateOf(false) }
            if (step == OwnStep.Working) LaunchedEffect(Unit) { delay(1000); isSlow = true }
            if (isSlow) Busy() else OwnButton(account.signedInWith, Modifier.widthIn(max = 280.dp).fillMaxWidth(), step == OwnStep.Ask, signing::startOwn)
        }
        LinkButton("Back", Modifier.padding(top = 8.dp), enabled = own.canLeave, action = back)
    }
}

@Composable
private fun OwnButton(way: String?, modifier: Modifier, enabled: Boolean, action: () -> Unit) = when (way) {
    "apple" -> AppleButton(modifier, enabled, action)
    "google" -> GoogleButton(modifier, enabled, action)
    else -> MainButton("Continue with a test account", modifier, enabled, action)
}
