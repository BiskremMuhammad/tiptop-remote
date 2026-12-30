package com.biskremer.tiptop

import com.biskremer.tiptop.screen.Box
import com.biskremer.tiptop.screen.GlassPointer
import com.biskremer.tiptop.screen.MousePad
import com.biskremer.tiptop.screen.MousePad.Act
import com.biskremer.tiptop.screen.Point
import com.biskremer.tiptop.screen.Viewport
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.random.Random

/** The same cases as in `MousePadTests.swift`. */
class MousePadTest {
    private val pad = MousePad()
    private val here = Point(100f, 100f)
    private val two = listOf(here, Point(160f, 100f))
    private val nothing = emptyList<Act>()

    private fun tap(time: Long, length: Long = 100) = pad.began(listOf(here), time) + pad.ended(first = true, left = 0, time + length)
    private fun both(time: Long) = pad.began(listOf(here), time) + pad.began(two, time + 50)
    /** Where the pointer is after all of that. */
    private fun way(acts: List<Act>) = acts.filterIsInstance<Act.Move>().fold(Point(0f, 0f)) { sum, it -> Point(sum.x + it.x, sum.y + it.y) }

    @Test fun `faster fingers go further`() {
        assertEquals(listOf(1.5f, 1.5f, 2.25f, 3f, 3f, 1.5f), listOf(0f, 300f, 900f, 1500f, 9000f, Float.NaN).map(MousePad::gain))
        val slow = pad.began(listOf(here), 0) + (1..50).flatMap { pad.moved(listOf(Point(100f + it, 100f)), it * 20L) } + pad.ended(first = true, left = 0, 2000)
        assertEquals("50 at 50 a second", Point(75f, 0f), way(slow))
        assertEquals("No click", 50, slow.size)
    }

    @Test fun `taps click`() {
        assertEquals(listOf(Act.Click(1)), tap(0)); assertEquals(listOf(Act.Click(2)), tap(300)); assertEquals(listOf(Act.Click(3)), tap(600))
        assertEquals("Too late for a double click", listOf(Act.Click(1)), tap(1200))
        assertEquals("Held, and nobody asked in time", nothing, tap(3000, 600))
        // A thumb rolls a little. The click is where the pointer was.
        val rolled = pad.began(listOf(here), 5000) + pad.moved(listOf(Point(105f, 103f)), 5050) + pad.ended(first = true, left = 0, 5100)
        assertEquals(listOf(Act.Back, Act.Click(1)), rolled.takeLast(2))
        // Slid in between: it is another place.
        pad.began(listOf(here), 5200); pad.moved(listOf(Point(140f, 100f)), 5250); pad.ended(first = true, left = 0, 5300)
        assertEquals(listOf(Act.Click(1)), tap(5400))
        pad.began(listOf(here), 9000)
        assertEquals(nothing, pad.ended(first = true, left = 0, 9100, isCancelled = true))
    }

    @Test fun `holding drags`() {
        pad.began(listOf(here), 0)
        assertTrue(pad.mayHold)
        assertEquals(listOf(Act.Hold), pad.held())
        assertTrue(pad.isDragging && pad.isPointing)
        assertEquals(listOf(Act.Move(15f, 0f)), pad.moved(listOf(Point(110f, 100f)), 1000))
        assertEquals("Another finger changes nothing", nothing, pad.began(listOf(Point(110f, 100f), Point(200f, 100f)), 1100) + pad.ended(first = false, left = 1, 1200))
        assertEquals(listOf(Act.LetGo), pad.ended(first = true, left = 0, 1300))
        // Taken away by the system.
        pad.began(listOf(here), 5000); pad.held()
        assertEquals(listOf(Act.LetGo), pad.ended(first = true, left = 0, 6000, isCancelled = true))
        // Already on its way.
        pad.began(listOf(here), 8000); pad.moved(listOf(Point(108f, 100f)), 8300)
        assertEquals(nothing, pad.held())
    }

    @Test fun `two fingers`() {
        assertEquals(nothing, both(0))
        assertEquals(listOf(Act.RightClick), pad.ended(first = false, left = 1, 200))
        assertEquals("Only once, and no click after it", nothing, pad.ended(first = true, left = 0, 250))
        both(1000)
        assertEquals(nothing, pad.held())
        assertEquals("Rested there", nothing, pad.ended(first = true, left = 0, 2000))
        both(3000)
        assertEquals(listOf(Act.StartScroll), pad.moved(listOf(Point(100f, 110f), Point(160f, 110f)), 3100))
        assertEquals(listOf(Act.Scroll(0f, 5f)), pad.moved(listOf(Point(100f, 115f), Point(160f, 115f)), 3200))
        assertEquals(listOf(Act.EndScroll), pad.ended(first = false, left = 1, 3300))
        assertEquals("The other finger doesn't move the pointer", nothing, pad.moved(listOf(Point(180f, 180f)), 3400))
        pad.began(listOf(Point(180f, 180f), here), 3500)
        assertEquals("Scrolling on is no right click", nothing, pad.ended(first = true, left = 0, 3600))
        both(5000)
        assertEquals(nothing, pad.moved(listOf(Point(80f, 100f), Point(180f, 100f)), 5100))
        assertEquals(listOf(Act.Pinch(2f, Point(130f, 100f), 0f, 0f)), pad.moved(listOf(Point(30f, 100f), Point(230f, 100f)), 5200))
        pad.ended(first = true, left = 0, 5300)
        both(7000); pad.began(two + here, 7100)
        assertEquals("Three fingers are nothing", nothing, pad.ended(first = true, left = 0, 7200))
        // The finger that closed the controls stays down, and another one comes.
        pad.forget()
        assertEquals(nothing, pad.began(two, 9000) + pad.moved(listOf(Point(100f, 150f), Point(160f, 150f)), 9100) + pad.ended(first = true, left = 1, 9200) + pad.began(two, 9300) + pad.ended(first = true, left = 0, 9400))
        assertEquals(listOf(Act.Click(1)), tap(10_000))
    }

    /** Whatever fingers do in whatever order: once all are up, or something came over the picture, nothing is held over there. */
    @Test fun `nothing stays pressed`() {
        val random = Random(1)
        repeat(3000) {
            val pad = MousePad()
            val fingers = mutableListOf<Point>()
            var time = 0L
            var isDown = false
            fun check(acts: List<Act>) {
                for (act in acts) when (act) {
                    Act.Hold -> { assertTrue(!isDown); isDown = true }
                    Act.LetGo -> { assertTrue(isDown); isDown = false }
                    is Act.Click, Act.RightClick -> assertTrue(!isDown)
                    else -> {}
                }
                assertEquals(isDown, pad.isDragging)
            }
            repeat(40) {
                time += random.nextLong(5, 500)
                when (val what = random.nextInt(12)) {
                    in 0..3 -> { fingers += Point(random.nextFloat() * 400, 100f); check(pad.began(fingers, time)) }
                    in 4..6 -> if (fingers.isNotEmpty()) { fingers[0] = fingers[0].copy(x = fingers[0].x + random.nextInt(-20, 21)); check(pad.moved(fingers, time)) }
                    7 -> check(pad.held())
                    8 -> if (fingers.isNotEmpty()) { pad.forget(); isDown = false; check(nothing) }
                    else -> if (fingers.isNotEmpty()) { val one = random.nextInt(fingers.size); fingers.removeAt(one); check(pad.ended(one == 0, fingers.size, time, isCancelled = what == 9)) }
                }
                if (fingers.isEmpty()) assertTrue(!isDown)
            }
        }
    }

    /** What a view does with all of that, on a room of 800 x 500 with a picture of the same shape. */
    private class Glass(zoom: Float, at: Point) {
        val pad = MousePad()
        val view = Viewport().apply { setPicture(1600, 1000); Box(0f, 0f, 800f, 500f).let { setRoom(it, it, Point(0.5f, 0.5f)) }; zoomBy(zoom, Point(400f, 250f)) }
        val pointer = GlassPointer(1f).apply { put(at, view) }
        var time = 0L
        /** Where on the other screen it was clicked or taken hold of. */
        val pressed = mutableListOf<Point>()
        fun act(acts: List<Act>) {
            for (act in acts) when (act) {
                is Act.Move -> pointer.move(act.x, act.y, view)
                Act.Back -> pointer.back(view)
                is Act.Click, Act.RightClick, Act.Hold -> pressed += pointer.place
                else -> {}
            }
        }
        /** Down, and rolling this far in as many steps, 60 a second, with the picture pushed in between. */
        fun finger(x: Float, y: Float, steps: Int) {
            pointer.began()
            act(pad.began(listOf(Point(100f, 100f)), time))
            for (step in 1..steps) {
                time += 1000 / 60
                act(pad.moved(listOf(Point(100 + x * step / steps, 100 + y * step / steps)), time))
                if (pad.isPointing) pointer.push(view, 1 / 60f)
            }
        }
    }

    @Test fun `a tap clicks where the pointer was`() {
        for (zoom in listOf(1f, 2f, 5f)) for (tip in listOf(Point(400f, 250f), Point(800f, 500f), Point(0f, 0f), Point(764f, 456f), Point(20f, 480f), Point(799f, 3f))) for ((x, y) in listOf(4.5f to 0f, -4.5f to 0f, 3f to 3f, 0f to -4.5f)) {
            val tap = Glass(zoom, tip)
            val was = tap.pointer.place
            val frame = tap.view.frame
            tap.finger(x, y, 6)
            tap.act(tap.pad.ended(first = true, left = 0, tap.time))
            assertEquals("A tap at $tip, $zoom x", listOf(was), tap.pressed); assertEquals(frame, tap.view.frame)
            val held = Glass(zoom, tip)
            held.finger(x, y, 24)
            held.act(held.pad.held())
            assertEquals("Held at $tip, $zoom x", listOf(was), held.pressed); assertEquals(frame, held.view.frame)
            val both = Glass(zoom, tip)
            both.finger(x, y, 3)
            both.act(both.pad.began(listOf(Point(100 + x, 100 + y), Point(150f, 100f)), both.time))
            both.act(both.pad.ended(first = true, left = 0, both.time + 100))
            assertEquals("With two at $tip, $zoom x", listOf(was), both.pressed)
        }
    }

    /** Sliding to an edge and staying there brings the picture's end. Then the tip gets to its very last point, and what was under it goes along. */
    @Test fun `sliding to an edge goes on to the end`() {
        val glass = Glass(3f, Point(400f, 250f))
        glass.finger(300f, 200f, 30)
        assertTrue(glass.pointer.tip(glass.view).x <= 784.01f || glass.view.frame.right < 800.5f)
        repeat(600) { glass.pointer.push(glass.view, 1 / 60f) }
        assertEquals(800f, glass.view.frame.right, 0.01f); assertEquals(500f, glass.view.frame.bottom, 0.01f)
        glass.finger(200f, 200f, 20)
        assertEquals(1f, glass.pointer.place.x, 0.0001f); assertEquals(1f, glass.pointer.place.y, 0.0001f)
    }

    @Test fun `the pointer pushes near an edge, faster closer to it`() {
        assertEquals(listOf(0f, 0f, -200f, -700f, -1200f, -1200f), listOf(400f, 32f, 31.999f, 16f, 0f, -50f).map { Math.round(MousePad.push(it, 800f) ).toFloat() + 0f })
        assertEquals(listOf(700f, 1200f, 1200f), listOf(784f, 800f, 900f).map { MousePad.push(it, 800f) })
    }
}
