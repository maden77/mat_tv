package id.maden.mattv

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val CHANNEL = "tv_viewer/intent"
    private val WAKELOCK_CHANNEL = "tv_viewer/wakelock"
    private val TRANSLATION_CHANNEL = "mattv/translation_capture"

    private var pendingTranslationResult: MethodChannel.Result? = null
    private var pendingUseMic = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        createTranslationNotificationChannel()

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

        // Internal audio capture for on-device voice translation.
        TranslationCaptureService.methodChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, TRANSLATION_CHANNEL)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, TRANSLATION_CHANNEL).setMethodCallHandler(
            ::handleTranslationCall
        )
    }

    private fun handleTranslationCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isSupported" -> result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
            "start" -> startTranslationCapture(result, call.argument<Boolean>("useMic") ?: false)
            "stop" -> {
                stopService(Intent(this, TranslationCaptureService::class.java))
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun startTranslationCapture(result: MethodChannel.Result, useMic: Boolean) {
        pendingUseMic = useMic

        if (!useMic && Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            result.error("UNSUPPORTED", "Capture audio internal membutuhkan Android 10 (API 29).", null)
            return
        }

        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO)
            != PackageManager.PERMISSION_GRANTED
        ) {
            pendingTranslationResult = result
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.RECORD_AUDIO),
                REQUEST_RECORD_AUDIO
            )
            return
        }

        if (useMic) {
            startMicService(result)
        } else {
            launchProjectionConsent(result)
        }
    }

    private fun startMicService(result: MethodChannel.Result) {
        val serviceIntent = Intent(this, TranslationCaptureService::class.java).apply {
            action = TranslationCaptureService.ACTION_START
            putExtra(TranslationCaptureService.EXTRA_USE_MIC, true)
        }
        try {
            ContextCompat.startForegroundService(this, serviceIntent)
            result.success(true)
        } catch (e: Throwable) {
            result.error(
                "MIC_SERVICE_FAILED",
                "Layanan mikrofon tidak dapat dimulai: ${e.message}",
                null
            )
        }
    }

    private fun launchProjectionConsent(result: MethodChannel.Result) {
        val projectionManager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        pendingTranslationResult = result
        startActivityForResult(projectionManager.createScreenCaptureIntent(), REQUEST_PROJECTION)
    }

    @Deprecated("Required for FlutterActivity result handling with projection consent")
    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_RECORD_AUDIO) return

        if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            val pending = pendingTranslationResult
            if (pendingUseMic && pending != null) {
                startMicService(pending)
            } else if (pending != null) {
                launchProjectionConsent(pending)
            }
        } else {
            pendingTranslationResult?.error(
                "RECORD_AUDIO_DENIED",
                "Izin mikrofon tidak diberikan; terjemahan suara tidak dapat dimulai.",
                null
            )
        }
        pendingTranslationResult = null
        pendingUseMic = false
    }

    @Deprecated("Required for MediaProjection consent result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_PROJECTION) return

        if (resultCode == RESULT_OK && data != null) {
            val serviceIntent = Intent(this, TranslationCaptureService::class.java).apply {
                action = TranslationCaptureService.ACTION_START
                putExtra(TranslationCaptureService.EXTRA_RESULT_CODE, resultCode)
                putExtra(TranslationCaptureService.EXTRA_DATA, data)
                putExtra(TranslationCaptureService.EXTRA_USE_MIC, false)
            }
            try {
                ContextCompat.startForegroundService(this, serviceIntent)
                pendingTranslationResult?.success(true)
            } catch (e: Throwable) {
                // e.g. SecurityException when the mediaProjection foreground
                // service type is unavailable on this ROM/Android version.
                pendingTranslationResult?.error(
                    "PROJECTION_START_FAILED",
                    "Layanan capture audio tidak dapat dimulai: ${e.message}",
                    null
                )
            }
        } else {
            pendingTranslationResult?.error(
                "PROJECTION_DENIED",
                "Izin capture audio ditolak pengguna.",
                null
            )
        }
        pendingTranslationResult = null
    }

    private fun createTranslationNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        val channel = NotificationChannel(
            TranslationCaptureService.NOTIFICATION_CHANNEL_ID,
            "Terjemahan suara TV",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Status layanan terjemahan audio ke subtitle Bahasa Indonesia"
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private companion object {
        const val REQUEST_RECORD_AUDIO = 4101
        const val REQUEST_PROJECTION = 4102
    }
}
