package com.biskremer.tiptop.screen

import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max

/**
 * The whole glass as a trackpad: what fingers do to the pointer of the open computer. The same rules as `MousePad.swift`.
 * It knows no places on the other screen, only what the fingers mean. Ways are in dp, times in milliseconds.
 */
class MousePad {
    sealed interface Act {
        /** Of the pointer, on this screen. */
        data class Move(val x: Float, val y: Float) : Act
        data class Click(val count: Int) : Act
        data object RightClick : Act
        /** The first button goes down where the pointer is, and up again. */
        data object Hold : Act
        data object LetGo : Act
        /** Two fingers begin to scroll. The other computer has to know where the pointer is. */
        data object StartScroll : Act
        data class Scroll(val x: Float, val y: Float) : Act
        /** They left the glass while scrolling. */
        data object EndScroll : Act
        /** By how much, around where the fingers are, which moved this far. */
        data class Pinch(val factor: Float, val around: Point, val x: Float, val y: Float) : Act
    }

    private sealed interface State {
        data object None : State
        /** One finger, not decided yet. The pointer already goes along, so that small ways are exact. */
        data class Touching(val start: Point, val since: Long, val count: Int, val furthest: Float = 0f, val pointer: Point = NOWHERE) : State
        data object Moving : State
        data object Dragging : State
        /** Two fingers, not decided yet. */
        data class Pair(val middle: Point, val apart: Float, val since: Long, val isTap: Boolean) : State
        data object Scrolling : State
        data object Pinching : State
        /** Nothing more until every finger is up, or a second one comes again to scroll on. */
        data object Finished : State
        /** Something lay over the picture. Not even together with another finger. */
        data object Closed : State
    }

    private var state: State = State.None
    private var last = NOWHERE
    private var lastApart = 0f
    private var lastTime = 0L
    private var speed = 0f
    private var tapTime = 0L
    private var taps = 0

    /** Whether the first button is down over there. */
    val isDragging get() = state == State.Dragging
    /** The pointer goes where one finger goes. Only then it pushes the picture at the edges. */
    val isPointing get() = state is State.Touching || state == State.Moving || state == State.Dragging
    /** `held` is worth asking after `HOLD`. */
    val mayHold get() = state is State.Touching

    /** A finger came down. `fingers`: all that are down now, the oldest first. */
    fun began(fingers: List<Point>, time: Long): List<Act> {
        val now = state
        if (fingers.size == 1) {
            val count = if (taps > 0 && time - tapTime <= TWICE) taps + 1 else 1
            taps = 0
            last = fingers[0]; lastTime = time; speed = 0f
            state = State.Touching(fingers[0], time, count)
        } else if (fingers.size == 2 && now is State.Touching) {
            val isTap = now.furthest <= TAP
            pair(fingers, now.since, isTap)
            // Two fingers never land together. What the first did meanwhile was nothing.
            if (isTap) return back(now.pointer)
        } else if (fingers.size == 2 && (now == State.Moving || now == State.Finished)) pair(fingers, time, isTap = false)
        else if (fingers.size > 2 && now is State.Pair) state = State.Finished
        return emptyList()
    }
    private fun pair(fingers: List<Point>, time: Long, isTap: Boolean) { state = State.Pair(middle(fingers), apart(fingers), time, isTap) }
    private fun back(pointer: Point) = if (pointer == NOWHERE) emptyList() else listOf(Act.Move(-pointer.x, -pointer.y))

    fun moved(fingers: List<Point>, time: Long): List<Act> {
        val first = fingers.firstOrNull() ?: return emptyList()
        val now = state
        if (now is State.Touching) {
            val way = slide(first, time) ?: return emptyList()
            val far = max(now.furthest, distance(now.start, first))
            state = if (far > TAP) State.Moving else now.copy(furthest = far, pointer = Point(now.pointer.x + way.x, now.pointer.y + way.y))
            return listOf(Act.Move(way.x, way.y))
        }
        if (now == State.Moving || now == State.Dragging) return slide(first, time)?.let { listOf(Act.Move(it.x, it.y)) }.orEmpty()
        if (fingers.size < 2) return emptyList()
        val middle = middle(fingers)
        val apart = apart(fingers)
        val way = Point(middle.x - last.x, middle.y - last.y)
        val factor = if (lastApart > 1) apart / lastApart else 1f
        when (now) {
            is State.Pair -> {
                last = middle; lastApart = apart
                if (abs(apart - now.apart) > 14) state = State.Pinching else if (distance(now.middle, middle) > 8) { state = State.Scrolling; return listOf(Act.StartScroll) }
            }
            State.Scrolling -> { last = middle; if (way != NOWHERE) return listOf(Act.Scroll(way.x, way.y)) }
            State.Pinching -> { last = middle; lastApart = apart; return listOf(Act.Pinch(factor, middle, way.x, way.y)) }
            else -> {}
        }
        return emptyList()
    }
    /** How far the pointer goes for it. */
    private fun slide(to: Point, time: Long): Point? {
        val x = to.x - last.x
        val y = to.y - last.y
        if (x == 0f && y == 0f) return null
        speed = 0.6f * speed + 0.4f * hypot(x, y) / (max(4, time - lastTime) / 1000f)
        last = to; lastTime = time
        return gain(speed).let { Point(x * it, y * it) }
    }

    /** `HOLD` after the finger came down. */
    fun held(): List<Act> {
        val now = state as? State.Touching ?: return emptyList()
        if (now.furthest > STILL) return emptyList()
        state = State.Dragging
        // It takes hold of what the pointer was on.
        return back(now.pointer) + Act.Hold
    }

    /**
     * A finger went up. `first`: it was the oldest. `left`: how many are still down.
     * Cancelled: the system took them away. That clicks nothing, but lets go of what was held.
     */
    fun ended(first: Boolean, left: Int, time: Long, isCancelled: Boolean = false): List<Act> {
        val now = state
        var acts = emptyList<Act>()
        when {
            now is State.Touching -> if (!isCancelled && time - now.since <= HOLD) { acts = back(now.pointer) + Act.Click(now.count); tapTime = time; taps = now.count }
            now == State.Dragging && first -> { acts = listOf(Act.LetGo); state = State.Finished }
            now == State.Moving && first -> state = State.Finished
            now is State.Pair -> { if (now.isTap && !isCancelled && time - now.since <= PAIR) acts = listOf(Act.RightClick); state = State.Finished }
            now == State.Scrolling -> { if (!isCancelled) acts = listOf(Act.EndScroll); state = State.Finished }
            now == State.Pinching -> state = State.Finished
        }
        if (left == 0) state = State.None
        return acts
    }

    /** Something came over the picture, and the other computer was told to let go of everything. Nothing more until every finger is up. */
    fun forget() { state = State.Closed; taps = 0 }

    companion object {
        /** Held this long without sliding it is a drag. */
        const val HOLD = 400L
        /** A finger never stands quite still. Less than this isn't sliding when one holds, and when one taps. */
        private const val STILL = 6f
        private const val TAP = 10f
        /** Two taps this close together are a double click, and two fingers this quickly up again a right click. */
        private const val TWICE = 350L
        private const val PAIR = 500L
        private val NOWHERE = Point(0f, 0f)

        private fun middle(fingers: List<Point>) = Point((fingers[0].x + fingers[1].x) / 2, (fingers[0].y + fingers[1].y) / 2)
        private fun distance(a: Point, b: Point) = hypot(a.x - b.x, a.y - b.y)
        private fun apart(fingers: List<Point>) = distance(fingers[0], fingers[1])

        /** How much further than the finger the pointer goes: up to the slow speed, and from the fast one on. In dp a second. */
        private const val LEAST = 1.5f
        private const val MOST = 3f
        private const val SLOW = 300f
        private const val FAST = 1500f
        fun gain(speed: Float) = if (speed.isFinite()) LEAST + (MOST - LEAST) * ((speed - SLOW) / (FAST - SLOW)).coerceIn(0f, 1f) else LEAST

        /** How fast the pointer pushes a picture that is larger than its room, in dp a second along one side of it. Below zero towards its start. */
        fun push(at: Float, length: Float): Float {
            fun near(distance: Float) = if (distance >= 32) 0f else 200 + 1000 * (1 - max(0f, distance) / 32)
            return if (at < length - at) -near(at) else near(length - at)
        }
    }
}
