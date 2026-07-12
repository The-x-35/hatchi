package com.example.hatchi

import android.content.Intent
import android.net.Uri
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var overlayRunning = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "hatchi/overlay"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "toggle" -> {
                    if (!Settings.canDrawOverlays(this)) {
                        startActivity(
                            Intent(
                                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                Uri.parse("package:$packageName")
                            )
                        )
                        result.success("permission")
                    } else if (overlayRunning) {
                        stopService(Intent(this, OverlayService::class.java))
                        overlayRunning = false
                        result.success("stopped")
                    } else {
                        startService(Intent(this, OverlayService::class.java))
                        overlayRunning = true
                        result.success("started")
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}
