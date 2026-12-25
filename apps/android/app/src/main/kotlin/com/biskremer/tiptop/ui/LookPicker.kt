package com.biskremer.tiptop.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.RealWallpapers
import com.biskremer.tiptop.ViewerService
import kotlin.math.roundToInt
import kotlinx.coroutines.withTimeoutOrNull

/** So many shapes fit side by side. */
internal const val ONE_ROW = 5
/** What the switch for the wallpaper takes. */
internal const val SWITCH_ROW = 53f

/** How far to scroll so that this row is in the middle, or as near to it as it goes. `most`: how far one can scroll. `under`: what scrolls along under the rows. */
internal fun scrollFor(row: Int, rows: Int, most: Int, room: Int, under: Int = 0) = ((row + 0.5f) * (most + room - under) / rows - room / 2f).roundToInt().coerceIn(0, most)

/** One that was never opened has no wallpaper here, and the engine keeps no switch for it. */
internal fun hasSwitch(device: ViewerService.Device?, wallpapers: RealWallpapers) = wallpapers.hasSwitches && device?.isPaired == true

/** Pick a shape, then a finish, and whether its wallpaper shows. When there isn't room for all of it, the shapes scroll, and in a low window all of it but the kinds. */
@Composable
fun LookPicker(device: ViewerService.Device, art: DeviceArt, wallpapers: RealWallpapers, isNarrow: Boolean, pick: (DeviceLook) -> Unit, done: () -> Unit) = BoxWithConstraints(contentAlignment = Alignment.Center) {
    // Larger letters need a little more.
    val isLow = maxHeight < (LOW_LOOKS + 20 * (LocalDensity.current.fontScale - 1)).dp
    val look = device.look
    val lit = wallpapers.on(device.id, device.system)
    val shape = RoundedCornerShape(26.dp)
    // Everything one can tap is 48 high, so the spaces look larger than they are here.
    Column(
        Modifier.padding(horizontal = 12.dp).widthIn(max = 680.dp).fillMaxWidth().semantics { paneTitle = "Change look" }.lifted(shape).background(Theme.colors.panel, shape).padding(start = 14.dp, end = 14.dp, top = 17.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            // The app guesses the kind; this is for when it guessed wrong.
            for (kind in DeviceLook.Kind.entries) {
                val on = kind == look.kind
                Box(
                    Modifier.size(54.dp, 48.dp).semantics { selected = on }.tap(label = kind.label) { if (!on) pick(DeviceLook(kind, kind.shapes.keys.first(), look.finish)) }
                        .padding(horizontal = 2.dp, vertical = 3.dp).background(if (on) Theme.colors.fill else Color.Transparent, RoundedCornerShape(10.dp)),
                    Alignment.Center,
                ) { Icon(kind.icon, 20.dp, if (on) Theme.colors.text else Theme.colors.soft) }
            }
            Spacer(Modifier.weight(1f))
            LinkButton("Done", action = done)
        }
        val shapes = look.kind.shapes.toList()
        val columns = if (shapes.size <= ONE_ROW) shapes.size else if (isNarrow) 3 else 6
        val scroll = rememberScrollState()
        var under by remember { mutableIntStateOf(0) }
        // The chosen one is there to see when the page opens, also while that still grows. Whoever scrolls ends this.
        LaunchedEffect(look.kind, isLow) {
            val row = shapes.indexOfFirst { it.first == look.shape } / columns
            withTimeoutOrNull(1000) { snapshotFlow { Triple(scroll.maxValue, scroll.viewportSize, if (isLow) under else 0) }.collect { (most, room, rest) -> if (most != Int.MAX_VALUE) scroll.scrollTo(scrollFor(row, (shapes.size + columns - 1) / columns, most, room, rest)) } }
        }
        Column(Modifier.padding(top = 11.dp).weight(1f, fill = false).verticalScroll(scroll), Arrangement.spacedBy(4.dp)) {
            for (row in shapes.chunked(columns)) Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(4.dp)) {
                for ((id, name) in row) {
                    val one = look.copy(shape = id)
                    val on = one == look
                    val picture = produceState<ImageBitmap?>(null, one, lit) { value = art.thumbnail(one, lit) }.value
                    Column(
                        Modifier.weight(1f).semantics { selected = on }.tap(RoundedCornerShape(14.dp)) { pick(one) }.background(if (on) Theme.colors.fill else Color.Transparent, RoundedCornerShape(14.dp)).padding(horizontal = 4.dp, vertical = 8.dp),
                        Arrangement.spacedBy(4.dp), Alignment.CenterHorizontally,
                    ) {
                        // Three side by side would be too high if they were as wide as they can be.
                        Box(if (columns == 3) Modifier.fillMaxWidth().height(46.5.dp) else Modifier.fillMaxWidth().aspectRatio(1.25f), Alignment.Center) { if (picture != null) Image(picture, null, Modifier.fillMaxSize()) }
                        Text(name, size = Theme.small * 0.9f, color = if (on) Theme.colors.text else Theme.colors.soft, lines = 1, shrinks = true)
                    }
                }
                repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
            }
            if (isLow) Column(Modifier.fillMaxWidth().onSizeChanged { under = it.height }) { FinishAndWallpaper(device, wallpapers, pick) }
        }
        if (!isLow) FinishAndWallpaper(device, wallpapers, pick)
    }
}

@Composable
private fun ColumnScope.FinishAndWallpaper(device: ViewerService.Device, wallpapers: RealWallpapers, pick: (DeviceLook) -> Unit) {
    val look = device.look
    Row(Modifier.align(Alignment.CenterHorizontally).padding(top = 9.dp), Arrangement.spacedBy(2.dp)) {
        for (finish in DeviceLook.Finish.entries) {
            val on = finish == look.finish
            Box(Modifier.size(48.dp).semantics { selected = on }.tap(CircleShape, label = finish.name) { pick(look.copy(finish = finish)) }, Alignment.Center) {
                Box(Modifier.size(38.dp).border(if (on) 1.5.dp else 0.dp, if (on) Theme.colors.accent else Color.Transparent, CircleShape).padding(5.dp).background(finish.swatch, CircleShape).border(1.dp, Theme.colors.line, CircleShape))
            }
        }
    }
    if (hasSwitch(device, wallpapers)) WallpaperRow(device.id, wallpapers) else Spacer(Modifier.height(29.dp))
}

@Composable
private fun WallpaperRow(id: String, wallpapers: RealWallpapers) = Column(Modifier.padding(top = 11.dp, bottom = 14.dp)) {
    Line()
    val isOn = wallpapers.isOn
    // Read as one: the words belong to the switch, or to "Off in Settings".
    Row(Modifier.fillMaxWidth().then(if (isOn) Modifier else Modifier.semantics(mergeDescendants = true) {}).heightIn(min = 56.dp).padding(horizontal = 4.dp), Arrangement.spacedBy(20.dp), Alignment.CenterVertically) {
        Text("Real wallpaper", Modifier.weight(1f).then(if (isOn) Modifier.semantics { hideFromAccessibility() } else Modifier), color = if (isOn) Theme.colors.text else Theme.colors.soft)
        if (isOn) Switch("Real wallpaper", wallpapers.isOnFor(id)) { wallpapers.set(id, it) } else Text("Off in Settings", size = Theme.small, color = Theme.colors.soft)
    }
}
