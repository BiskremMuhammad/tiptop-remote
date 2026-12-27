package com.biskremer.tiptop.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.selection.LocalTextSelectionColors
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.text.selection.TextSelectionColors
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.biskremer.tiptop.BuildConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** The end of Settings: the version, and the word that opens the page. With large letters that goes below. */
@Composable
internal fun AboutLine(licences: () -> Unit) = FlowRow(horizontalArrangement = Arrangement.Center) {
    Text("Tiptop Remote ${BuildConfig.VERSION_NAME}", Modifier.padding(horizontal = 8.dp), size = Theme.small, color = Theme.colors.soft, align = TextAlign.Center)
    val taps = remember { MutableInteractionSource() }
    val pressed by taps.collectIsPressedAsState()
    val line = Theme.colors.soft.copy(alpha = Theme.colors.soft.alpha * 0.45f)
    // As high as its letters, so that nothing is pushed away. Compose itself takes touches in 48 around it.
    Box(Modifier.alpha(if (pressed) 0.6f else 1f).tap(source = taps, action = licences).padding(horizontal = 12.dp)) {
        Text("Licences", Modifier.drawBehind { drawRect(line, Offset(0f, size.height - 1.dp.toPx()), Size(size.width, 1.dp.toPx())) }, size = Theme.small, color = Theme.colors.soft)
    }
}

/** What the app has inside that others wrote, and their licences. */
@Composable
internal fun LicencesView(done: () -> Unit) = Backdrop(Modifier.fillMaxSize()) {
    val assets = LocalContext.current.assets
    val focus = LocalFocusManager.current
    var pieces by remember { mutableStateOf<List<LicencePiece>?>(null) }
    val shown = remember { Animatable(0f) }
    LaunchedEffect(Unit) {
        focus.clearFocus()
        pieces = withContext(Dispatchers.IO) { readLicences(assets.open("licences.txt").bufferedReader().use { it.readText() }) }
        shown.animateTo(1f, tween(200))
    }
    val safe = WindowInsets.safeDrawing.asPaddingValues()
    val direction = LocalLayoutDirection.current
    val room = PaddingValues(safe.calculateStartPadding(direction) + 16.dp, safe.calculateTopPadding() + 52.dp, safe.calculateEndPadding(direction) + 16.dp, safe.calculateBottomPadding() + 48.dp)
    val colors = Theme.colors
    CompositionLocalProvider(LocalTextSelectionColors provides TextSelectionColors(colors.accent, colors.accent.copy(alpha = 0.3f))) {
        // Only the paragraphs on the screen are made: there are thousands.
        LazyColumn(Modifier.fillMaxSize(), contentPadding = room, horizontalAlignment = Alignment.CenterHorizontally) {
            item(contentType = "title") {
                Box(Modifier.fillMaxWidth().padding(bottom = 24.dp), Alignment.Center) { Text("Licences", Modifier.semantics { heading() }, size = Theme.title, weight = FontWeight.SemiBold) }
            }
            items(pieces.orEmpty(), contentType = { it.kind }) { piece ->
                SelectionContainer(Modifier.widthIn(max = 640.dp).fillMaxWidth().padding(top = piece.above.dp).graphicsLayer { alpha = shown.value }) { Paragraph(piece) }
            }
        }
    }
    DoneBar(done)
}

@Composable
private fun Paragraph(piece: LicencePiece) = when (piece.kind) {
    LicencePiece.Kind.Name -> Text(piece.text, Modifier.semantics { heading() }, weight = FontWeight.SemiBold)
    LicencePiece.Kind.Licence -> Text(piece.text, size = Theme.small, color = Theme.colors.soft)
    LicencePiece.Kind.Text -> BasicText(piece.text, style = letters(Theme.small, FontWeight.Normal, Theme.colors.soft).copy(lineHeight = 20.sp))
}
