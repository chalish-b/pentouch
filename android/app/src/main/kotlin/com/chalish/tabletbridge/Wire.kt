package com.chalish.tabletbridge

import android.graphics.RectF
import java.nio.ByteBuffer

/** The messages exchanged with the Mac. See docs/protocol.md at the repo root. */
object Wire {
    const val SOCKET_NAME = "tabletbridge"
    const val VERSION = 1

    // Tablet → Mac
    const val HELLO = 1
    const val TOUCH = 2
    const val PEN = 3

    // Mac → tablet
    const val LAYOUT = 17

    const val TOUCH_BEGAN = 1
    const val TOUCH_CANCELED = 2

    const val PEN_HOVER_ENTER = 0
    const val PEN_HOVER_MOVE = 1
    const val PEN_HOVER_EXIT = 2
    const val PEN_DOWN = 3
    const val PEN_MOVE = 4
    const val PEN_UP = 5
    const val PEN_CANCEL = 6

    const val TOOL_PEN = 1
    const val TOOL_ERASER = 2

    fun hello(width: Int, height: Int, xdpi: Float, ydpi: Float): ByteArray =
        message(HELLO, 2 + 2 + 2 + 4 + 4) {
            putShort(VERSION.toShort())
            putShort(width.toShort())
            putShort(height.toShort())
            putFloat(xdpi)
            putFloat(ydpi)
        }

    fun touch(timeNanos: Long, flags: Int, ids: IntArray, xs: FloatArray, ys: FloatArray, count: Int): ByteArray =
        message(TOUCH, 8 + 1 + 1 + count * 9) {
            putLong(timeNanos)
            put(flags.toByte())
            put(count.toByte())
            for (i in 0 until count) {
                put(ids[i].toByte())
                putFloat(xs[i])
                putFloat(ys[i])
            }
        }

    fun pen(
        timeNanos: Long, action: Int, x: Float, y: Float, pressure: Float,
        tilt: Float, orientation: Float, buttons: Int, tool: Int,
    ): ByteArray =
        message(PEN, 8 + 1 + 4 * 5 + 1 + 1) {
            putLong(timeNanos)
            put(action.toByte())
            putFloat(x)
            putFloat(y)
            putFloat(pressure)
            putFloat(tilt)
            putFloat(orientation)
            put(buttons.toByte())
            put(tool.toByte())
        }

    /** What to show, as the Mac sent it. Null if the message is cut short. */
    fun layout(payload: ByteArray): Layout? = try {
        val b = ByteBuffer.wrap(payload)
        fun rect() = RectF(b.float, b.float, b.float, b.float)
        val adjusting = b.get().toInt() and 1 != 0
        val area = rect()
        val buttons = List(b.get().toInt() and 0xff) {
            val frame = rect()
            val flags = b.get().toInt()
            val title = ByteArray(b.get().toInt() and 0xff).also { b.get(it) }
            Layout.Button(frame, String(title, Charsets.UTF_8), pressed = flags and 1 != 0, inactive = flags and 2 != 0)
        }
        val caption = ByteArray(b.get().toInt() and 0xff).also { b.get(it) }
        Layout(area, buttons, adjusting, String(caption, Charsets.UTF_8))
    } catch (_: java.nio.BufferUnderflowException) {
        null
    }

    private inline fun message(type: Int, length: Int, fill: ByteBuffer.() -> Unit): ByteArray {
        val buffer = ByteBuffer.allocate(3 + length)  // big-endian by default
        buffer.put(type.toByte())
        buffer.putShort(length.toShort())
        buffer.fill()
        return buffer.array()
    }
}

/** The Mac's choice of what the tablet shows: the drawing area's outline and the buttons. */
class Layout(val area: RectF, val buttons: List<Button>, val adjusting: Boolean, val caption: String) {
    class Button(val frame: RectF, val title: String, val pressed: Boolean, val inactive: Boolean)
}
