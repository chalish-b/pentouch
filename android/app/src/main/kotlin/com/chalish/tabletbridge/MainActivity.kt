package com.chalish.tabletbridge

import android.app.Activity
import android.graphics.RectF
import android.os.Bundle
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager

/**
 * A fullscreen surface for the pen and fingers. The Mac app opens it when it connects, and it
 * closes itself when the Mac goes away (switched off, quit, or the cable came out), so it never
 * sits on the tablet keeping the screen awake for nobody.
 */
class MainActivity : Activity(), Link.Listener {
    private lateinit var pad: PadView
    private var wasConnected = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.attributes = window.attributes.apply {
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            // You look at the monitor, not the tablet: keep the outline visible and the rest dark.
            screenBrightness = 0.15f
        }
        pad = PadView(this)
        setContentView(pad)
        window.insetsController?.apply {
            hide(WindowInsets.Type.systemBars())
            systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
        Link.start()
        Link.listener = this
    }

    override fun onDestroy() {
        if (Link.listener === this) Link.listener = null
        super.onDestroy()
    }

    override fun onState(connected: Boolean, area: RectF?) {
        pad.connected = connected
        pad.area = area
        if (connected) {
            wasConnected = true
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            if (wasConnected) finish()
        }
    }
}
