package com.biskremer.tiptop.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/** Thin line icons, 24 by 24. Only the pointer is filled, as pointers are. */
enum class Icon(private val stroke: Float, private vararg val paths: String) {
    /** The one in the approved design. */
    Fingerprint(
        1.3f, "M12 10a2 2 0 0 0-2 2c0 1.02-.1 2.51-.26 4", "M14 13.12c0 2.38 0 6.38-1 8.88", "M17.29 21.02c.12-.6.43-2.3.5-3.02", "M2 12a10 10 0 0 1 18-6", "M2 16h.01",
        "M21.8 16c.2-2 .131-5.354 0-6", "M5 19.5C5.5 18 6 15 6 12a6 6 0 0 1 .34-2", "M8.65 22c.21-.66.45-1.32.57-2", "M9 6.8a6 6 0 0 1 9 5.2v2",
    ),
    Sun(1.6f, "M12 8a4 4 0 1 0 0 8a4 4 0 1 0 0-8", "M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M6.34 17.66l-1.41 1.41M19.07 4.93l-1.41 1.41"),
    Moon(1.6f, "M12 3a6 6 0 0 0 9 9a9 9 0 1 1-9-9z"),
    HalfSun(1.6f, "M12 3a9 9 0 1 0 0 18a9 9 0 1 0 0-18", "M12 18a6 6 0 0 0 0-12v12z"),
    More(2.6f, "M5 12h.01M12 12h.01M19 12h.01"),
    Pencil(1.8f, "M17 3a2.85 2.83 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5z"),
    Camera(1.8f, "M14.5 4h-5L7 7H4a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V9a2 2 0 0 0-2-2h-3z", "M12 10a3 3 0 1 0 0 6a3 3 0 1 0 0-6"),
    Person(1.6f, "M12 3.5a4 4 0 1 0 0 8a4 4 0 1 0 0-8", "M4.5 20.5a7.5 7.5 0 0 1 15 0"),
    Phone(1.4f, "M8 2h8a2 2 0 0 1 2 2v16a2 2 0 0 1-2 2h-8a2 2 0 0 1-2-2v-16a2 2 0 0 1 2-2z", "M12 18.5h.01"),
    Close(1.8f, "M6 6l12 12", "M18 6L6 18"),
    Keyboard(1.6f, "M4.5 6h15a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-15a2 2 0 0 1-2-2v-8a2 2 0 0 1 2-2z", "M6.5 10h.01M10 10h.01M14 10h.01M17.5 10h.01M8 14h8"),
    KeyboardDown(1.6f, "M4.5 3h15a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2h-15a2 2 0 0 1-2-2v-7a2 2 0 0 1 2-2z", "M6.5 7h.01M10 7h.01M14 7h.01M17.5 7h.01M8.5 10.5h7", "M9 18l3 3 3-3"),
    Send(1.6f, "M12 15v-11M7.5 8.5l4.5-4.5 4.5 4.5", "M4.5 14v4a2 2 0 0 0 2 2h11a2 2 0 0 0 2-2v-4"),
    Get(1.6f, "M12 4v11M7.5 10.5l4.5 4.5 4.5-4.5", "M4.5 14v4a2 2 0 0 0 2 2h11a2 2 0 0 0 2-2v-4"),
    /** Two screens, one in front of the other. */
    NextDisplay(1.6f, "M9.5 9h10a1.5 1.5 0 0 1 1.5 1.5v7a1.5 1.5 0 0 1-1.5 1.5h-10a1.5 1.5 0 0 1-1.5-1.5v-7a1.5 1.5 0 0 1 1.5-1.5z", "M5.5 15h-1a1.5 1.5 0 0 1-1.5-1.5v-7a1.5 1.5 0 0 1 1.5-1.5h10a1.5 1.5 0 0 1 1.5 1.5"),
    UseMouse(0.8f, "M5.6 3.4l13.6 8.3-6 1.4 3.2 6-2.6 1.4-3.2-6-4.9 4.5z"),
    UseTouch(1.6f, "M9.5 14v-6.5a1.5 1.5 0 0 1 3 0v4.3l4.6.9a2 2 0 0 1 1.6 2.3l-.6 3.7a2.3 2.3 0 0 1-2.3 1.9h-3.7a2.5 2.5 0 0 1-2-1l-4.2-5.4a1.3 1.3 0 0 1 1.9-1.8z", "M6.5 7.5a4.5 4.5 0 1 1 9 0"),
    Controls(1.6f, "M4 7h9M19 7h1M4 17h1M11 17h9", "M16 4.5a2.5 2.5 0 1 0 0 5a2.5 2.5 0 0 0 0-5z", "M8 14.5a2.5 2.5 0 1 0 0 5a2.5 2.5 0 0 0 0-5z"),
    Tips(1.6f, "M9.5 18h5M10.3 21h3.4", "M12 3a6 6 0 0 0-3.5 10.9c.7.6 1 1.2 1 2.1h5c0-.9.3-1.5 1-2.1A6 6 0 0 0 12 3z"),
    Minus(1.6f, "M6 12h12"), Plus(1.6f, "M6 12h12M12 6v12"),
    Delete(1.6f, "M9 5.5h10a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2h-10L3 12z", "M11.5 9.5l5 5M16.5 9.5l-5 5"),
    Desktop(1.6f, "M4 4h16a1.5 1.5 0 0 1 1.5 1.5v9.5a1.5 1.5 0 0 1-1.5 1.5h-16a1.5 1.5 0 0 1-1.5-1.5v-9.5a1.5 1.5 0 0 1 1.5-1.5z", "M12 16.5v3.5M8.5 20h7"),
    Laptop(1.6f, "M6 5h12a1.5 1.5 0 0 1 1.5 1.5v9h-15v-9a1.5 1.5 0 0 1 1.5-1.5z", "M2 18.5h20"),
    Tower(1.6f, "M8 3h8a1.5 1.5 0 0 1 1.5 1.5v15a1.5 1.5 0 0 1-1.5 1.5h-8a1.5 1.5 0 0 1-1.5-1.5v-15a1.5 1.5 0 0 1 1.5-1.5z", "M10 7h4M12 16.5h.01"),
    /** The rounded question mark in a circle. */
    Help(1.7f, "M12 2.5a9.5 9.5 0 1 0 0 19a9.5 9.5 0 1 0 0-19", "M9.2 9.2a2.9 2.9 0 0 1 5.6 1c0 1.9-2.8 2.6-2.8 4", "M12 17.2h.01"),
    Out(2f, "M7 17L17 7", "M8.5 7H17v8.5"), Chevron(2f, "M9 5.5l6.5 6.5-6.5 6.5"),
    Left(1.8f, "M19 12h-14M11 6l-6 6 6 6"), Right(1.8f, "M5 12h14M13 6l6 6-6 6"), Up(1.8f, "M12 19v-14M6 11l6-6 6 6"), Down(1.8f, "M12 5v14M6 13l6 6 6-6"),
    Command(1.6f, "M9 9h6v6h-6zM9 9h-2.5a2.5 2.5 0 1 1 2.5-2.5zM15 9v-2.5a2.5 2.5 0 1 1 2.5 2.5zM15 15h2.5a2.5 2.5 0 1 1-2.5 2.5zM9 15v2.5a2.5 2.5 0 1 1-2.5-2.5z");

    val vector: ImageVector by lazy {
        ImageVector.Builder(defaultWidth = 24.dp, defaultHeight = 24.dp, viewportWidth = 24f, viewportHeight = 24f).apply {
            for (path in paths) addPath(addPathNodes(path), fill = if (this@Icon == UseMouse) SolidColor(Color.Black) else null, stroke = SolidColor(Color.Black), strokeLineWidth = stroke, strokeLineCap = StrokeCap.Round, strokeLineJoin = StrokeJoin.Round)
        }.build()
    }
}

/** Without a description: whatever it is on says what it does. */
@Composable
fun Icon(icon: Icon, size: Dp, color: Color = Theme.colors.text) = Image(icon.vector, null, Modifier.size(size), colorFilter = ColorFilter.tint(color))
