package id.maden.mattv

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.view.WindowManager
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val CHANNEL = "tv_viewer/intent"
    private val WAKELOCK_CHANNEL = "tv_viewer/wakelock"
    private val SCREEN_TEXT_CHANNEL = "mattv/screen_text"

    private var pendingScreenTextResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        createScreenTextNotificationChannel()

        // Screen wake lock channel — uses FLAG_KEEP_SCREEN_ON (most reliable on Android 14+)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, WAKELOCK_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "enable" -> {
                    runOnUiThread {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    }
                    result.success(true)
                }
                "disable" -> {
                    runOnUiThread {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // Video player intent channel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "openInVideoPlayer" -> {
                    val url = call.argument<String>("url") ?: ""
                    val title = call.argument<String>("title") ?: ""
                    val targetPackage = call.argument<String>("package")
                    try {
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(Uri.parse(url), "video/*")
                            putExtra("title", title)
                            putExtra(Intent.EXTRA_TITLE, title)
                            if (targetPackage != null) {
                                setPackage(targetPackage)
                            }
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        if (intent.resolveActivity(packageManager) != null) {
                            startActivity(intent)
                            result.success(true)
                        } else if (targetPackage != null) {
                            intent.setPackage(null)
                            val chooser = Intent.createChooser(intent, "Open with")
                            chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(chooser)
                            result.success(true)
                        } else {
                            result.success(false)
                        }
                    } catch (e: Exception) {
                        result.error("INTENT_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // Pembaca teks layar (OCR) → subtitle Bahasa Indonesia.
        // Tidak ada audio atau mikrofon yang dipakai: cukup izin rekam layar.
        ScreenTextCaptureService.methodChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SCREEN_TEXT_CHANNEL)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SCREEN_TEXT_CHANNEL).setMethodCallHandler(
            ::handleScreenTextCall
        )
    }

    private fun handleScreenTextCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isSupported" -> result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            "start" -> launchProjectionConsent(result)
            "stop" -> {
                stopService(Intent(this, ScreenTextCaptureService::class.java))
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun launchProjectionConsent(result: MethodChannel.Result) {
        val projectionManager =
            getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        pendingScreenTextResult = result
        startActivityForResult(projectionManager.createScreenCaptureIntent(), REQUEST_PROJECTION)
    }

    @Deprecated("Required for MediaProjection consent result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_PROJECTION) return

        val pending = pendingScreenTextResult
        pendingScreenTextResult = null

        if (resultCode == RESULT_OK && data != null) {
            val serviceIntent = Intent(this, ScreenTextCaptureService::class.java).apply {
                action = ScreenTextCaptureService.ACTION_START
                putExtra(ScreenTextCaptureService.EXTRA_RESULT_CODE, resultCode)
                putExtra(ScreenTextCaptureService.EXTRA_DATA, data)
            }
            try {
                ContextCompat.startForegroundService(this, serviceIntent)
                pending?.success(true)
            } catch (e: Throwable) {
                pending?.error(
                    "PROJECTION_START_FAILED",
                    "Layanan pembaca layar tidak dapat dimulai: ${e.message}",
                    null
                )
            }
        } else {
            pending?.error(
                "PROJECTION_DENIED",
                "Izin merekam layar ditolak pengguna.",
                null
            )
        }
    }

    private fun createScreenTextNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        val channel = NotificationChannel(
            ScreenTextCaptureService.NOTIFICATION_CHANNEL_ID,
            "Subtitle layar TV",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Status layanan pembaca teks layar untuk subtitle Bahasa Indonesia"
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private companion object {
        const val REQUEST_PROJECTION = 4102
    }
}
