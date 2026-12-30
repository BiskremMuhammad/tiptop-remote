package com.biskremer.tiptop.ui

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.absoluteOffset
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentSize
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.AbsoluteAlignment
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.isTraversalGroup
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.traversalIndex
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.engine.Display
import com.biskremer.tiptop.screen.DisplayShapes
import com.biskremer.tiptop.screen.SmallPictures

/**
 * Which display one sees: the label and one shape for each, as they stand on the desk. Only for two or more. `shown`: the one on the screen.
 * `inRow`: all equally big, for the column on a phone on its side. `high`: the most the shapes may take.
 */
@Composable
fun DisplayPicker(displays: List<Display>, shown: UInt?, pictures: SmallPictures<ImageBitmap>, modifier: Modifier = Modifier, inRow: Boolean = false, high: Float = 96f, choose: (Display) -> Unit) = Column(modifier.semantics { contentDescription = "Displays"; isTraversalGroup = true }) {
    DisposableEffect(pictures) { pictures.opened(); onDispose { pictures.closed() } }
    Box(Modifier.heightIn(min = 20.dp).clearAndSetSemantics {}, Alignment.CenterStart) { Text("Displays", size = Theme.small, weight = FontWeight.Medium, color = Theme.colors.soft, lines = 1) }
    BoxWithConstraints(Modifier.padding(top = if (inRow) 4.dp else 8.dp).then(if (inRow) Modifier.width(rowWidth(displays.size).dp) else Modifier.fillMaxWidth())) {
        val spots = if (inRow) DisplayShapes.rows(displays, maxWidth.value) else DisplayShapes.spots(displays, maxWidth.value, high)
        // From the left in every language: this is the real desk.
        Box(Modifier.align(Alignment.Center).size(spots.maxOf { it.right }.dp, spots.maxOf { it.bottom }.dp)) {
            for ((index, display) in displays.withIndex()) Shape(index, display.id == shown, pictures.all[display.id], spots[index], Modifier.align(AbsoluteAlignment.TopLeft)) { choose(display) }
        }
    }
}

/** At most four beside each other, so that the choice between touch and mouse keeps its room. */
private fun rowWidth(count: Int) = if (count > 3) minOf(count, 4) * 56f - 4 else count * 80f - 4

@Composable
private fun Shape(index: Int, isShown: Boolean, picture: ImageBitmap?, spot: DisplayShapes.Spot, modifier: Modifier, choose: () -> Unit) {
    val shape = RoundedCornerShape(10.dp)
    val name = if (index == 0) "Display 1, main" else "Display ${index + 1}"
    Box(
        modifier.absoluteOffset(spot.left.dp, spot.top.dp).size(spot.width.dp, spot.height.dp).semantics { selected = isShown; role = Role.RadioButton; traversalIndex = index.toFloat() }.tap(shape, label = name, action = choose)
            .then(if (isShown) Modifier.border(2.dp, Theme.colors.accent, shape).padding(2.dp).border(1.dp, Theme.colors.panel, RoundedCornerShape(8.dp)).padding(1.dp).background(Theme.colors.fill, RoundedCornerShape(7.dp)) else Modifier.background(Theme.colors.fill, shape)),
        AbsoluteAlignment.BottomLeft,
    ) {
        val light by animateFloatAsState(if (picture == null) 0f else 1f, tween(250), label = "picture")
        // Where all are equally big, its edges are cut. Much smaller than it is, it needs the better way to shrink.
        if (picture != null) Image(picture, null, Modifier.matchParentSize().graphicsLayer { alpha = light }.clip(RoundedCornerShape(if (isShown) 7.dp else 10.dp)), contentScale = ContentScale.Crop, filterQuality = FilterQuality.Medium)
        val edge = if (isShown) 2.dp else 5.dp
        // Round with every text size. The line is higher than its figure, so it may stand out of the spot.
        val round = (20 * LocalDensity.current.fontScale).coerceIn(20f, 28f).dp
        Box(Modifier.padding(edge).size(round).background(Theme.colors.panel, CircleShape).border(1.dp, Theme.colors.line, CircleShape).clearAndSetSemantics {}, Alignment.Center) {
            Text("${index + 1}", Modifier.wrapContentSize(unbounded = true), size = Theme.small, weight = FontWeight.SemiBold, lines = 1)
        }
    }
}
