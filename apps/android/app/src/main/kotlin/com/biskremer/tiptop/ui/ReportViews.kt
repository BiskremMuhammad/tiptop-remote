package com.biskremer.tiptop.ui

import androidx.activity.compose.LocalActivity
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.Image
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.scale
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.R
import com.biskremer.tiptop.TiptopLink
import com.biskremer.tiptop.WeeklyNote
import com.biskremer.tiptop.WeeklyReport
import com.biskremer.tiptop.account.SignIn
import kotlinx.coroutines.delay

// The weekly report, as people see it. What is in it and when it goes says `WeeklyReport`. The words are the owner's.

/**
 * Lets the question come, last of all and only when nothing else is going on: `mayAsk`. By then the way out of the computer is over.
 * Whoever just came back wants something else first. And somebody has to see it, because it comes only once.
 */
@Composable
internal fun AsksForReports(report: WeeklyReport, isInUse: Boolean, isOpen: Boolean, mayAsk: Boolean) {
    var isBack by remember { mutableStateOf(true) }
    val before = remember { booleanArrayOf(false, false) }
    LaunchedEffect(isInUse, isOpen) {
        if (isInUse && !before[0]) isBack = true else if (isInUse && before[1] && !isOpen) isBack = false
        before[0] = isInUse
        before[1] = isOpen
    }
    val comes = mayAsk && isInUse && report.isDue
    LaunchedEffect(comes, isBack) {
        if (!comes) return@LaunchedEffect
        delay(if (isBack) 10_000 else 1000)
        report.ask()
    }
}

/** Comes once. Both answers look the same, and going back is "Don’t share". */
@Composable
internal fun ReportCard(answer: (Boolean) -> Unit) = HeldCard(
    "Help make Tiptop better", {
        Text("Once a week, this device can tell us how well Tiptop works for you and which parts you use, so we know what to fix first.", color = Theme.colors.soft, align = TextAlign.Center)
        Text("Your name, your account, your screen and what you type are never part of it.", align = TextAlign.Center)
    },
    Crown(52.dp, 98.dp, 0.88f) { Image(painterResource(R.drawable.letter), null, Modifier.width(172.dp)) },
) {
    val no = @Composable { modifier: Modifier -> EvenButton("Don’t share", modifier) { answer(false) } }
    val yes = @Composable { modifier: Modifier -> EvenButton("Share", modifier) { answer(true) } }
    if (LocalDensity.current.fontScale > 1.3f) Column(Modifier.fillMaxWidth().padding(top = 12.dp), Arrangement.spacedBy(8.dp)) { no(Modifier.fillMaxWidth()); yes(Modifier.fillMaxWidth()) }
    else Row(Modifier.fillMaxWidth().padding(top = 12.dp), Arrangement.spacedBy(12.dp)) { no(Modifier.weight(1f)); yes(Modifier.weight(1f)) }
    ReportLink(TextAlign.Center)
}

/**
 * To the part of our privacy page about this, in the browser. Beginning where the words above it do, when they don't stand in the middle.
 * `isClose`: right below them, as the words of every row. What can be pressed stays as high as a finger needs.
 */
@Composable
private fun ReportLink(align: TextAlign, isClose: Boolean = false) = Column(horizontalAlignment = if (align == TextAlign.Center) Alignment.CenterHorizontally else Alignment.Start) {
    val activity = LocalActivity.current
    var hasNoBrowser by remember { mutableStateOf(false) }
    val taps = remember { MutableInteractionSource() }
    val pressed by taps.collectIsPressedAsState()
    val words = remember { intArrayOf(0) }
    val close = if (!isClose) Modifier else Modifier.layout { link, room -> link.measure(room).let { layout(it.width, words[0]) { it.place(0, (words[0] - it.height) / 2) } } }
    Box(close.alpha(if (pressed) 0.6f else 1f).heightIn(min = 48.dp).tap(label = "$MORE. Opens in your browser", source = taps) { hasNoBrowser = activity != null && !SignIn.showsPage(activity, TiptopLink.REPORT) }, Alignment.CenterStart) {
        Text(MORE, Modifier.layout { text, room -> text.measure(room).let { words[0] = it.height; layout(it.width, it.height) { it.place(0, 0) } } }, size = Theme.small, color = Theme.colors.accent, align = align)
    }
    if (hasNoBrowser) Text("This $thisDevice has no browser.", Modifier.semantics { liveRegion = LiveRegionMode.Polite }, size = Theme.small, color = Theme.colors.accent, align = align)
}
private const val MORE = "See what we collect and why"

/** In Settings: the switch, and while it is on, what went out last. */
@Composable
internal fun ReportRows(report: WeeklyReport, showLast: () -> Unit) = Column {
    Row(Modifier.fillMaxWidth().heightIn(min = 68.dp).padding(vertical = 4.dp), Arrangement.spacedBy(20.dp), Alignment.CenterVertically) {
        Column(Modifier.weight(1f).padding(vertical = 8.dp)) {
            Text(SHARE, weight = FontWeight.Medium)
            ReportLink(TextAlign.Start, isClose = true)
        }
        Switch(SHARE, report.isOn, report::set)
    }
    AnimatedVisibility(report.isOn) {
        Column {
            Line()
            val sent = report.last
            if (sent == null) SettingRow(LAST, "Nothing sent yet.") else {
                val taps = remember { MutableInteractionSource() }
                val pressed by taps.collectIsPressedAsState()
                val turned = if (LocalLayoutDirection.current == LayoutDirection.Rtl) -1f else 1f
                Box(Modifier.alpha(if (pressed) 0.6f else 1f).tap(source = taps, action = showLast)) {
                    SettingRow(LAST, "Sent on ${WeeklyNote.day(sent.on)}") { Box(Modifier.scale(turned, 1f)) { Icon(Icon.Chevron, 16.dp, Theme.colors.soft) } }
                }
            }
        }
    }
}
private const val SHARE = "Share how Tiptop works for you"
private const val LAST = "See the last report"

/** All of what was sent, in words. */
@Composable
internal fun LastReportPage(last: WeeklyReport.Sent?, back: () -> Unit) = Backdrop(Modifier.fillMaxSize()) {
    // Android may bring this page back when the report is gone.
    LaunchedEffect(last == null) { if (last == null) back() }
    ScrollingPage(back, 4.dp, way = "Back") {
        if (last != null) Column(Modifier.widthIn(max = 592.dp).fillMaxWidth().padding(horizontal = 16.dp), Arrangement.spacedBy(16.dp), Alignment.CenterHorizontally) {
            Column(Modifier, Arrangement.spacedBy(4.dp), Alignment.CenterHorizontally) {
                Text("The last report", Modifier.semantics { heading() }, size = Theme.title, weight = FontWeight.SemiBold, align = TextAlign.Center)
                Text("Sent on ${WeeklyNote.day(last.on)}. This is all of it.", color = Theme.colors.soft, align = TextAlign.Center)
            }
            Panel {
                for ((place, row) in last.note.rows.withIndex()) {
                    if (place > 0) Line()
                    WordsAndEnd(16.dp, Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}.padding(vertical = 4.dp).heightIn(min = 30.dp), isRoomy = true, words = { Text(row.name) }) { Text(row.value, color = Theme.colors.soft, align = TextAlign.End) }
                }
            }
        }
    }
}
