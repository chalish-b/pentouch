package com.chalish.tabletbridge

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View

/**
 * The drawing surface: black, with an outline of the part that maps onto the Mac display and the
 * buttons the Mac asked for. It draws no strokes and decides nothing; it reports every sample to
 * the Mac, which tells it what to show. The system's hover pointer still shows where the pen is.
 */
class PadView(context: Context) : View(context) {
    var connected = false
        set(value) { field = value; invalidate() }
    var layout: Layout? = null
        set(value) { field = value; invalidate() }
    private var penTouching = false

    private val density = resources.displayMetrics.density
    private val outline = Paint().apply {
        style = Paint.Style.STROKE
        strokeWidth = 2 * density
        color = Color.rgb(70, 70, 70)
    }
    // While adjusting the area: lit up, as something to grab.
    private val adjustingOutline = Paint().apply {
        style = Paint.Style.STROKE
        strokeWidth = 3 * density
        color = Color.rgb(170, 170, 170)
    }
    private val adjustingFill = Paint().apply { color = Color.rgb(28, 28, 28) }
    private val label = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.rgb(90, 90, 90)
        textSize = 18 * density
        textAlign = Paint.Align.CENTER
    }
    private val buttonEdge = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 1.5f * density
        color = Color.rgb(90, 90, 90)
    }
    private val buttonFill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(24, 24, 24) }
    private val buttonPressedFill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(120, 120, 120) }
    private val buttonTitle = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.rgb(180, 180, 180)
        textAlign = Paint.Align.CENTER
    }

    // Reused for every touch frame.
    private val ids = IntArray(MAX_FINGERS)
    private val xs = FloatArray(MAX_FINGERS)
    private val ys = FloatArray(MAX_FINGERS)

    init {
        setBackgroundColor(Color.BLACK)
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        // Every sample as soon as the panel reports it, instead of one batch per display frame.
        requestUnbufferedDispatch(InputDevice.SOURCE_CLASS_POINTER)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        if (w <= 0 || h <= 0) return
        val metrics = resources.displayMetrics
        Link.setSize(Wire.hello(w, h, metrics.xdpi, metrics.ydpi))
    }

    override fun onDraw(canvas: Canvas) {
        if (!connected) {
            canvas.drawText("Waiting for the Mac", width / 2f, height / 2f, label)
            return
        }
        val layout = layout ?: return
        drawArea(canvas, layout)
        for (button in layout.buttons) drawButton(canvas, button)
    }

    private fun drawArea(canvas: Canvas, layout: Layout) {
        val area = layout.area
        if (area.width() <= 0 || area.height() <= 0) return
        val paint = if (layout.adjusting) adjustingOutline else outline
        val inset = paint.strokeWidth / 2
        if (layout.adjusting) canvas.drawRect(area, adjustingFill)
        if (layout.caption.isNotEmpty()) canvas.drawText(layout.caption, area.centerX(), area.centerY(), label)
        canvas.drawRect(area.left + inset, area.top + inset, area.right - inset, area.bottom - inset, paint)
    }

    private fun drawButton(canvas: Canvas, button: Layout.Button) {
        val f = button.frame
        val radius = 6 * density
        canvas.drawRoundRect(f, radius, radius, if (button.pressed) buttonPressedFill else buttonFill)
        val inset = buttonEdge.strokeWidth / 2
        buttonEdge.color = if (button.inactive) Color.rgb(50, 50, 50) else Color.rgb(90, 90, 90)
        canvas.drawRoundRect(f.left + inset, f.top + inset, f.right - inset, f.bottom - inset, radius, radius, buttonEdge)
        // As large as fits, up to a comfortable size.
        buttonTitle.textSize = 16 * density
        val room = f.width() - 8 * density
        val measured = buttonTitle.measureText(button.title)
        if (measured > room && measured > 0) buttonTitle.textSize *= room / measured
        buttonTitle.color = when {
            button.pressed -> Color.WHITE
            button.inactive -> Color.rgb(80, 80, 80)
            else -> Color.rgb(180, 180, 180)
        }
        val baseline = f.centerY() - (buttonTitle.ascent() + buttonTitle.descent()) / 2
        canvas.drawText(button.title, f.centerX(), baseline, buttonTitle)
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (isPen(event)) sendPen(event) else sendTouch(event)
        return true
    }

    override fun onHoverEvent(event: MotionEvent): Boolean {
        if (isPen(event)) sendPen(event)
        return true
    }

    // Side-button presses and releases while hovering arrive here.
    override fun onGenericMotionEvent(event: MotionEvent): Boolean {
        if (isPen(event)) sendPen(event)
        return true
    }

    private fun isPen(event: MotionEvent): Boolean {
        val tool = event.getToolType(0)
        return tool == MotionEvent.TOOL_TYPE_STYLUS || tool == MotionEvent.TOOL_TYPE_ERASER
    }

    private fun sendTouch(event: MotionEvent) {
        val action = event.actionMasked
        if (action == MotionEvent.ACTION_MOVE) {
            for (h in 0 until event.historySize) {
                var count = 0
                for (i in 0 until minOf(event.pointerCount, MAX_FINGERS)) {
                    ids[count] = event.getPointerId(i)
                    xs[count] = event.getHistoricalX(i, h)
                    ys[count] = event.getHistoricalY(i, h)
                    count++
                }
                Link.send(Wire.touch(event.getHistoricalEventTimeNanos(h), 0, ids, xs, ys, count))
            }
        }

        var flags = 0
        if (action == MotionEvent.ACTION_DOWN) flags = flags or Wire.TOUCH_BEGAN
        // Android withdraws touches it judges to be a palm with a cancel, or a lift flagged as canceled.
        val canceled = action == MotionEvent.ACTION_CANCEL || event.flags and MotionEvent.FLAG_CANCELED != 0
        // The finger lifting in this event is no longer on the screen afterwards.
        val lifting = when (action) {
            MotionEvent.ACTION_POINTER_UP -> event.actionIndex
            else -> -1
        }
        var count = 0
        if (action != MotionEvent.ACTION_UP && action != MotionEvent.ACTION_CANCEL) {
            for (i in 0 until minOf(event.pointerCount, MAX_FINGERS)) {
                if (i == lifting) continue
                ids[count] = event.getPointerId(i)
                xs[count] = event.getX(i)
                ys[count] = event.getY(i)
                count++
            }
        }
        if (canceled) flags = flags or Wire.TOUCH_CANCELED
        Link.send(Wire.touch(event.eventTimeNanos, flags, ids, xs, ys, count))
    }

    private fun sendPen(event: MotionEvent) {
        val action = when (event.actionMasked) {
            MotionEvent.ACTION_HOVER_ENTER -> Wire.PEN_HOVER_ENTER
            MotionEvent.ACTION_HOVER_MOVE -> Wire.PEN_HOVER_MOVE
            MotionEvent.ACTION_HOVER_EXIT -> Wire.PEN_HOVER_EXIT
            MotionEvent.ACTION_DOWN -> Wire.PEN_DOWN
            MotionEvent.ACTION_MOVE -> Wire.PEN_MOVE
            MotionEvent.ACTION_UP -> Wire.PEN_UP
            MotionEvent.ACTION_CANCEL -> Wire.PEN_CANCEL
            MotionEvent.ACTION_BUTTON_PRESS, MotionEvent.ACTION_BUTTON_RELEASE ->
                if (penTouching) Wire.PEN_MOVE else Wire.PEN_HOVER_MOVE
            else -> return
        }
        when (action) {
            Wire.PEN_DOWN -> penTouching = true
            Wire.PEN_UP, Wire.PEN_CANCEL -> penTouching = false
        }
        val buttons = if (event.buttonState and SIDE_BUTTON != 0) 1 else 0
        val tool = if (event.getToolType(0) == MotionEvent.TOOL_TYPE_ERASER) Wire.TOOL_ERASER else Wire.TOOL_PEN
        val touching = action == Wire.PEN_DOWN || action == Wire.PEN_MOVE

        if (action == Wire.PEN_MOVE || action == Wire.PEN_HOVER_MOVE) {
            for (h in 0 until event.historySize) {
                Link.send(Wire.pen(
                    event.getHistoricalEventTimeNanos(h), action,
                    event.getHistoricalX(0, h), event.getHistoricalY(0, h),
                    if (touching) event.getHistoricalPressure(0, h) else 0f,
                    event.getHistoricalAxisValue(MotionEvent.AXIS_TILT, 0, h),
                    event.getHistoricalAxisValue(MotionEvent.AXIS_ORIENTATION, 0, h),
                    buttons, tool,
                ))
            }
        }
        Link.send(Wire.pen(
            event.eventTimeNanos, action, event.x, event.y,
            if (touching) event.pressure else 0f,
            event.getAxisValue(MotionEvent.AXIS_TILT),
            event.getAxisValue(MotionEvent.AXIS_ORIENTATION),
            buttons, tool,
        ))
    }

    private companion object {
        const val MAX_FINGERS = 10
        // Samsung reports the S Pen's button as the secondary button; other styluses use the stylus one.
        const val SIDE_BUTTON = MotionEvent.BUTTON_STYLUS_PRIMARY or MotionEvent.BUTTON_SECONDARY
    }
}
