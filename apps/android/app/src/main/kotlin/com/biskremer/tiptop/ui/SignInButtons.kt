package com.biskremer.tiptop.ui

import androidx.annotation.DrawableRes
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.R

/** Black on light and white on dark, which Apple asks for. */
@Composable
fun AppleButton(modifier: Modifier = Modifier, enabled: Boolean = true, action: () -> Unit) {
    val ink = if (Theme.colors.isDark) Color.Black else Color.White
    SignInButton("Continue with Apple", R.drawable.apple, ink, if (Theme.colors.isDark) Color.White else Color.Black, Color.Transparent, modifier, enabled, ColorFilter.tint(ink), action)
}

/** Google's own colours and logo, as its rules ask. White in both themes. */
@Composable
fun GoogleButton(modifier: Modifier = Modifier, enabled: Boolean = true, action: () -> Unit) =
    SignInButton("Continue with Google", R.drawable.google, Color(0xFF1F1F1F), Color.White, if (Theme.colors.isDark) Color.Transparent else Color(0xFF747775), modifier, enabled, null, action)

/** The same shape for each. */
@Composable
private fun SignInButton(text: String, @DrawableRes logo: Int, ink: Color, fill: Color, line: Color, modifier: Modifier, enabled: Boolean, tint: ColorFilter?, action: () -> Unit) {
    val taps = remember { MutableInteractionSource() }
    val pressed by taps.collectIsPressedAsState()
    Row(
        modifier.alpha(if (pressed) 0.8f else 1f).heightIn(min = 50.dp).tap(CircleShape, enabled, source = taps, action = action).background(fill, CircleShape)
            .border(1.dp, line, CircleShape).padding(horizontal = 20.dp, vertical = 10.dp),
        Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally), Alignment.CenterVertically,
    ) {
        Image(painterResource(logo), null, Modifier.size(18.dp), colorFilter = tint)
        Text(text, weight = FontWeight.Medium, color = ink)
    }
}
