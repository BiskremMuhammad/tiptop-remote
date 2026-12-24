package com.biskremer.tiptop.ui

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
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.R

/** Google's own colours and logo, as its rules ask. White in both themes. */
@Composable
fun GoogleButton(modifier: Modifier = Modifier, action: () -> Unit) {
    val taps = remember { MutableInteractionSource() }
    val pressed by taps.collectIsPressedAsState()
    Row(
        modifier.alpha(if (pressed) 0.8f else 1f).heightIn(min = 48.dp).tap(CircleShape, source = taps, action = action).background(Color.White, CircleShape)
            .border(1.dp, if (Theme.colors.isDark) Color.Transparent else Color(0xFF747775), CircleShape).padding(horizontal = 20.dp, vertical = 10.dp),
        Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally), Alignment.CenterVertically,
    ) {
        Image(painterResource(R.drawable.google), null, Modifier.size(18.dp))
        Text("Continue with Google", weight = FontWeight.Medium, color = Color(0xFF1F1F1F))
    }
}
