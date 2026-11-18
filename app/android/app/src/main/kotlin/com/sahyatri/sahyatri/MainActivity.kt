package com.sahyatri.sahyatri

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pendingNotif: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Android 13+: the trip tracker's foreground-service notification is only shown when
        // POST_NOTIFICATIONS is granted before the service starts. Returns whether it is granted.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sahyatri/notifications")
            .setMethodCallHandler { call, result ->
                when {
                    call.method != "request" -> result.notImplemented()
                    Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU -> result.success(true)
                    checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED ->
                        result.success(true)
                    pendingNotif != null -> result.success(false)
                    else -> {
                        pendingNotif = result
                        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIF_REQUEST)
                    }
                }
            }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != NOTIF_REQUEST) return
        pendingNotif?.success(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED)
        pendingNotif = null
    }

    private companion object {
        const val NOTIF_REQUEST = 7301
    }
}
