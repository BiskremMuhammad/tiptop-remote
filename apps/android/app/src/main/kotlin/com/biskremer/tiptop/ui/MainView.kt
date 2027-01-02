package com.biskremer.tiptop.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import com.biskremer.tiptop.AppModel
import com.biskremer.tiptop.ViewerService
import com.biskremer.tiptop.codeTitle
import com.biskremer.tiptop.pickedNote
import com.biskremer.tiptop.showsWelcome
import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.screen.RemoteScreenView
import com.biskremer.tiptop.screen.SharedFiles
import kotlinx.coroutines.delay

enum class Page { Home, Look, Settings, Help, Licences, Report }

/** Over the page with the computers, which rests behind it. */
internal val Page.isInFront get() = this == Page.Settings || this == Page.Help || this == Page.Licences || this == Page.Report

/** Where "Done" and the back gesture lead. */
internal val Page.back get() = when (this) { Page.Licences -> Page.Help; Page.Report -> Page.Settings; else -> Page.Home }

/** Without a computer there is no look to pick, and no "Done" to leave that page. */
internal fun Page.with(hasComputer: Boolean) = if (this == Page.Look && !hasComputer) Page.Home else this

/** `secret`: something on screen that no picture of the screen may show. `full`: hide the system's bars. */
@Composable
fun MainView(model: AppModel, askForNetwork: () -> Unit, sendLink: () -> Unit, sendFiles: () -> Unit, saveFiles: (SharedFiles.Copied) -> Unit, secret: (Boolean) -> Unit, full: (Boolean) -> Unit, screen: (RemoteScreenView?) -> Unit) {
    val viewer = model.viewer
    val account = model.account
    val notices = model.notices
    var page by rememberSaveable { mutableStateOf(Page.Home) }
    var signingIn by rememberSaveable { mutableStateOf(false) }
    var codeCanWait by rememberSaveable { mutableStateOf(false) }
    var typesPin by remember { mutableStateOf(false) }
    /** Asks whether to. */
    var removing by remember { mutableStateOf<ViewerService.Device?>(null) }
    /** The live picture is showing, and the page with the computers is gone from in front of it. */
    var uncovered by remember { mutableStateOf(false) }
    val session = viewer.session
    val isWelcome = showsWelcome(account?.phase, model.settings.skippedWelcome, viewer.devices.any { it.isPaired })
    val signing = account?.let { rememberSigningIn(it) }

    // The recovery code is typed while waiting.
    val showsCode = viewer.codeCheck != null || account?.recoveryCode != null || account?.request?.code != null || account?.phase is Account.Phase.Waiting
    val isSecret = session != null || showsCode || typesPin || (viewer.opening != null && viewer.stage is ViewerService.Stage.Pin)
    /** A page or card of the account is in front of everything, also of the other cards. */
    val accountAsks = account != null && (notices?.card != null || account.recoveryCode != null || account.request != null || account.phase is Account.Phase.Waiting || account.own.isOpen ||
        if (account.phase == Account.Phase.Active) account.needsNewRecoveryCode && !codeCanWait else signingIn)
    val report = model.report
    /** For what comes last of all, and never over something that is being opened. */
    val isFree = page == Page.Home && !isWelcome && viewer.opening == null && session == null && viewer.codeCheck == null && removing == null && report?.isAsking != true
    val offers = notices?.offersNow == true && isFree
    val asks = accountAsks || offers || viewer.codeCheck != null || removing != null || report?.isAsking == true
    if (report != null) AsksForReports(report, model.isInUse, session != null, isFree && !asks)
    LaunchedEffect(isSecret) { secret(isSecret) }
    LaunchedEffect(uncovered) { full(uncovered) }
    val focus = LocalFocusManager.current
    LaunchedEffect(asks, accountAsks) { if (asks) focus.clearFocus() }

    BackHandler(page != Page.Home) { page = page.back; if (page == Page.Home) typesPin = false }
    BackHandler(viewer.opening != null) { viewer.cancel() }
    BackHandler(session != null) { session?.leave() }

    Box(Modifier.fillMaxSize()) {
        if (session != null) Box(Modifier.behind(asks)) { CompositionLocalProvider(LocalReachable provides !asks) { SessionView(session, model.settings, sendFiles, saveFiles, screen) } }

        // In front of the picture until the camera is inside the screen, because the picture itself can't fade.
        val cover by animateFloatAsState(if (uncovered && session != null) 0f else 1f, tween(if (uncovered) 350 else 0), label = "cover")
        // Afterwards behind it, still where it was, so that coming out goes back the same way.
        Backdrop(Modifier.fillMaxSize().zIndex(if (cover > 0) 1f else -1f).graphicsLayer { alpha = cover }.behind(cover == 0f || page.isInFront || asks)) {
            CompositionLocalProvider(LocalReachable provides (cover > 0 && !asks && !page.isInFront)) { HomeView(viewer, model.settings, account, model.art, model.wallpapers, page, model.isBlocked, model.updates?.newer != null, signing.takeIf { isWelcome }, askForNetwork, sendLink, { page = it }, { signingIn = true }, { removing = it }) { uncovered = it } }
        }
        // Nothing else is in front of a computer that has no picture yet. Usually it comes before anyone could read this.
        var waits by remember(session) { mutableStateOf(false) }
        LaunchedEffect(session) { if (session != null) { delay(1000); waits = true } }
        AnimatedVisibility(waits && session?.hasPicture == false, Modifier.align(Alignment.BottomCenter).zIndex(1.5f).behind(asks), enter = fadeIn(tween(300)), exit = fadeOut(tween(200))) {
            val waiting = remember { session } ?: return@AnimatedVisibility
            Column(
                Modifier.safeDrawingPadding().padding(24.dp).background(Theme.colors.base, RoundedCornerShape(22.dp)).padding(start = 24.dp, top = 18.dp, end = 24.dp, bottom = 6.dp),
                Arrangement.spacedBy(8.dp), Alignment.CenterHorizontally,
            ) {
                Busy()
                Text("Waiting for ${waiting.computer.name}’s screen", align = TextAlign.Center)
                CompositionLocalProvider(LocalReachable provides !asks) { LinkButton("Leave") { waiting.leave() } }
            }
        }
        AnimatedVisibility(page == Page.Settings || page == Page.Report, Modifier.zIndex(2f).behind(asks || page == Page.Report), enter = fadeIn(tween(300)) + scaleIn(tween(300), 1.015f), exit = fadeOut(tween(300)) + scaleOut(tween(300), 1.015f)) {
            CompositionLocalProvider(LocalReachable provides (!asks && page != Page.Report)) { SettingsView(model, signingIn, { signingIn = true }, { typesPin = it }, { page = Page.Report }) { page = Page.Home; typesPin = false } }
        }
        // It stays behind the licences, at the same place.
        AnimatedVisibility(page == Page.Help || page == Page.Licences, Modifier.zIndex(2f).behind(asks || page == Page.Licences), enter = fadeIn(tween(300)) + scaleIn(tween(300), 1.015f), exit = fadeOut(tween(300)) + scaleOut(tween(300), 1.015f)) {
            CompositionLocalProvider(LocalReachable provides (!asks && page != Page.Licences)) { HelpView(model.updates, { page = Page.Licences }) { page = Page.Home } }
        }
        AnimatedVisibility(page == Page.Licences, Modifier.zIndex(2.5f).behind(asks), enter = fadeIn(tween(300)), exit = fadeOut(tween(300))) { CompositionLocalProvider(LocalReachable provides !asks) { LicencesView { page = page.back } } }
        AnimatedVisibility(page == Page.Report, Modifier.zIndex(2.5f).behind(asks), enter = fadeIn(tween(300)), exit = fadeOut(tween(300))) { CompositionLocalProvider(LocalReachable provides !asks) { LastReportPage(report?.last) { page = page.back } } }
        AnimatedVisibility(report?.isAsking == true, Modifier.zIndex(3f).behind(accountAsks), enter = fadeIn(tween(300)), exit = fadeOut(tween(200))) {
            if (report != null) CompositionLocalProvider(LocalReachable provides !accountAsks) { BackHandler(!accountAsks) { report.answer(false) }; ReportCard(report::answer) }
        }
        AnimatedVisibility(viewer.codeCheck != null, Modifier.zIndex(3f).behind(accountAsks), enter = fadeIn(tween(300)), exit = fadeOut(tween(200))) {
            // Kept while the card fades away.
            val check = remember { viewer.codeCheck } ?: return@AnimatedVisibility
            CompositionLocalProvider(LocalReachable provides !accountAsks) {
                HeldCard(codeTitle(check.host), pickedNote(check.picked, check.host)) {
                    BackHandler(!accountAsks) { viewer.answerCode(false) }
                    CodeText(check.code)
                    MainButton("Yes, pair") { viewer.answerCode(true) }
                    LinkButton("No") { viewer.answerCode(false) }
                }
            }
        }
        AnimatedVisibility(removing != null, Modifier.zIndex(3f).behind(accountAsks), enter = fadeIn(tween(300)), exit = fadeOut(tween(200))) {
            val device = remember { removing } ?: return@AnimatedVisibility
            BackHandler(!accountAsks) { removing = null }
            CompositionLocalProvider(LocalReachable provides !accountAsks) { Question("Remove ${device.name}?", "To open it again, pair with it again.", "Remove", { removing = null }) { viewer.remove(device) } }
        }
        if (account != null) Box(Modifier.zIndex(4f)) { AccountCards(account, signing!!, signingIn, isWelcome, codeCanWait, notices, offers, { codeCanWait = true }) { signingIn = false } }
    }
}

/** The app is starting, or it can't. */
@Composable
fun CannotStart(title: String?, note: String?, button: String?, action: () -> Unit) = Backdrop(Modifier.fillMaxSize()) {
    if (title != null) Column(Modifier.align(Alignment.Center).padding(28.dp).widthIn(max = 420.dp), Arrangement.spacedBy(10.dp), Alignment.CenterHorizontally) {
        Text(title, size = Theme.title, weight = FontWeight.SemiBold, align = TextAlign.Center)
        if (note != null) Text(note, color = Theme.colors.soft, align = TextAlign.Center)
        if (button != null) MainButton(button, Modifier.padding(top = 12.dp), action = action)
    }
}
