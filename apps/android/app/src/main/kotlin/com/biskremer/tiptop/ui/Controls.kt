package com.biskremer.tiptop.ui

import android.content.res.Configuration
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusTarget
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.dismiss
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.Settings
import com.biskremer.tiptop.isolated
import com.biskremer.tiptop.engine.Display
import com.biskremer.tiptop.screen.OwnKey
import com.biskremer.tiptop.screen.RemoteSession
import com.biskremer.tiptop.screen.SharedFiles
import com.biskremer.tiptop.screen.Usages
import com.biskremer.tiptop.screen.Viewport
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * What one can do while a computer is open. `step`: larger, smaller, or without either back to all of the picture.
 * `isLow`: a phone on its side, where it is wide so that nothing has to scroll. `saysName`: no bar does.
 */
@Composable
fun Controls(
    session: RemoteSession, settings: Settings, displays: List<Display>, shown: UInt?, choose: (Display) -> Unit, zoom: Float, step: (Boolean?) -> Unit, isLow: Boolean, saysName: Boolean, modifier: Modifier, send: () -> Unit, save: (SharedFiles.Copied) -> Unit,
    type: () -> Unit, tips: () -> Unit, close: () -> Unit,
) {
    val shape = RoundedCornerShape(26.dp)
    val hasLargeText = LocalDensity.current.fontScale > 1.3f
    Column(
        modifier.widthIn(max = if (isLow) 580.dp else 320.dp).fillMaxWidth().lifted(shape).background(Theme.colors.panel, shape).border(1.dp, Theme.colors.line, shape)
            // A press between the buttons isn't one outside.
            .pointerInput(Unit) {}.takesKeys {
                val number = Usages.of(it.nativeKeyEvent)?.let { key -> OwnKey.letter(key, 0, true) }?.digitToIntOrNull()
                if (it.nativeKeyEvent.keyCode == android.view.KeyEvent.KEYCODE_ESCAPE) { if (it.isDown) close(); true }
                else if (number != null && displays.isNotEmpty()) { if (it.isDown) displays.getOrNull(number - 1)?.let(choose); true }
                else false
            }
            .semantics { paneTitle = "Controls"; dismiss { close(); true } }.padding(16.dp),
    ) {
        Column(Modifier.weight(1f, fill = false).scrolls(rememberScrollState())) {
            if (saysName) Column(Modifier.fillMaxWidth().padding(top = 10.dp, bottom = 16.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(session.computer.name, Modifier.semantics { heading() }, weight = FontWeight.SemiBold, align = TextAlign.Center, lines = if (hasLargeText) 2 else 1)
                if (session.isSlow) Text("Slow connection", Modifier.semantics { liveRegion = LiveRegionMode.Polite }, size = Theme.small, color = Theme.colors.soft)
            }
            val hasTouch = LocalConfiguration.current.touchscreen != Configuration.TOUCHSCREEN_NOTOUCH
            // A phone on its side has no height to spare: the displays stand beside the choice.
            val isBeside = isLow && hasTouch && !hasLargeText
            if (displays.isNotEmpty() && !isBeside) DisplayPicker(displays, shown, session.pictures, Modifier.padding(bottom = 16.dp), choose = choose)
            if (hasTouch) Row(Modifier.fillMaxWidth().padding(bottom = 12.dp), Arrangement.spacedBy(12.dp)) {
                val isMouse = settings.fingerIsMouse
                if (displays.isNotEmpty() && isBeside) DisplayPicker(displays, shown, session.pictures, inRow = true, choose = choose)
                Column(Modifier.weight(1f), Arrangement.spacedBy(8.dp), Alignment.CenterHorizontally) {
                    Choice(listOf(false to "Touch", true to "Mouse"), isMouse, Modifier.fillMaxWidth(), isWide = true) { settings.fingerIsMouse = it }
                    Text(if (isMouse) "Your finger moves the pointer" else "Tap where you want to click", size = Theme.small, color = Theme.colors.soft, align = TextAlign.Center)
                }
            }
            if (hasTouch || displays.isNotEmpty()) Line()
            ZoomRow(zoom, step)
            Line()
            if (hasKeyboard()) {
                Row(Modifier.fillMaxWidth().heightIn(min = 52.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                    Text("Alt works as Command", Modifier.weight(1f))
                    Switch("Alt works as Command", settings.altIsCommand) { settings.altIsCommand = it }
                }
                Line()
            }
            val files = session.files
            val name = isolated(session.computer.name)
            val copied = files.copied
            val tiles = listOf<@Composable (Modifier) -> Unit>(
                { Tile(Icon.Send, "Send files", it, "to $name", enabled = files.isFree) { close(); send() } },
                {
                    if (copied == null) Tile(Icon.Get, "Get files", it, "from $name", enabled = files.isFree) { close(); files.ask() }
                    else {
                        val many = if (copied.count > 1) "Get ${copied.count} files" else "Get 1 file"
                        Tile(Icon.Get, many, it, isolated(copied.name) + if (copied.count > 1) " …" else "", "$many, ${name(copied)}", isOffer = true, enabled = files.isFree) { close(); save(copied) }
                    }
                },
                { Tile(Icon.Keyboard, "Keyboard", it, action = type) },
                { Tile(Icon.Tips, "Tips", it, action = tips) },
            )
            Column(Modifier.padding(vertical = 12.dp), Arrangement.spacedBy(8.dp)) {
                for (row in tiles.chunked(if (hasLargeText) 1 else if (isLow) 4 else 2)) Row(Modifier.fillMaxWidth().height(IntrinsicSize.Max), Arrangement.spacedBy(8.dp)) { for (tile in row) tile(Modifier.weight(1f).fillMaxHeight()) }
            }
        }
        MainButton("Leave", Modifier.fillMaxWidth()) { session.leave() }
    }
}

/** For a screen reader one thing with a value, changed as everywhere on the phone. */
@Composable
private fun ZoomRow(zoom: Float, step: (Boolean?) -> Unit) {
    val percent = percent(zoom)
    val place = Viewport.STEPS.indices.minBy { abs(Viewport.STEPS[it] - zoom) }.toFloat()
    Row(
        Modifier.fillMaxWidth().heightIn(min = 56.dp).clearAndSetSemantics {
            contentDescription = "Zoom"
            stateDescription = if (percent == 100) "Fit" else "$percent percent"
            progressBarRangeInfo = ProgressBarRangeInfo(place, 0f..Viewport.STEPS.lastIndex.toFloat(), Viewport.STEPS.size - 2)
            setProgress { if (it != place) step(it > place); it != place }
        },
        Arrangement.spacedBy(8.dp), Alignment.CenterVertically,
    ) {
        Text("Zoom", Modifier.weight(1f))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Step(Icon.Minus, percent > 100) { step(false) }
            Box(Modifier.sizeIn(minWidth = 66.dp, minHeight = 48.dp).tap(enabled = percent > 100) { step(null) }, Alignment.Center) { Text(if (percent == 100) "Fit" else "$percent\u00A0%", weight = FontWeight.Medium, lines = 1) }
            Step(Icon.Plus, zoom < Viewport.FURTHEST) { step(true) }
        }
    }
}

internal fun percent(zoom: Float) = (zoom * 100).roundToInt()

@Composable
private fun Step(icon: Icon, enabled: Boolean, action: () -> Unit) = RoundedCornerShape(14.dp).let {
    Box(Modifier.size(48.dp).alpha(if (enabled) 1f else 0.35f).tap(it, enabled, action = action).background(Theme.colors.fill, it), Alignment.Center) { Icon(icon, 16.dp) }
}

/** `isOffer`: there is something to get. `said`: in other words for a screen reader. */
@Composable
private fun Tile(icon: Icon, title: String, modifier: Modifier, note: String = "", said: String? = null, isOffer: Boolean = false, enabled: Boolean = true, action: () -> Unit) {
    val shape = RoundedCornerShape(14.dp)
    val color = if (isOffer) Theme.colors.accent else Theme.colors.text
    Column(
        modifier.heightIn(min = 60.dp).alpha(if (enabled) 1f else 0.35f).tap(shape, enabled, said, action = action).background(Theme.colors.fill, shape).padding(8.dp),
        Arrangement.spacedBy(4.dp, Alignment.CenterVertically), Alignment.CenterHorizontally,
    ) {
        Icon(icon, 20.dp, color)
        Text(title, size = Theme.small, weight = if (isOffer) FontWeight.SemiBold else FontWeight.Medium, color = color, align = TextAlign.Center)
        // The middle of a name can only be cut out of a single line.
        val lines = if (LocalDensity.current.fontScale > 1.3f) 2 else 1
        if (note.isNotEmpty()) Text(note, size = Theme.small, color = if (isOffer) color else Theme.colors.soft, align = TextAlign.Center, lines = lines, cut = if (isOffer && lines == 1) TextOverflow.MiddleEllipsis else TextOverflow.Ellipsis)
    }
}

/** A real one, connected and in use. */
@Composable
private fun hasKeyboard() = LocalConfiguration.current.run { keyboard == Configuration.KEYBOARD_QWERTY && hardKeyboardHidden != Configuration.HARDKEYBOARDHIDDEN_YES }

internal val KeyEvent.isDown get() = nativeKeyEvent.action == android.view.KeyEvent.ACTION_DOWN

/** While it is in front, a connected keyboard is for it. */
@Composable
internal fun Modifier.takesKeys(key: (KeyEvent) -> Boolean): Modifier {
    val focus = remember { FocusRequester() }
    val isReachable = LocalReachable.current
    LaunchedEffect(isReachable) { if (isReachable) focus.requestFocus() }
    return onPreviewKeyEvent { isReachable && key(it) }.focusRequester(focus).focusProperties { canFocus = isReachable }.focusTarget()
}

/** Any press, when the last finger is up again, so that nothing of it reaches what is behind. Not one that scrolled. */
internal fun Modifier.closes(action: () -> Unit) = pointerInput(Unit) {
    awaitEachGesture {
        awaitFirstDown(requireUnconsumed = false)
        var hasScrolled = false
        do {
            val event = awaitPointerEvent(PointerEventPass.Final)
            if (event.type == PointerEventType.Move && event.changes.any { it.isConsumed }) hasScrolled = true
        } while (event.changes.any { it.pressed })
        if (!hasScrolled) action()
    }
}
