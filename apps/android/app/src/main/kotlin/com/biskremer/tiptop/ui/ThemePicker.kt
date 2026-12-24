package com.biskremer.tiptop.ui

import androidx.compose.animation.Crossfade
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.biskremer.tiptop.Settings

/** Auto, light or dark, each with its icon. */
@Composable
fun ThemePicker(settings: Settings) = Row(Modifier.fillMaxWidth().padding(vertical = 16.dp).selectableGroup(), Arrangement.spacedBy(10.dp)) {
    val shape = RoundedCornerShape(14.dp)
    for ((id, name, icon) in listOf(Triple("auto", "Auto", Icon.HalfSun), Triple("light", "Light", Icon.Sun), Triple("dark", "Dark", Icon.Moon))) {
        val on = settings.appearance == id
        Column(
            Modifier.weight(1f).semantics { selected = on; role = Role.RadioButton }.tap(shape) { settings.appearance = id }.background(if (on) Theme.colors.raised else Theme.colors.fill, shape)
                .border(if (on) 1.5.dp else 0.dp, if (on) Theme.colors.accent else Color.Transparent, shape).padding(vertical = 14.dp),
            Arrangement.spacedBy(8.dp), Alignment.CenterHorizontally,
        ) {
            Icon(icon, 26.dp, if (on) Theme.colors.accent else Theme.colors.soft)
            Text(name, size = Theme.small, weight = if (on) FontWeight.SemiBold else FontWeight.Normal, color = if (on) Theme.colors.text else Theme.colors.soft, lines = 1)
        }
    }
}

/** On the home screen: from light to dark and back in one tap. */
@Composable
fun ThemeSwitch(settings: Settings) {
    val dark = Theme.colors.isDark
    Box(Modifier.size(48.dp).tap(CircleShape, label = if (dark) "Switch to light theme" else "Switch to dark theme") { settings.appearance = if (dark) "light" else "dark" }, Alignment.Center) {
        Crossfade(dark, label = "theme") { Icon(if (it) Icon.Sun else Icon.Moon, 19.dp, Theme.colors.soft) }
    }
}
