package com.biskremer.tiptop.ui

import androidx.compose.ui.graphics.Color

/** One of the 180 device styles: 12 shapes for each kind, 5 finishes for each shape. */
data class DeviceLook(val kind: Kind, val shape: String, val finish: Finish) {
    enum class Kind(val label: String, val icon: Icon, val shapes: Map<String, String>, val usual: Finish) {
        Desktop("Screen", Icon.Desktop, mapOf(
            "studio" to "Studio", "frame" to "All-in-one", "wide" to "Wide", "round" to "Round", "duo" to "Mini", "curved" to "Curved",
            "two" to "Two", "upright" to "Upright", "arena" to "Gaming", "easel" to "Easel", "desk" to "Desk", "stack" to "Stack",
        ), Finish.Bronze),
        Laptop("Laptop", Icon.Laptop, mapOf(
            "classic" to "Classic", "slim" to "Slim", "pro" to "Pro", "power" to "Power", "fold" to "Tablet", "office" to "Office",
            "arena" to "Gaming", "tent" to "Tent", "slate" to "Slate", "duo" to "Two", "school" to "School", "tough" to "Tough",
        ), Finish.Sand),
        Tower("Tower", Icon.Tower, mapOf(
            "classic" to "Classic", "cube" to "Cube", "glass" to "Glass", "slim" to "Slim", "mini" to "Mini", "showcase" to "Gaming",
            "office" to "Office", "drum" to "Round", "station" to "Station", "server" to "Server", "rack" to "Rack", "board" to "Board",
        ), Finish.Graphite);

        val id = name.lowercase()
    }

    enum class Finish(val swatch: Color) {
        Bronze(Color(0xFF96694A)), Graphite(Color(0xFF55514F)), Sand(Color(0xFFC9B8A3)), Ceramic(Color(0xFFEEEAE4)), Olive(Color(0xFF55523F));

        val id = name.lowercase()
    }

    val hint get() = "${kind.id}-$shape"
    val id get() = "$hint-${finish.id}"

    companion object {
        val fallback = DeviceLook(Kind.Desktop, "studio", Finish.Bronze)
        /** Stands on the empty home page. */
        val empty = DeviceLook(Kind.Desktop, "studio", Finish.Ceramic)

        /** Stands on the first page of all. */
        val welcome = DeviceLook(Kind.Laptop, "slim", Finish.Sand)

        /** From a device's own hint such as "laptop-pro", or a saved "laptop-pro-sand". Anything unknown is refused. */
        fun from(text: String?): DeviceLook? {
            val parts = text.orEmpty().split("-")
            val kind = Kind.entries.find { it.id == parts[0] } ?: return null
            val shape = parts.getOrNull(1)?.takeIf(kind.shapes::containsKey) ?: return null
            return DeviceLook(kind, shape, Finish.entries.find { it.id == parts.getOrNull(2) } ?: kind.usual)
        }
    }
}
