package com.chalish.tabletbridge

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
        /** Whether a Mac is connected, and what it wants shown (null until it says). */
        fun onState(connected: Boolean, layout: Layout?)
    }

    /** Told on the main thread, and told the current state as soon as it's set. */
    var listener: Listener? = null
        set(value) {
            field = value
            value?.onState(connected, layout)
        }

    // Only touched on the main thread.
    private var connected = false
    private var layout: Layout? = null

    private fun update(connected: Boolean, layout: Layout?) {
        main.post {
            this.connected = connected
            this.layout = layout
            listener?.onState(connected, layout)
        }
    }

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
        // Together with a new connection's setup, so the size can't slip in between and be missed.
        synchronized(this) {
            hello = message
            outbox?.offer(message)
        }
    }

    /** Drops the message when no Mac is connected. */
    fun send(message: ByteArray) {
        outbox?.offer(message)
    }

    private fun serve(socket: LocalSocket) {
        val queue = LinkedBlockingQueue<ByteArray>()
        synchronized(this) {
            hello?.let { queue.put(it) }
            outbox = queue
        }
        update(connected = true, layout = null)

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
                if (type == Wire.LAYOUT) {
                    Wire.layout(payload)?.let { update(connected = true, layout = it) }
                }
            }
        } catch (_: IOException) {
            // The Mac disconnected.
        }

        outbox = null
        queue.offer(STOP)
        writer.join(1000)
        runCatching { socket.close() }
        update(connected = false, layout = null)
    }

    private val STOP = ByteArray(0)
    private const val TAG = "TabletBridge"
}
