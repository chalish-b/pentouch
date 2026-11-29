package com.chalish.tabletbridge

import android.graphics.RectF
import android.net.LocalServerSocket
import android.net.LocalSocket
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.IOException
import java.util.concurrent.LinkedBlockingQueue
import kotlin.concurrent.thread

/**
 * The connection to the Mac. It lives as long as the process, so the surface can come and go
 * without dropping the Mac: the app listens on a local socket that the Mac reaches through
 * `adb forward`, and serves one connection at a time.
 *
 * Messages are queued and written on their own thread, so the UI thread never waits on the socket.
 */
object Link {
    interface Listener {
        fun onConnected(connected: Boolean)
        fun onArea(area: RectF?)
    }

    /** Called on the main thread. */
    var listener: Listener? = null

    private val main = Handler(Looper.getMainLooper())
    @Volatile private var hello: ByteArray? = null
    @Volatile private var outbox: LinkedBlockingQueue<ByteArray>? = null
    private var started = false

    fun start() {
        if (started) return
        started = true
        thread(name = "link-accept", isDaemon = true) {
            val server = LocalServerSocket(Wire.SOCKET_NAME)
            while (true) {
                val socket = try {
                    server.accept()
                } catch (e: IOException) {
                    Log.w(TAG, "accept failed", e)
                    Thread.sleep(500)
                    continue
                }
                serve(socket)
            }
        }
    }

    /** The view's size, sent now and to every Mac that connects later. */
    fun setSize(message: ByteArray) {
        hello = message
        send(message)
    }

    /** Drops the message when no Mac is connected. */
    fun send(message: ByteArray) {
        outbox?.offer(message)
    }

    private fun serve(socket: LocalSocket) {
        val queue = LinkedBlockingQueue<ByteArray>()
        hello?.let { queue.put(it) }
        outbox = queue
        main.post { listener?.onConnected(true) }

        val writer = thread(name = "link-write", isDaemon = true) {
            try {
                val out = BufferedOutputStream(socket.outputStream, 64 * 1024)
                while (true) {
                    val message = queue.take()
                    if (message === STOP) break
                    out.write(message)
                    // Batch whatever is already waiting, but never hold a sample back.
                    if (queue.isEmpty()) out.flush()
                }
            } catch (_: IOException) {
            } catch (_: InterruptedException) {
            }
            // A failed write means the Mac is gone; closing the socket also ends the reader below.
            runCatching { socket.close() }
        }

        try {
            val input = DataInputStream(socket.inputStream)
            while (true) {
                val type = input.readUnsignedByte()
                val length = input.readUnsignedShort()
                val payload = ByteArray(length)
                input.readFully(payload)
                if (type == Wire.AREA && length >= 16) {
                    val b = java.nio.ByteBuffer.wrap(payload)
                    val area = RectF(b.float, b.float, b.float, b.float)
                    main.post { listener?.onArea(area.takeIf { it.width() > 0 && it.height() > 0 }) }
                }
            }
        } catch (_: IOException) {
            // The Mac disconnected.
        }

        outbox = null
        queue.offer(STOP)
        writer.join(1000)
        runCatching { socket.close() }
        main.post {
            listener?.onArea(null)
            listener?.onConnected(false)
        }
    }

    private val STOP = ByteArray(0)
    private const val TAG = "TabletBridge"
}
