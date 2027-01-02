package com.biskremer.tiptop.screen

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.hardware.input.InputManager
import android.os.Build
import android.os.SystemClock
import android.text.InputType
import android.view.Choreographer
import android.view.HapticFeedbackConstants
import android.view.InputDevice
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.PixelCopy
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.view.accessibility.AccessibilityManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.core.graphics.createBitmap
import androidx.core.graphics.withTranslation
import com.biskremer.tiptop.WeeklyNote
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * Draws the other computer's picture and turns fingers, a mouse and keys into messages.
 * Tap: click. Hold: right click. One finger: drag. Two fingers: scroll. Pinch: zoom, and move the picture around.
 * Or, when the person chose the mouse, `MousePad`: one finger moves a pointer that is drawn here, because the picture never has one.
 */
@SuppressLint("ViewConstructor")
class RemoteScreenView(context: Context, private val session: RemoteSession, private val clipboard: ClipboardSync, private val chosenKey: () -> String = { "" }) : ViewGroup(context), SurfaceHolder.Callback {
    private val video = SurfaceView(context)
    private val computer get() = session.computer
    private val keys get() = session.keys
    private val viewport = Viewport()
    /** Where the person last did something, from 0 to 1. */
    private var focus = Point(0.5f, 0.5f)
    private val unit = resources.displayMetrics.density

    init {
        // Kept out of screenshots, recordings and the list of recent apps, whatever the window says.
        if (!showsInPictures) video.setSecure(true)
        video.holder.addCallback(this)
        addView(video)
        isFocusable = true
        isFocusableInTouchMode = true
        defaultFocusHighlightEnabled = false
        keepScreenOn = true
        contentDescription = session.computer.name
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO
    }

    // MARK: The picture

    override fun surfaceCreated(holder: SurfaceHolder) = computer.draw(holder.surface)
    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}
    override fun surfaceDestroyed(holder: SurfaceHolder) = computer.draw(null)

    fun setPictureSize(width: Int, height: Int) {
        viewport.setPicture(width, height)
        viewport.setRoom(viewport.full, viewport.free, focus)
        place()
    }

    fun setRoom(full: Box, free: Box) {
        if (full.isEmpty || free.isEmpty || (full == viewport.full && free == viewport.free)) return
        viewport.setRoom(full, free, focus)
        place()
    }

    /** How much larger than the room there is. */
    var zoom by mutableFloatStateOf(1f); private set
    private fun zoomBy(factor: Float, around: Point) {
        viewport.zoomBy(factor, around)
        zoom = viewport.zoom
        if (!Viewport.isFit(zoom)) session.used?.invoke(WeeklyNote.Use.Zoom)
    }

    /** To the next step, or without one back to all of it. */
    fun step(larger: Boolean?) {
        stopGliding()
        zoomBy((if (larger == null) 1f else viewport.step(larger)) / viewport.zoom, viewport.free.middle)
        focus = viewport.fraction(viewport.free.middle)
        place()
    }

    /** Another display is on the screen now, so big: all of it, and the pointer in the middle or where the mouse is. Over there it is still on the old one. */
    fun displayChanged(size: Pair<Int, Int>?) {
        letGoOfAll()
        typing?.forget()
        size?.let { (width, height) -> setPictureSize(width, height) }
        step(null)
        val at = mouseAt
        focus = if (at == null) Point(0.5f, 0.5f) else viewport.fraction(at)
        if (at == null) pointer.toMiddle(viewport) else pointer.put(at, viewport)
        coveredSince = null
        fadesSince = SystemClock.uptimeMillis()
        invalidate()
        computer.pointer(focus)
        session.pictures.look()
    }
    /** All of the picture, also while it is zoomed. The window keeps screenshots out, as long as a computer is open. */
    private fun copy(done: (ImageBitmap?) -> Unit) {
        val (width, height) = session.size ?: return done(null)
        val scale = minOf(1f, SmallPictures.LONGEST / maxOf(width, height).toFloat())
        val small = createBitmap((width * scale).roundToInt().coerceAtLeast(1), (height * scale).roundToInt().coerceAtLeast(1))
        val before = covers
        // Once it was covered, it may be another display already.
        try { PixelCopy.request(video, small, { done(small.takeIf { _ -> it == PixelCopy.SUCCESS && before == covers && coveredSince == null }?.asImageBitmap()) }, handler ?: return done(null)) }
        catch (_: IllegalArgumentException) { done(null) }
    }
    /** The new picture comes out of the dark. A copy of the old one would lie in the window, where screenshots could see it. */
    private var fadesSince: Long? = null
    /** Dark since then, until the size of the new picture is known here. */
    private var coveredSince: Long? = null
    private var covers = 0
    private fun cover(done: () -> Unit) {
        covers++
        coveredSince = SystemClock.uptimeMillis()
        invalidate()
        // It is drawn in the first frame, and on the screen by the third.
        after(3, done)
    }
    private fun after(frames: Int, work: () -> Unit) { if (frames == 0) work() else postOnAnimation { after(frames - 1, work) } }
    private val dark = Paint().apply { color = 0xFF000000.toInt() }
    private fun drawFade(canvas: Canvas) {
        val now = SystemClock.uptimeMillis()
        // Should the new picture not come after all, the old one is back.
        coveredSince?.let { if (now - it > COVERED) { coveredSince = null; fadesSince = now } }
        val part = if (coveredSince != null) 0f else (now - (fadesSince ?: return)) / FADE
        if (part >= 1) { fadesSince = null; return }
        dark.alpha = ((1 - part) * 255).roundToInt()
        // All of it, because the picture gets its new place a moment later.
        canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), dark)
        postInvalidateOnAnimation()
    }

    private fun place() {
        viewport.frame.let { video.layout(it.left.roundToInt(), it.top.roundToInt(), it.right.roundToInt(), it.bottom.roundToInt()) }
        if (isMouse) { pointer.stay(viewport); invalidate() }
    }
    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) = place()
    override fun onMeasure(widthSpec: Int, heightSpec: Int) {
        setMeasuredDimension(MeasureSpec.getSize(widthSpec), MeasureSpec.getSize(heightSpec))
        viewport.frame.let { video.measure(MeasureSpec.makeMeasureSpec(it.width.roundToInt(), MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(it.height.roundToInt(), MeasureSpec.EXACTLY)) }
    }

    override fun onAttachedToWindow() { super.onAttachedToWindow(); requestFocus(); clipboard.start(); session.closing = ::hideKeyboard; session.covering = ::cover; session.copying = ::copy; devices.registerInputDeviceListener(unplugged, null) }
    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        removeCallbacks(holding)
        own.forget()
        leavePad()
        stopGliding()
        clipboard.stop()
        session.closing = null
        session.covering = null
        session.copying = null
        devices.unregisterInputDeviceListener(unplugged)
        shortcuts.forget()
    }

    private val devices get() = context.getSystemService(InputManager::class.java)
    /** What was held on a keyboard that is gone is never let go. */
    private val unplugged = object : InputManager.InputDeviceListener {
        override fun onInputDeviceAdded(id: Int) {}
        override fun onInputDeviceChanged(id: Int) {}
        override fun onInputDeviceRemoved(id: Int) { shortcuts.forget(); own.forget(); keys.releaseAll() }
    }

    /** Nothing may stay down on the other computer when this window no longer hears about it. */
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) clipboard.send() else { shortcuts.forget(); own.forget(); keys.releaseAll() }
    }

    // MARK: Fingers

    private sealed interface Gesture {
        data object None : Gesture
        /** One finger, not decided yet. */
        class Touching(val at: Point, val clicks: Int) : Gesture
        data object Dragging : Gesture
        /** Two fingers, not decided yet. */
        class Pair(val at: Point, val apart: Float) : Gesture
        data object Scrolling : Gesture
        data object Pinching : Gesture
        /** Nothing more until every finger is up. */
        data object Finished : Gesture
    }

    private var gesture: Gesture = Gesture.None
    private var last = Point(0f, 0f)
    private var lastApart = 0f
    private var lastTime = 0L
    private var speedX = 0f
    private var speedY = 0f
    private var tapTime = 0L
    private var tapAt = Point(0f, 0f)
    private var taps = 0
    /** Held still: a right click. */
    private val holding = Runnable {
        val touching = gesture as? Gesture.Touching ?: return@Runnable
        performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
        click(1, touching.at, 1)
        gesture = Gesture.Finished
    }

    private fun MotionEvent.at(index: Int = 0) = Point(getX(index), getY(index))
    private fun MotionEvent.middle() = Point((getX(0) + getX(1)) / 2, (getY(0) + getY(1)) / 2)
    private fun MotionEvent.apart() = distance(at(0), at(1))
    private fun distance(a: Point, b: Point) = hypot(a.x - b.x, a.y - b.y)

    /** How many times in a row this place was tapped. */
    private fun count(at: Point, time: Long): Int {
        taps = if (time - tapTime < ViewConfiguration.getDoubleTapTimeout() && distance(at, tapAt) < 24 * unit) taps + 1 else 1
        tapTime = time; tapAt = at
        return taps
    }

    @SuppressLint("ClickableViewAccessibility")   // a tap means something only on the other computer
    override fun onTouchEvent(event: MotionEvent): Boolean {
        session.touch()
        // A finger that was still down when something came in front.
        if (!isInFront) return true
        if (event.isFromSource(InputDevice.SOURCE_MOUSE)) return mouse(event)
        mouseAt = null
        // A pen works as ever.
        if (event.actionMasked == MotionEvent.ACTION_DOWN) isOnPad = isMouse && event.getToolType(0) == MotionEvent.TOOL_TYPE_FINGER
        if (isOnPad) { pad(event); return true }
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                stopGliding()
                // The black around the picture isn't part of the other screen. A little beyond the edge still counts as the edge.
                if (!viewport.frame.contains(event.at(), 20 * unit)) gesture = Gesture.Finished
                else {
                    gesture = Gesture.Touching(event.at(), count(event.at(), event.eventTime))
                    postDelayed(holding, ViewConfiguration.getLongPressTimeout().toLong())
                }
            }
            MotionEvent.ACTION_POINTER_DOWN -> if (event.pointerCount == 2 && (gesture is Gesture.Touching || gesture == Gesture.Finished)) {
                removeCallbacks(holding)
                gesture = Gesture.Pair(event.middle(), event.apart())
            }
            MotionEvent.ACTION_MOVE -> move(event)
            MotionEvent.ACTION_POINTER_UP -> lift(event, isLast = false)
            MotionEvent.ACTION_UP -> { lift(event, isLast = true); gesture = Gesture.None }
            MotionEvent.ACTION_CANCEL -> {
                removeCallbacks(holding)
                if (gesture == Gesture.Dragging) press(0, false, event.at(), 1)
                gesture = Gesture.None
            }
        }
        return true
    }

    private fun move(event: MotionEvent) {
        when (val now = gesture) {
            is Gesture.Touching -> if (distance(now.at, event.at()) > 10 * unit) {
                removeCallbacks(holding)
                press(0, true, now.at, now.clicks)
                point(event.at())
                gesture = Gesture.Dragging
            }
            Gesture.Dragging -> point(event.at())
            is Gesture.Pair -> if (event.pointerCount >= 2) {
                last = event.middle(); lastApart = event.apart(); rest(event.eventTime)
                if (abs(lastApart - now.apart) > 14 * unit) gesture = Gesture.Pinching
                else if (distance(now.at, last) > 8 * unit) {
                    // What is under the fingers scrolls.
                    point(now.at)
                    gesture = Gesture.Scrolling
                }
            }
            Gesture.Scrolling -> if (event.pointerCount >= 2) {
                val to = event.middle()
                scroll(to.x - last.x, to.y - last.y)
                hurry(to.x - last.x, to.y - last.y, event.eventTime)
                last = to
            }
            Gesture.Pinching -> if (event.pointerCount >= 2) {
                val to = event.middle()
                val apart = event.apart()
                pinch(if (lastApart > 1) apart / lastApart else 1f, to, to.x - last.x, to.y - last.y)
                last = to; lastApart = apart
            }
            else -> {}
        }
    }

    private fun lift(event: MotionEvent, isLast: Boolean) {
        removeCallbacks(holding)
        when (val now = gesture) {
            is Gesture.Touching -> click(0, now.at, now.clicks)
            Gesture.Dragging -> if (event.actionIndex == 0) { press(0, false, event.at(), 1); gesture = Gesture.Finished }
            Gesture.Scrolling -> {
                // Fingers that rested before lifting meant to stop.
                if (event.eventTime - lastTime < 50) glide()
                gesture = Gesture.Finished
            }
            else -> if (!isLast) gesture = Gesture.Finished
        }
    }

    private fun pinch(factor: Float, around: Point, dx: Float, dy: Float) {
        viewport.moveBy(dx, dy)
        zoomBy(factor, around)
        focus = viewport.fraction(viewport.free.middle)
        place()
    }

    /** How fast two fingers scroll, for when they let go. */
    private fun hurry(dx: Float, dy: Float, time: Long) {
        val passed = max(4, time - lastTime) / 1000f
        speedX = 0.6f * speedX + 0.4f * dx / passed
        speedY = 0.6f * speedY + 0.4f * dy / passed
        lastTime = time
    }
    private fun rest(time: Long) { lastTime = time; speedX = 0f; speedY = 0f }

    // MARK: Fingers that move a pointer

    /** Chosen in the controls. The pointer begins in the middle of what is seen. */
    var isMouse = false
        set(value) {
            if (field == value) return
            field = value
            isPointerShown = true
            pointer.toMiddle(viewport)
            invalidate()
        }
    private val pad = MousePad()
    /** These fingers, the oldest first. */
    private var isOnPad = false
    private val fingers = mutableListOf<Int>()
    private val pointer = GlassPointer(unit)
    private val tip get() = pointer.tip(viewport)
    /** A connected mouse has a pointer of its own. Ours goes along unseen until a finger comes back. */
    private var isPointerShown = true

    /** They have an arrow of their own, and this one would shine through. */
    var isUnderTips = false
        set(value) { if (field != value) { field = value; invalidate() } }

    private val padHolding = Runnable { act(pad.held(), SystemClock.uptimeMillis()) }
    private fun leavePad() { removeCallbacks(padHolding); stopPushing(); pad.forget() }

    private fun pad(event: MotionEvent) {
        fun places() = fingers.map(event::findPointerIndex).filter { it >= 0 }.map { Point(event.getX(it) / unit, event.getY(it) / unit) }
        val time = event.eventTime
        val finger = event.getPointerId(event.actionIndex)
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> {
                if (event.actionMasked == MotionEvent.ACTION_DOWN) { stopGliding(); fingers.clear(); pointer.began() }
                fingers += finger
                isPointerShown = true
                act(pad.began(places(), time), time)
                removeCallbacks(padHolding)
                if (pad.mayHold) postDelayed(padHolding, MousePad.HOLD)
            }
            MotionEvent.ACTION_MOVE -> act(pad.moved(places(), time), time)
            MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP, MotionEvent.ACTION_CANCEL -> {
                removeCallbacks(padHolding)
                val isCancelled = event.actionMasked == MotionEvent.ACTION_CANCEL || (Build.VERSION.SDK_INT >= 33 && event.flags and MotionEvent.FLAG_CANCELED != 0)
                val isOne = event.actionMasked == MotionEvent.ACTION_POINTER_UP
                val isFirst = !isOne || finger == fingers.firstOrNull()
                if (isOne) fingers -= finger else fingers.clear()
                act(pad.ended(isFirst, fingers.size, time, isCancelled), time)
            }
        }
        if (!pad.isPointing) stopPushing()
    }

    private fun showPointer() { focus = pointer.place; invalidate(); point(tip) }
    private fun act(acts: List<MousePad.Act>, time: Long) {
        for (act in acts) when (act) {
            is MousePad.Act.Move -> {
                pointer.move(act.x, act.y, viewport)
                showPointer()
                if (pad.isPointing) startPushing()
            }
            MousePad.Act.Back -> { pointer.back(viewport); showPointer() }
            is MousePad.Act.Click -> click(0, tip, act.count)
            MousePad.Act.RightClick -> click(1, tip, 1)
            MousePad.Act.Hold -> {
                performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
                point(tip)
                press(0, true, tip, 1)
            }
            MousePad.Act.LetGo -> press(0, false, tip, 1)
            MousePad.Act.StartScroll -> { rest(time); point(tip) }
            is MousePad.Act.Scroll -> { scroll(act.x * unit, act.y * unit); hurry(act.x * unit, act.y * unit, time) }
            // Fingers that rested before lifting meant to stop.
            MousePad.Act.EndScroll -> if (time - lastTime < 50) glide()
            is MousePad.Act.Pinch -> pinch(act.factor, Point(act.around.x * unit, act.around.y * unit), act.x * unit, act.y * unit)
        }
    }

    /** Near an edge the pointer pushes a picture larger than its room that way, for as long as the finger is down. */
    private var pushing: Choreographer.FrameCallback? = null
    private fun startPushing() {
        if (pushing != null || !pointer.isAtEdge(viewport)) return
        var before = SystemClock.uptimeMillis()
        pushing = object : Choreographer.FrameCallback {
            override fun doFrame(nanos: Long) {
                if (pushing !== this) return
                val now = SystemClock.uptimeMillis()
                val passed = (now - before).coerceIn(0, 50) / 1000f
                before = now
                if (!isInFront || !pad.isPointing) return stopPushing()
                if (passed > 0) {
                    if (!pointer.push(viewport, passed)) return stopPushing()
                    // What is dragged comes along.
                    place()
                    showPointer()
                }
                Choreographer.getInstance().postFrameCallback(this)
            }
        }.also(Choreographer.getInstance()::postFrameCallback)
    }
    private fun stopPushing() { pushing?.let(Choreographer.getInstance()::removeFrameCallback); pushing = null }

    /** The usual arrow, over the picture and never larger with zoom. */
    override fun dispatchDraw(canvas: Canvas) {
        super.dispatchDraw(canvas)
        drawFade(canvas)
        if (!isMouse || !isPointerShown || isUnderTips || session.size == null || viewport.seen.isEmpty) return
        val at = tip
        canvas.withTranslation(at.x, at.y) { scale(unit, unit); drawArrow(this) }
    }

    // MARK: A connected mouse or trackpad

    /** Of a connected mouse, as long as no finger took over. */
    private var mouseAt: Point? = null
    private fun mouseMoved(to: Point) {
        mouseAt = to
        if (isMouse) { isPointerShown = false; pointer.put(to, viewport); invalidate() }
        point(to)
    }

    /** Its button went down on the picture, not on something that lies over it. Android tells every view below the mouse about the button itself. */
    private var isPressedHere = false

    private fun mouse(event: MotionEvent): Boolean {
        when (event.actionMasked) { MotionEvent.ACTION_DOWN -> isPressedHere = true; MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> isPressedHere = false }
        if (Build.VERSION.SDK_INT >= 34 && event.actionMasked != MotionEvent.ACTION_UP) {
            // A trackpad says how far the content moves, and how much larger it gets.
            if (event.classification == MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE) {
                if (event.actionMasked == MotionEvent.ACTION_MOVE) scroll(-sum(event, MotionEvent.AXIS_GESTURE_SCROLL_X_DISTANCE), -sum(event, MotionEvent.AXIS_GESTURE_SCROLL_Y_DISTANCE))
                return true
            }
            if (event.classification == MotionEvent.CLASSIFICATION_PINCH) {
                if (event.actionMasked == MotionEvent.ACTION_MOVE) {
                    zoomBy(event.getAxisValue(MotionEvent.AXIS_GESTURE_PINCH_SCALE_FACTOR), event.middleOfAll())
                    place()
                }
                return true
            }
        }
        if (event.actionMasked == MotionEvent.ACTION_MOVE) mouseMoved(event.at())
        return true
    }

    private fun MotionEvent.middleOfAll() = Point((0 until pointerCount).map { getX(it) }.average().toFloat(), (0 until pointerCount).map { getY(it) }.average().toFloat())
    /** Several small moves may arrive as one event. */
    private fun sum(event: MotionEvent, axis: Int) = event.getAxisValue(axis) + (0 until event.historySize).fold(0f) { sum, i -> sum + event.getHistoricalAxisValue(axis, i) }

    override fun onGenericMotionEvent(event: MotionEvent): Boolean {
        if (!event.isFromSource(InputDevice.SOURCE_CLASS_POINTER)) return super.onGenericMotionEvent(event)
        if (!isInFront) return false
        session.touch()
        when (event.actionMasked) {
            MotionEvent.ACTION_HOVER_ENTER, MotionEvent.ACTION_HOVER_MOVE -> mouseMoved(event.at())
            MotionEvent.ACTION_BUTTON_PRESS, MotionEvent.ACTION_BUTTON_RELEASE -> button(event.actionButton, event.actionMasked == MotionEvent.ACTION_BUTTON_PRESS, event.at(), event.eventTime)
            MotionEvent.ACTION_SCROLL -> { own.clicked(); computer.scroll(event.getAxisValue(MotionEvent.AXIS_HSCROLL) * -LINES, event.getAxisValue(MotionEvent.AXIS_VSCROLL) * LINES, false, keys.modifiers) }
        }
        return true
    }

    /** Of a mouse. Not when it went down on something else. */
    internal fun button(which: Int, down: Boolean, at: Point, time: Long) {
        if (!isInFront || !isPressedHere) return
        val button = when (which) { MotionEvent.BUTTON_PRIMARY -> 0; MotionEvent.BUTTON_SECONDARY -> 1; MotionEvent.BUTTON_TERTIARY -> 2; else -> return }
        press(button, down, at, if (down) count(at, time) else max(1, taps))
    }

    // MARK: Messages

    private fun point(at: Point) = computer.pointer(viewport.fraction(at))

    private fun press(button: Int, down: Boolean, at: Point, clicks: Int) {
        if (down) { own.clicked(); typing?.forget() }
        focus = viewport.fraction(at)
        computer.button(focus, button, down, clicks, keys.modifiers)
        // The middle one is no click that typing waits for.
        if (!down) keys.letGo() else if (button < 2) session.displays.clicked()
    }

    private fun click(button: Int, at: Point, clicks: Int) {
        // Moving there first, as a mouse would, wakes up things that react to the pointer.
        point(at)
        press(button, true, at, clicks)
        press(button, false, at, clicks)
    }

    /** In pixels of this screen. The other computer's content moves along with the fingers: it is usually drawn at two pixels to a point. */
    private fun scroll(dx: Float, dy: Float) {
        val width = viewport.frame.width
        if ((dx == 0f && dy == 0f) || width <= 0) return
        val scale = viewport.pictureWidth / 2 / width
        own.clicked()
        computer.scroll(dx * scale, dy * scale, true, keys.modifiers)
    }

    /** Scrolling runs on a little, as everywhere on Android. */
    private var gliding: Choreographer.FrameCallback? = null
    private fun glide() {
        if (hypot(speedX, speedY) < 60 * unit) return
        var before = SystemClock.uptimeMillis()
        gliding = object : Choreographer.FrameCallback {
            override fun doFrame(nanos: Long) {
                if (gliding !== this) return
                val now = SystemClock.uptimeMillis()
                val passed = (now - before) / 1000f
                before = now
                scroll(speedX * passed, speedY * passed)
                val slower = 0.135f.pow(passed / 0.5f)
                speedX *= slower; speedY *= slower
                if (hypot(speedX, speedY) < 20 * unit) stopGliding() else Choreographer.getInstance().postFrameCallback(this)
            }
        }.also(Choreographer.getInstance()::postFrameCallback)
    }
    private fun stopGliding() { gliding?.let(Choreographer.getInstance()::removeFrameCallback); gliding = null }

    // MARK: Keys

    /** False while a card or page is in front: keys are for that one, and nothing may stay down on the other computer. */
    var isInFront = true
        set(value) {
            if (field == value) return
            field = value
            if (!value) { shortcuts.forget(); own.forget(); letGoOfAll(); hideKeyboard() }
            isFocusable = value
            isFocusableInTouchMode = value
            importantForAccessibility = if (value) IMPORTANT_FOR_ACCESSIBILITY_AUTO else IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            if (value) requestFocus()
        }

    private fun letGoOfAll() { removeCallbacks(holding); leavePad(); stopGliding(); gesture = Gesture.Finished; isPressedHere = false; keys.releaseAll() }

    // MARK: Tiptop's own key

    /** False while something is in front that wants an answer. The controls may be open. */
    var takesOwnKey = true
        set(value) { if (field != value) { field = value; if (!value) own.forget() } }
    var canDo: (Char) -> Boolean = { false }
    var does: (Char) -> Unit = {}
    /** Whether the list of the letters shows. */
    var lists: (Boolean) -> Unit = {}
    /** What was picked from it. It goes by itself then, and says so with `listIsGone`. */
    var lights: (Char) -> Unit = {}
    /** Of the keyboard that is typed on, in the language it has now. */
    private var layout: KeyCharacterMap? = null
    private fun ownKey() = OwnKey.which(chosenKey()) { layout?.let { OwnKey.rightAltWrites(it::get) } == true }
    private val waited = Runnable(::listNow)
    private fun listNow() = own.waited()
    private val own: OwnKey = OwnKey(::ownKey, object : OwnKey.Hands {
        // While the controls are open the computer gets nothing.
        override fun send(key: Int, down: Boolean) { if (isInFront) { if (down) keys.press(key, false, keys.modifiers and 16 != 0) else keys.release(key) } }
        override fun can(letter: Char) = canDo(letter)
        override fun act(letter: Char) = does(letter)
        override fun list(shows: Boolean) { if (shows) letGoOfAll(); lists(shows) }
        override fun light(letter: Char) = lights(letter)
        override fun clock(runs: Boolean) { if (runs) postDelayed(waited, OwnKey.PATIENCE) else removeCallbacks(waited) }
    }) { context.getSystemService(AccessibilityManager::class.java).isTouchExplorationEnabled }
    fun pick(letter: Char) = own.picked(letter)
    fun closeList() = own.closed()
    fun listIsGone() = own.gone()
    val keepsPresses get() = own.keepsPresses

    private fun layoutOf(event: KeyEvent) = event.device?.takeIf { !it.isVirtual }?.keyCharacterMap ?: event.keyCharacterMap
    private fun keepsOwn(event: KeyEvent, usage: Int): Boolean {
        if (event.action == KeyEvent.ACTION_UP) return own.up(usage)
        if (event.action != KeyEvent.ACTION_DOWN) return false
        val map = layoutOf(event)
        layout = map
        val state = event.metaState and (KeyEvent.META_SHIFT_MASK or KeyEvent.META_CTRL_MASK or KeyEvent.META_ALT_MASK or KeyEvent.META_META_MASK)
        val isHeld = when (ownKey()) { OwnKey.RIGHT_ALT -> state == KeyEvent.META_ALT_ON or KeyEvent.META_ALT_RIGHT_ON; OwnKey.RIGHT_CONTROL -> state == KeyEvent.META_CTRL_ON or KeyEvent.META_CTRL_RIGHT_ON; else -> false }
        return own.down(usage, OwnKey.letter(usage, event.getUnicodeChar(0), OwnKey.isLatin(map::get)), event.repeatCount > 0, isHeld)
    }

    /** Keys that may be on their way through the on-screen keyboard: when they were pressed, and whether Shift was down. What that one says itself can be wrong. */
    private val onTheWay = mutableMapOf<Int, Pair<Long, Boolean>>()
    private fun hadShift(event: KeyEvent): Boolean? = if (event.repeatCount > 0) null else onTheWay.remove(event.keyCode)?.takeIf { SystemClock.uptimeMillis() - it.first < 1000 }?.second

    /** From the activity, before anything else on this screen sees them: they belong to the other computer. False for the phone's own buttons. */
    fun key(event: KeyEvent): Boolean {
        if (!(isInFront || takesOwnKey) || event.keyCode in OURS || (event.isSystem && event.keyCode != KeyEvent.KEYCODE_MENU)) return false
        val usage = Usages.of(event)
        val isKept = takesOwnKey && usage != null && keepsOwn(event, usage)
        if (!isInFront && !isKept) return false
        session.touch()
        if (isKept) { onTheWay.remove(event.keyCode); return true }
        // An on-screen keyboard may send text this way too.
        if (usage == null) { if (event.action == KeyEvent.ACTION_DOWN && event.unicodeChar != 0) keys.type(event.unicodeChar.toChar().toString()); return true }
        if (event.action == KeyEvent.ACTION_DOWN) {
            // So that copy here, then paste there, works.
            if (usage == Usages.V && event.repeatCount == 0 && !computer.typingWaits) clipboard.send()
            // Shift goes past the on-screen keyboard and this key didn't: typed fast, Shift is up again before this one arrives, or down already though it came later.
            val hadShift = hadShift(event)
            val isDown = keys.modifiers and Usages.modifier(Usages.SHIFT) != 0
            if (Usages.modifier(usage) == 0 && !isDown && (hadShift ?: event.isShiftPressed)) keys.tap(usage, shift = true)
            else keys.press(usage, event.repeatCount > 0, event.isCapsLockOn, withoutShift = isDown && hadShift == false)
        } else if (event.action == KeyEvent.ACTION_UP) keys.release(usage)
        return true
    }

    /** Where shortcuts go before the on-screen keyboard sees them. Google’s keeps Alt to itself, with Shift too, and shows up. */
    var beforeKeyboard: (KeyEvent) -> Boolean = { false }
    private val shortcuts = ShortcutKeys({ keys.altIsCommand() }, chosenKey)
    override fun onKeyPreIme(code: Int, event: KeyEvent): Boolean {
        // Not every keyboard says with each key what else is down. Shift itself takes the short way, so by now the other computer has it.
        if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0 && !KeyEvent.isModifierKey(code)) onTheWay[code] = SystemClock.uptimeMillis() to (event.isShiftPressed || keys.modifiers and Usages.modifier(Usages.SHIFT) != 0)
        return shortcuts.has(code, event.action == KeyEvent.ACTION_DOWN, event.metaState, { key, state -> layoutOf(event).get(key, state) }) && beforeKeyboard(event)
    }

    private val keyboard get() = context.getSystemService(InputMethodManager::class.java)

    /** Shows or hides the on-screen keyboard. */
    fun setTyping(on: Boolean) {
        requestFocus()
        if (on) keyboard.showSoftInput(this, 0) else hideKeyboard()
    }

    /** Also when the computer closes. Once this view is gone, Android would leave the keyboard where it is. */
    private fun hideKeyboard() { keyboard.hideSoftInputFromWindow(windowToken, 0) }

    override fun onCheckIsTextEditor() = true
    private var typing: Typing? = null

    override fun onCreateInputConnection(info: EditorInfo): InputConnection {
        // Nothing typed is learned, corrected or suggested, and passwords are often typed here. Saying that it is a password would leave only Latin letters.
        info.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        info.imeOptions = EditorInfo.IME_ACTION_NONE or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING or EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_FULLSCREEN or EditorInfo.IME_FLAG_NO_ENTER_ACTION
        return Typing(this, ::hadShift, { keyboard.restartInput(this) }) { work ->
            if (!isInFront) return@Typing false
            session.touch()
            // The picture may change in between.
            val waited = computer.typingWaits
            work(keys)
            !waited && !computer.typingWaits
        }.also { typing = it }
    }

    companion object {
        private val ARROW = Path().apply { moveTo(0f, 0f); for ((x, y) in listOf(0f to 15.5f, 3.7f to 12.2f, 6.2f to 17.9f, 8.9f to 16.7f, 6.4f to 11.2f, 11.4f to 10.9f)) lineTo(x, y); close() }
        private val ARROW_INSIDE = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xFF241D19.toInt() }
        /** Half of it lies under the arrow. */
        private val ARROW_EDGE = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xFFFFFFFF.toInt(); style = Paint.Style.STROKE; strokeWidth = 3f; strokeJoin = Paint.Join.ROUND }
        fun drawArrow(canvas: Canvas) { canvas.drawPath(ARROW, ARROW_EDGE); canvas.drawPath(ARROW, ARROW_INSIDE) }

        /** Only the demo turns this on, to take pictures of it. */
        var showsInPictures = false
        /** In milliseconds, `quick`. */
        private const val FADE = 250f
        /** At most, in milliseconds. */
        private const val COVERED = 1000L
        /** One notch of a wheel. */
        private const val LINES = 3f
        private val OURS = setOf(KeyEvent.KEYCODE_BACK, KeyEvent.KEYCODE_VOLUME_UP, KeyEvent.KEYCODE_VOLUME_DOWN, KeyEvent.KEYCODE_VOLUME_MUTE, KeyEvent.KEYCODE_POWER)
    }
}
