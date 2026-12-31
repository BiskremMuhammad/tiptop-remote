package com.biskremer.tiptop.screen

import com.biskremer.tiptop.screen.DisplayShapes.Spot

/**
 * Where everything stands in the list of the shortcuts, in dp and with the free space around it: in one row, else the displays above the rest,
 * else tiles in rows of three, two or one.
 */
class ShortcutPlan(val width: Float, val height: Float, val pictures: List<Spot>, val tiles: List<Spot>, val lines: List<Spot>) {
    /** `line`: how wide its name is on one line. `high`: how high in this width, on two lines at most, or null when it doesn't fit there. */
    class Name(val line: Float, val high: (Float) -> Float?)

    companion object {
        const val EDGE = 16f
        const val CAP = 24f
        const val SIGN = 26f
        private const val TILE = 104f
        private const val LEAST = 88f
        private const val NEXT = 4f
        private const val APART = 12f
        private const val GROUP = 16f
        private val SIZES = listOf(92f, 72f, 56f)

        /** As its display, but neither a strip nor a thread. */
        fun wide(shape: Float, high: Float) = (shape * high).coerceIn(48f, 2 * high)

        /**
         * `shapes`: width by height of each display, none when there is only one. `names`: of the tiles, in the groups they stand in.
         * With displays the first group is the one tile that goes with them. `cap`: how high a key is. `oneLine`: how high a name on one line is.
         */
        fun of(shapes: List<Float>, names: List<List<Name>>, room: Float, cap: Float, oneLine: Float, isPhone: Boolean, isRightToLeft: Boolean): ShortcutPlan {
            val plan = (if (isPhone) null else inOneRow(shapes, names, room, tile(cap, oneLine), isRightToLeft))
                ?: inTwoRows(shapes, names, room, tile(cap, oneLine), isRightToLeft) ?: inRows(shapes, names.flatten(), room, cap, isRightToLeft)
            return if (isRightToLeft) plan.turned() else plan
        }

        /** 14 above the sign and 10 below the key, and what is left goes between the three. */
        private fun tile(cap: Float, name: Float) = maxOf(TILE, 14 + SIGN + name + cap + 10 + 2 * 5.5f)
        private fun wide(name: Name) = maxOf(LEAST, name.line + 16)

        private fun inOneRow(shapes: List<Float>, names: List<List<Name>>, room: Float, tile: Float, isRightToLeft: Boolean): ShortcutPlan? {
            val spots = Spots(isRightToLeft)
            var x = EDGE
            if (shapes.isNotEmpty()) x = spots.pictures(shapes, SIZES[0], x, EDGE + (tile - SIZES[0]) / 2, Float.MAX_VALUE).right + GROUP
            x = spots.groups(names, x, EDGE, tile)
            return spots.plan(x + EDGE, tile + 2 * EDGE).takeIf { it.width <= room }
        }

        private fun inTwoRows(shapes: List<Float>, names: List<List<Name>>, room: Float, tile: Float, isRightToLeft: Boolean): ShortcutPlan? {
            val inside = room - 2 * EDGE
            val below = if (shapes.isEmpty()) names else names.drop(1)
            val lower = Spots(isRightToLeft).groups(below, 0f, 0f, tile)
            if (lower > inside) return null
            val spots = Spots(isRightToLeft)
            if (shapes.isEmpty()) { spots.groups(below, EDGE, EDGE, tile); return spots.plan(lower + 2 * EDGE, tile + 2 * EDGE) }
            val switch = wide(names[0][0])
            val free = inside - GROUP - switch
            if (shapes.any { wide(it, SIZES.last()) > free }) return null
            val size = size(shapes, free)
            val block = Spots(isRightToLeft).pictures(shapes, size, 0f, 0f, free)
            val upper = block.width + GROUP + switch
            val high = maxOf(tile, block.height)
            val width = maxOf(upper, lower)
            val x = EDGE + (width - upper) / 2
            spots.pictures(shapes, size, x, EDGE + (high - block.height) / 2, free)
            spots.tiles += Spot(x + block.width + GROUP, EDGE + (high - tile) / 2, switch, tile)
            spots.lines += Spot(EDGE, EDGE + high + GROUP, width, 1f)
            val y = EDGE + high + 2 * GROUP + 1
            spots.groups(below, EDGE + (width - lower) / 2, y, tile)
            return spots.plan(width + 2 * EDGE, y + tile + EDGE)
        }

        private fun inRows(shapes: List<Float>, names: List<Name>, room: Float, cap: Float, isRightToLeft: Boolean): ShortcutPlan {
            val most = room - 2 * EDGE
            val size = size(shapes, most)
            val block = if (shapes.isEmpty()) null else Spots(isRightToLeft).pictures(shapes, size, 0f, 0f, most)
            // As wide as the names and the pictures want it, and the room allows.
            fun inside(many: Int) = maxOf(many * names.maxOf(::wide) + (many - 1) * NEXT, block?.width ?: 0f).coerceAtMost(most)
            fun one(many: Int) = (inside(many) - (many - 1) * NEXT) / many
            val many = if (names.all { it.line <= one(3) }) 3 else if (names.all { it.high(one(2)) != null }) 2 else 1
            val (inside, wide) = inside(many) to one(many)
            val tile = tile(cap, names.maxOf { it.high(wide) ?: 0f })
            val spots = Spots(isRightToLeft)
            var y = EDGE
            if (block != null) { spots.pictures(shapes, size, EDGE + (inside - block.width) / 2, y, most); y += block.height + GROUP }
            for (row in names.chunked(many)) {
                val start = EDGE + (inside - row.size * wide - (row.size - 1) * NEXT) / 2
                for (at in row.indices) spots.tiles += Spot(start + at * (wide + NEXT), y, wide, tile)
                y += tile + NEXT
            }
            return spots.plan(inside + 2 * EDGE, y - NEXT + EDGE)
        }

        /** The largest that stands on one line. */
        private fun size(shapes: List<Float>, room: Float) = SIZES.firstOrNull { size -> shapes.sumOf { wide(it, size).toDouble() } + (shapes.size - 1) * APART <= room } ?: SIZES.last()
    }

    private class Spots(private val isRightToLeft: Boolean) {
        val pictures = mutableListOf<Spot>()
        val tiles = mutableListOf<Spot>()
        val lines = mutableListOf<Spot>()
        fun plan(width: Float, height: Float) = ShortcutPlan(width, height, pictures, tiles, lines)

        /** Returns all of them together. */
        fun pictures(shapes: List<Float>, high: Float, x: Float, y: Float, room: Float): Spot {
            val rows = mutableListOf(mutableListOf<Float>())
            for (wide in shapes.map { wide(it, high) }) {
                if (rows.last().isNotEmpty() && rows.last().sum() + rows.last().size * APART + wide > room) rows += mutableListOf<Float>()
                rows.last() += wide
            }
            fun long(row: List<Float>) = row.sum() + (row.size - 1) * APART
            val width = rows.maxOf(::long)
            for ((index, row) in rows.withIndex()) {
                var left = x + (width - long(row)) / 2
                // They keep their order from the left when everything is turned round.
                val placed = (if (isRightToLeft) row.reversed() else row).map { wide -> Spot(left, y + index * (high + APART), wide, high).also { left += wide + APART } }
                pictures += if (isRightToLeft) placed.reversed() else placed
            }
            return Spot(x, y, width, rows.size * (high + APART) - APART)
        }

        /** Returns where they end. */
        fun groups(names: List<List<Name>>, x: Float, y: Float, high: Float): Float {
            var left = x
            for ((index, group) in names.withIndex()) {
                if (index > 0) { lines += Spot(left + GROUP, y + 8, 1f, high - 16); left += 2 * GROUP + 1 }
                for ((at, name) in group.withIndex()) { if (at > 0) left += NEXT; tiles += Spot(left, y, wide(name), high); left += wide(name) }
            }
            return left
        }
    }

    private fun turned(): ShortcutPlan {
        fun List<Spot>.turned() = map { Spot(width - it.right, it.top, it.width, it.height) }
        return ShortcutPlan(width, height, pictures.turned(), tiles.turned(), lines.turned())
    }
}
