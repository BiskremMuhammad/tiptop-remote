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
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import com.biskremer.tiptop.RealWallpapers
import com.biskremer.tiptop.ViewerService
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.withTimeoutOrNull

/** So many shapes fit side by side. */
internal const val ONE_ROW = 5
/** What the switch for the wallpaper takes. */
internal const val SWITCH_ROW = 53f

/** How far to scroll so that this row is in the middle, or as near to it as it goes. `most`: how far one can scroll. `under`: what scrolls along under the rows. */
internal fun scrollFor(row: Int, rows: Int, most: Int, room: Int, under: Int = 0) = ((row + 0.5f) * (most + room - under) / rows - room / 2f).roundToInt().coerceIn(0, most)

/** The names of the shapes grow no further than this with the owner's letters. */
private const val MOST_NAMES = 1.25f

/**
 * How high everything in the looks is, in dp, in a card with this much room across. When it doesn't all fit, the lower edge cuts
 * through something one can see. Between two rows it would look like the end. `fonts`: how large the owner has the letters.
 */
internal class LookParts(wide: Float, shapes: Int, hasSwitch: Boolean, isNarrow: Boolean, private val fonts: Float) {
    val columns = if (shapes <= ONE_ROW) max(1, shapes) else if (isNarrow) 3 else 6
    /** Beside a computer in a small window the names need all there is. */
    val padding = if (wide <= SIDE_LOOKS) 1f else 4f
    /** For a picture and its name, across. */
    val inside = (min(wide - 24, 680f) - 28 - 4 * (columns - 1)) / columns - 2 * padding
    // Three side by side would be too high if they were as wide as they can be.
    val picture = if (columns == 3) 46.5f else inside * 0.8f
    val letters = 12.6f * min(fonts, MOST_NAMES)
    val name = letters * 1.32f
    private val row = 8 + picture + 4 + name + 8
    private val rows = (shapes + columns - 1) / columns
    private val under = KINDS + rows * (row + 4) - 4
    private val rest = COLOURS + 29 + if (hasSwitch) SWITCH_ROW else 0f
    val all = under + rest
    private val shapesSeen = List(rows) { (KINDS + it * (row + 4)).let { top -> top + 8..top + row - 8 } }
    /** From where to where one sees something: the shapes with their names, the colours, the switch. */
    val seen = shapesSeen + listOf(under + 19..under + 47) + if (hasSwitch) listOf(under + COLOURS + 25..under + COLOURS + 55) else emptyList()

    /** Colours and switch scroll with the shapes: there isn't room for them under a whole row. Or the letters are large, and may need more than this. */
    fun isLow(room: Float) = fonts > 1.3f || room < KINDS + row + rest
    /** The lower edge, when there is this much room. */
    fun edge(room: Float) = if (room >= all) room else if (isLow(room)) cut(seen, room) else cut(shapesSeen, room - rest) + rest
    private fun cut(seen: List<ClosedFloatingPointRange<Float>>, room: Float) = seen.filter { room >= it.start + 6 }.maxOfOrNull { min(room, it.endInclusive - 4) } ?: room
}

/** From the top to the first row of shapes, and what the colours take. */
private const val KINDS = 76f
private const val COLOURS = 57f

/** One that was never opened has no wallpaper here, and the engine keeps no switch for it. */
internal fun hasSwitch(device: ViewerService.Device?, wallpapers: RealWallpapers) = wallpapers.hasSwitches && device?.isPaired == true

/** Nothing until its own picture is there, never the one of another shape that was in the same place. In another finish the old one stays that long. */
@Composable
internal fun <T : Any> pictureOf(look: DeviceLook, lit: Lit?, load: suspend (DeviceLook, Lit?) -> T?): T? =
    key(look.hint) { produceState<T?>(null, look, lit) { value = load(look, lit) }.value }

/** Pick a shape, then a finish, and whether its wallpaper shows. When there isn't room for all of it, the shapes scroll, and in a low window all of it but the kinds. */
@Composable
fun LookPicker(device: ViewerService.Device, art: DeviceArt, wallpapers: RealWallpapers, isNarrow: Boolean, pick: (DeviceLook) -> Unit, done: () -> Unit) = BoxWithConstraints(contentAlignment = Alignment.Center) {
    val look = device.look
    val shapes = look.kind.shapes.toList()
    val density = LocalDensity.current
    val parts = LookParts(maxWidth.value, shapes.size, hasSwitch(device, wallpapers), isNarrow, density.fontScale)
    val isLow = parts.isLow(maxHeight.value)
    // All names in the size that the longest one needs.
    val measurer = rememberTextMeasurer()
    val names = remember(shapes, density, parts.inside) {
        with(density) {
            // Measured in each size and just as they are drawn: a letter's width is rounded, and a line in a narrow space may need more than a free one.
            val room = Constraints(maxWidth = (parts.inside.dp.roundToPx() - 3).coerceAtLeast(0))
            fun fits(high: Float) = shapes.all { (_, name) ->
                val style = TextStyle(fontSize = high.dp.toSp(), fontFamily = FontFamily.Default, lineHeight = 1.32.em, letterSpacing = 0.em)
                measurer.measure(name, style, TextOverflow.Ellipsis, maxLines = 1, constraints = room).run { !hasVisualOverflow && !isLineEllipsized(0) }
            }
            generateSequence(parts.letters) { it * 0.96f }.first { it < 7 || fits(it) }.dp.toSp()
        }
    }
    val lit = wallpapers.on(device.id, device.system)
    val shape = RoundedCornerShape(26.dp)
    // Everything one can tap is 48 high, so the spaces look larger than they are here.
    Column(
        Modifier.padding(horizontal = 12.dp).widthIn(max = 680.dp).fillMaxWidth().heightIn(max = parts.edge(maxHeight.value).dp).semantics { paneTitle = "Change look" }.lifted(shape).background(Theme.colors.panel, shape).padding(start = 14.dp, end = 14.dp, top = 17.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            // The app guesses the kind; this is for when it guessed wrong. "Done" has its room first.
            Row(Modifier.weight(1f)) { for (kind in DeviceLook.Kind.entries) {
                val on = kind == look.kind
                Box(
                    Modifier.weight(1f, fill = false).size(54.dp, 48.dp).semantics { selected = on }.tap(label = kind.label) { if (!on) pick(DeviceLook(kind, kind.shapes.keys.first(), look.finish)) }
                        .padding(horizontal = 2.dp, vertical = 3.dp).background(if (on) Theme.colors.fill else Color.Transparent, RoundedCornerShape(10.dp)),
                    Alignment.Center,
                ) { Icon(kind.icon, 20.dp, if (on) Theme.colors.text else Theme.colors.soft) }
            } }
            LinkButton("Done", action = done)
        }
        val columns = parts.columns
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
                    val picture = pictureOf(one, lit, art::thumbnail)
                    Column(
                        Modifier.weight(1f).semantics { selected = on }.tap(RoundedCornerShape(14.dp)) { pick(one) }.background(if (on) Theme.colors.fill else Color.Transparent, RoundedCornerShape(14.dp)).padding(horizontal = parts.padding.dp, vertical = 8.dp),
                        Arrangement.spacedBy(4.dp), Alignment.CenterHorizontally,
                    ) {
                        Box(Modifier.fillMaxWidth().height(parts.picture.dp), Alignment.Center) { if (picture != null) Image(picture, null, Modifier.fillMaxSize()) }
                        Box(Modifier.height(parts.name.dp), Alignment.Center) { Text(name, size = names, color = if (on) Theme.colors.text else Theme.colors.soft, lines = 1) }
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
