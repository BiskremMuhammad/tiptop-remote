package com.biskremer.tiptop.screen

import android.view.Surface
import com.biskremer.tiptop.OpeningProblem
import com.biskremer.tiptop.engine.Display
import com.biskremer.tiptop.engine.FileProgress
import com.biskremer.tiptop.engine.HostSystem
import com.biskremer.tiptop.engine.PickedFile
import com.biskremer.tiptop.engine.SmallPicture

/** One open computer, as the screen needs it: the engine's session, or the demo's. Letting go of it means opening it again, which asks again. */
interface Computer {
    /** The one it proved to have. Nothing else says for certain which computer this is. */
    val key: ByteArray
    val name: String
    val listener: Listener
    /** For the weekly report. */
    val way get() = Way(null, true)
    /** `system`: what it says it runs. `isDirect`: over this network, and not through our server. */
    class Way(val system: HostSystem?, val isDirect: Boolean)

    interface Listener {
        /** All of these may come from any thread. */
        fun size(width: Int, height: Int)
        fun shown()
        /** All displays over there, the main one first. Never called when that computer knows only its main one. */
        fun displays(now: List<Display>)
        /** Another display's first picture is ready. Returns once the old one is covered, or it would be seen in the old one's size. Not from the main thread. */
        fun cover()
        /** The first picture of this display is on the screen. */
        fun sees(display: UInt)
        /** A small still picture of a display, after `showPreviews`. Null: there is none, also no older one. */
        fun preview(display: UInt, picture: SmallPicture?)
        /** Something was typed and thrown away. See `typingWaits`. */
        fun typedInVain()
        fun roundTrip(milliseconds: Double)
        fun clipboard(text: String)
        /** Files were copied over there and can be fetched. 0: no longer. */
        fun filesCopied(now: SharedFiles.Copied)
        fun filesMoved(progress: FileProgress)
        fun ended(why: OpeningProblem)
    }

    /** Where to draw. Null takes it away, and returns once nothing draws there any more. */
    fun draw(on: Surface?)

    /** The old picture stays until the new one is there. False: that one is gone. */
    fun showDisplay(id: UInt): Boolean
    /** Only while the choice between the displays is open. It brings small pictures of the others, one after the other. */
    fun showPreviews(on: Boolean)
    /** After a change of the display typing goes nowhere until a click, because its window may be on the display one left. */
    val typingWaits: Boolean
    /** Since the last piece of a picture came. On a slow line a new display takes long. */
    val secondsSincePiece: Double

    /** Positions are fractions of the picture, from the top left. */
    fun pointer(at: Point)
    /** `button`: 0 left, 1 right, 2 middle. */
    fun button(at: Point, button: Int, down: Boolean, clicks: Int, modifiers: Int)
    /** `precise`: in pixels, as from a finger. Otherwise in lines, as from a wheel. */
    fun scroll(dx: Float, dy: Float, precise: Boolean, modifiers: Int)
    fun key(usage: Int, down: Boolean, isRepeat: Boolean, modifiers: Int)
    /** What the on-screen keyboard typed, in any language. */
    fun text(typed: String)
    fun releaseAll()
    /** False when it didn't go: it is empty or too long. */
    fun sendClipboard(text: String): Boolean
    /** To the Downloads folder over there. */
    fun send(files: List<PickedFile>)
    /** Gets what was copied over there. It goes to Downloads. */
    fun fetchFiles(id: UInt)
    fun stopFiles(id: UInt)
    fun leave()
}
