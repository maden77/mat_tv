package id.maden.mattv

import android.app.Notification
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import io.flutter.plugin.common.MethodChannel

/**
 * Captures media playback as 16 kHz mono PCM for the on-device Whisper pipeline.
 *
 * Android's AudioPlaybackCapture API targets another playback app in the same
 * user profile. If the current player's capture policy prevents access, the
 * service emits `captureError` and stops; the Dart layer keeps this limitation
 * visible instead of pretending a microphone was used.
 */
class TranslationCaptureService : Service() {
    private var projection: MediaProjection? = null
    private var audioRecord: AudioRecord? = null
    private var captureThread: Thread? = null
    @Volatile private var capturing = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopCapture()
            stopSelf()
            return START_NOT_STICKY
        }

        val useMic = intent?.getBooleanExtra(EXTRA_USE_MIC, false) ?: false

        if (useMic) {
            // Microphone fallback: no MediaProjection consent required; the mic
            // hears the speaker output and works on ROMs that block internal
            // playback capture of this app.
            startForegroundCapture(useMic = true)
            startAudioCapture(useMic = true)
            return START_NOT_STICKY
        }

        val resultCode = intent?.getIntExtra(EXTRA_RESULT_CODE, 0) ?: 0
        val data = intent?.getParcelableExtra<Intent>(EXTRA_DATA)
        if (resultCode == 0 || data == null) {
            stopSelf()
            return START_NOT_STICKY
        }

        startForegroundCapture(useMic = false)
        startProjection(resultCode, data)
        return START_NOT_STICKY
    }

    private fun startForegroundCapture(useMic: Boolean) {
        val notification: Notification = NotificationCompat.Builder(this, NOTIFICATION_CHANNEL_ID)
            .setContentTitle("Mat TV — Terjemahan suara aktif")
            .setContentText("Memproses audio siaran menjadi subtitle Bahasa Indonesia")
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .build()

        if (Build.VERSION.SDK_INT >= 34) {
            val flags = if (useMic) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            } else {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            }
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, flags)
        } else {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, 0)
        }
    }

    @Suppress("DEPRECATION")
    private fun startProjection(resultCode: Int, data: Intent) {
        try {
            val manager = getSystemService(MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            projection = manager.getMediaProjection(resultCode, data)
            projection?.registerCallback(object : MediaProjection.Callback() {
                override fun onStop() {
                    stopCapture()
                    stopSelf()
                }
            }, Handler(Looper.getMainLooper()))

            startAudioCapture(useMic = false)
        } catch (e: Throwable) {
            // SecurityException on Android 14+ (missing foreground type),
            // IllegalStateException on restricted ROMs — report and stop cleanly
            // instead of crashing the host process.
            methodChannel?.invokeMethod("captureError", e.message ?: "Gagal memulai MediaProjection.")
            stopCapture()
            stopSelf()
        }
    }

    private fun startAudioCapture(useMic: Boolean) {
        val projection = projection
        if (!useMic && projection == null) {
            methodChannel?.invokeMethod("captureError", "MediaProjection tidak tersedia.")
            stopSelf()
            return
        }

        val sampleRate = 16000
        val minBuffer = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        if (minBuffer <= 0) {
            methodChannel?.invokeMethod("captureError", "Buffer audio tidak didukung di perangkat ini.")
            stopSelf()
            return
        }

        val audioFormat = AudioFormat.Builder()
            .setSampleRate(sampleRate)
            .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .build()

        try {
            val builder = AudioRecord.Builder()
                .setAudioFormat(audioFormat)
                .setBufferSizeInBytes(minBuffer * 4)
            if (useMic) {
                builder.setAudioSource(MediaRecorder.AudioSource.MIC)
            } else {
                val captureConfig = AudioPlaybackCaptureConfiguration.Builder(projection!!)
                    .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                    .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                    .build()
                builder.setAudioPlaybackCaptureConfig(captureConfig)
            }
            audioRecord = builder.build()
        } catch (e: Throwable) {
            methodChannel?.invokeMethod(
                "captureError",
                "AudioRecord tidak didukung di perangkat ini: ${e.message}",
            )
            stopSelf()
            return
        }

        capturing = true
        captureThread = Thread({
            val record = audioRecord ?: return@Thread
            try {
                record.startRecording()
                val chunk = ByteArray(minBuffer)
                while (capturing) {
                    val read = record.read(chunk, 0, chunk.size, AudioRecord.READ_BLOCKING)
                    if (read > 0) {
                        methodChannel?.invokeMethod("pcmChunk", chunk.copyOf(read))
                    }
                }
            } catch (e: Throwable) {
                methodChannel?.invokeMethod("captureError", e.message ?: "Gagal membuka AudioRecord.")
                stopSelf()
            }
        }, "mat-tv-translation-capture").apply { start() }
    }

    private fun stopCapture() {
        capturing = false
        captureThread?.interrupt()
        captureThread = null
        try {
            audioRecord?.stop()
        } catch (_: Exception) {
        }
        try {
            audioRecord?.release()
        } catch (_: Exception) {
        }
        audioRecord = null
        try {
            projection?.stop()
        } catch (_: Exception) {
        }
        projection = null
    }

    override fun onDestroy() {
        stopCapture()
        super.onDestroy()
    }

    companion object {
        const val ACTION_START = "id.maden.mattv.action.START_TRANSLATION_CAPTURE"
        const val ACTION_STOP = "id.maden.mattv.action.STOP_TRANSLATION_CAPTURE"
        const val EXTRA_RESULT_CODE = "extra_result_code"
        const val EXTRA_DATA = "extra_data"
        const val EXTRA_USE_MIC = "extra_use_mic"
        const val NOTIFICATION_CHANNEL_ID = "mattv_translation_capture"
        const val NOTIFICATION_ID = 4217

        @JvmField
        var methodChannel: MethodChannel? = null
    }
}
