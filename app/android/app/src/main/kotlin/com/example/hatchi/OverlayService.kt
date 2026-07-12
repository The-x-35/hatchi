package com.example.hatchi

import android.app.Service
import android.content.Intent
import android.graphics.BitmapFactory
import android.graphics.PixelFormat
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.view.Gravity
import android.view.MotionEvent
import android.view.WindowManager
import android.widget.ImageView
import kotlin.math.abs

/**
 * The floating Hatchi: a draggable pet bubble drawn over EVERY screen
 * (chat-head style). Shows the same rendered snapshot the home-screen
 * widget uses; tap to jump back into the app.
 */
class OverlayService : Service() {
    private var windowManager: WindowManager? = null
    private var petView: ImageView? = null
    private val handler = Handler(Looper.getMainLooper())
    private val refresh = object : Runnable {
        override fun run() {
            loadPetImage()
            handler.postDelayed(this, 20_000)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        windowManager = getSystemService(WINDOW_SERVICE) as WindowManager
        val params = WindowManager.LayoutParams(
            300, 300,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = 40
            y = 300
        }

        val view = ImageView(this)
        loadPetImageInto(view)

        var downX = 0f; var downY = 0f
        var startX = 0; var startY = 0
        var moved = false
        view.setOnTouchListener { v, e ->
            when (e.action) {
                MotionEvent.ACTION_DOWN -> {
                    downX = e.rawX; downY = e.rawY
                    startX = params.x; startY = params.y
                    moved = false; true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = e.rawX - downX; val dy = e.rawY - downY
                    if (abs(dx) > 8 || abs(dy) > 8) moved = true
                    params.x = startX + dx.toInt()
                    params.y = startY + dy.toInt()
                    windowManager?.updateViewLayout(v, params)
                    true
                }
                MotionEvent.ACTION_UP -> {
                    if (!moved) {
                        packageManager.getLaunchIntentForPackage(packageName)?.let {
                            it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(it)
                        }
                    }
                    true
                }
                else -> false
            }
        }
        windowManager?.addView(view, params)
        petView = view
        handler.post(refresh)
    }

    private fun loadPetImage() = petView?.let { loadPetImageInto(it) }

    private fun loadPetImageInto(view: ImageView) {
        val prefs = getSharedPreferences("HomeWidgetPreferences", MODE_PRIVATE)
        val path = prefs.getString("petImage", null) ?: return
        BitmapFactory.decodeFile(path)?.let { view.setImageBitmap(it) }
    }

    override fun onDestroy() {
        handler.removeCallbacks(refresh)
        petView?.let { windowManager?.removeView(it) }
        petView = null
        super.onDestroy()
    }
}
