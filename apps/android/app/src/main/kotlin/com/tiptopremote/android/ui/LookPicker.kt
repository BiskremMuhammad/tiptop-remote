package com.tiptopremote.android.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.tiptopremote.android.ViewerService

/** Pick a shape, then a finish. */
@Composable
fun LookPicker(device: ViewerService.Device, art: DeviceArt, pick: (DeviceLook) -> Unit, done: () -> Unit) {
    val look = device.look
    val shape = RoundedCornerShape(26.dp)
    Column(
        Modifier.padding(horizontal = 12.dp).widthIn(max = 680.dp).fillMaxWidth().lifted(shape).background(Theme.colors.panel, shape).padding(start = 18.dp, end = 10.dp, top = 8.dp, bottom = 16.dp),
        Arrangement.spacedBy(10.dp), Alignment.CenterHorizontally,
    ) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(device.name, Modifier.weight(1f), weight = FontWeight.SemiBold, lines = 1)
            // The app guesses the kind; this is for when it guessed wrong.
            for (kind in DeviceLook.Kind.entries) {
                val on = kind == look.kind
                Box(
                    Modifier.size(48.dp).semantics { selected = on }.tap(label = kind.label) { if (!on) pick(DeviceLook(kind, kind.shapes.keys.first(), look.finish)) }
                        .padding(horizontal = 3.dp, vertical = 8.dp).background(if (on) Theme.colors.fill else Color.Transparent, RoundedCornerShape(10.dp)),
                    Alignment.Center,
                ) { Icon(kind.icon, 20.dp, if (on) Theme.colors.text else Theme.colors.soft) }
            }
            LinkButton("Done", action = done)
        }
        Row(Modifier.fillMaxWidth().padding(end = 8.dp), Arrangement.spacedBy(4.dp)) {
            for ((id, name) in look.kind.shapes) {
                val one = look.copy(shape = id)
                val on = one == look
                val picture = produceState<ImageBitmap?>(null, one) { value = art.thumbnail(one) }.value
                Column(
                    Modifier.weight(1f).semantics { selected = on }.tap(RoundedCornerShape(14.dp)) { pick(one) }.background(if (on) Theme.colors.fill else Color.Transparent, RoundedCornerShape(14.dp)).padding(horizontal = 4.dp, vertical = 8.dp),
                    Arrangement.spacedBy(4.dp), Alignment.CenterHorizontally,
                ) {
                    Box(Modifier.fillMaxWidth().aspectRatio(1.25f)) { if (picture != null) Image(picture, null, Modifier.fillMaxWidth()) }
                    Text(name, size = Theme.small * 0.9f, color = if (on) Theme.colors.text else Theme.colors.soft, lines = 1, shrinks = true)
                }
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(2.dp)) {
            for (finish in DeviceLook.Finish.entries) {
                val on = finish == look.finish
                Box(Modifier.size(48.dp).semantics { selected = on }.tap(CircleShape, label = finish.name) { pick(look.copy(finish = finish)) }, Alignment.Center) {
                    Box(Modifier.size(38.dp).border(if (on) 1.5.dp else 0.dp, if (on) Theme.colors.accent else Color.Transparent, CircleShape).padding(5.dp).background(finish.swatch, CircleShape).border(1.dp, Theme.colors.line, CircleShape))
                }
            }
        }
    }
}
