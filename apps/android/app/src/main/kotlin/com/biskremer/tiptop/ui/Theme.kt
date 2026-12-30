package com.biskremer.tiptop.ui

import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp

/** Deep, warm and quiet. The same colours as `apps/apple/Theme.swift`. */
@Immutable
class Palette(
    val isDark: Boolean, val base: Color, val glow: Color, val text: Color, val soft: Color, val line: Color, val fill: Color,
    val button: Color, val buttonText: Color, val panel: Color, val raised: Color, val shadow: Color, val accent: Color,
) {
    val online = Color(0xFF6FA36B)
}

private val light = Palette(
    false, base = Color(0xFFEFEAE4), glow = Color(0xFFF8F5F1), text = Color(0xFF241D19), soft = Color(0xFF695E56), line = Color(0x1A3C281C), fill = Color(0x12463022),
    button = Color(0xFF2A211C), buttonText = Color(0xFFFBF7F2), panel = Color(0xFFFBF9F6), raised = Color(0xFFFFFFFF), shadow = Color(0x334A3020), accent = Color(0xFF9F5437),
)
private val dark = Palette(
    true, base = Color(0xFF171210), glow = Color(0xFF241C18), text = Color(0xFFF5EEE7), soft = Color(0xFFAB9D92), line = Color(0x17FFEBDC), fill = Color(0x14FFEBDC),
    button = Color(0xFFF3E9DF), buttonText = Color(0xFF231A15), panel = Color(0xFF2A211D), raised = Color(0xFF4A3D36), shadow = Color(0x6B000000), accent = Color(0xFFDD9A76),
)
private val LocalPalette = staticCompositionLocalOf { light }

object Theme {
    val colors: Palette @Composable get() = LocalPalette.current
    val title = 30.sp
    /** Six digits that two people compare. */
    val code = 44.sp
    val heading = 22.sp
    val body = 16.sp
    val small = 14.sp

    val settleEasing = CubicBezierEasing(0.3f, 0.9f, 0.3f, 1f)
    val diveEasing = CubicBezierEasing(0.65f, 0f, 0.2f, 1f)
    fun <T> glide() = tween<T>(500, easing = settleEasing)
    fun <T> settle() = tween<T>(600, easing = settleEasing)
    fun <T> dive() = tween<T>(800, easing = diveEasing)
}

/** `appearance`: auto, light or dark. */
@Composable
fun isDark(appearance: String) = if (appearance == "auto") isSystemInDarkTheme() else appearance == "dark"

@Composable
fun TiptopTheme(isDark: Boolean, content: @Composable () -> Unit) = CompositionLocalProvider(LocalPalette provides if (isDark) dark else light, content = content)

@Composable
fun Backdrop(modifier: Modifier = Modifier, content: @Composable BoxScope.() -> Unit = {}) {
    val colors = Theme.colors
    Box(modifier.drawBehind {
        drawRect(colors.base)
        // The light behind the computer is as wide as the window and as high.
        val center = Offset(size.width / 2, size.height * 0.38f)
        scale(1f, size.height / size.width, center) {
            drawCircle(Brush.radialGradient(listOf(colors.glow, colors.glow.copy(alpha = 0f)), center, size.width * 0.72f), size.width * 0.72f, center)
        }
    }, content = content)
}

/** A text runs as its own words do, not as the phone: "Unlock to open" stays in front of the name on an Arabic phone. Without words, as in a code, from left to right. */
internal val ownDirection = TextDirection.ContentOrLtr

/** The side where the page begins, whichever way a text on it runs. */
internal val beginning @Composable get() = if (LocalLayoutDirection.current == LayoutDirection.Rtl) TextAlign.Right else TextAlign.Left

/** Also for measuring a text before it is drawn. In the middle, all lines get about as long, so that no word stands alone. */
internal fun letters(size: TextUnit, weight: FontWeight, color: Color = Color.Unspecified, align: TextAlign = TextAlign.Start, mono: Boolean = false) =
    TextStyle(color, size, weight, fontFamily = if (mono) FontFamily.Monospace else FontFamily.Default, textAlign = align, textDirection = ownDirection, lineBreak = if (align == TextAlign.Center) LineBreak.Heading else LineBreak.Simple, lineHeight = 1.32.em, letterSpacing = if (size.value > 24 && !mono) (-0.012).em else 0.em)

@Composable
fun Text(
    text: String, modifier: Modifier = Modifier, size: TextUnit = Theme.body, weight: FontWeight = FontWeight.Normal, color: Color = Theme.colors.text,
    align: TextAlign = TextAlign.Start, lines: Int = Int.MAX_VALUE, mono: Boolean = false, shrinks: Boolean = false, cut: TextOverflow = TextOverflow.Ellipsis,
) = BasicText(
    text, modifier,
    letters(size, weight, color, if (align == TextAlign.Start) beginning else align, mono),
    overflow = cut, maxLines = lines, autoSize = if (shrinks) TextAutoSize.StepBased(minFontSize = size * 0.6f, maxFontSize = size) else null,
)
