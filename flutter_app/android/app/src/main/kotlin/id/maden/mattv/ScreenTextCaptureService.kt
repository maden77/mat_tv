package id.maden.mattv

import android.app.Notification
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.Image
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.util.DisplayMetrics
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import com.google.mlkit.nl.languageid.LanguageIdentification
import com.google.mlkit.nl.languageid.LanguageIdentifier
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.Text
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executor

/**
 * Membaca teks yang tampil di layar (mis. subtitle atau teks terjemahan yang
 * sudah ada di siaran/aplikasi lain) dengan MediaProjection + ML Kit OCR.
 *
 * Tidak ada audio yang direkam sama sekali: tidak ada AudioRecord, tidak ada
 * mikrofon, dan tidak ada izin RECORD_AUDIO. Hasil OCR dikirim ke Dart, lalu
 * diterjemahkan ke Bahasa Indonesia oleh ML Kit Translation on-device.
 */
class ScreenTextCaptureService : Service() {

    private var projection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null

    private var recognizer: TextRecognizer? = null
    private var languageIdentifier: LanguageIdentifier? = null

    private var ocrThread: HandlerThread? = null
    private var ocrHandler: Handler? = null

    @Volatile private var capturing = false
    @Volatile private var ocrBusy = false

    private var frameWidth = 0
    private var frameHeight = 0
    private var lastNormalizedText = ""
    private var lastEmitAt = 0L

    private val mainHandler = Handler(Looper.getMainLooper())

    private val captureLoop = object : Runnable {
        override fun run() {
            if (!capturing) return
            try {
                captureFrame()
            } catch (t: Throwable) {
                invokeOnMain("captureError", t.message ?: "Gagal membaca layar.")
            }
            ocrHandler?.postDelayed(this, FRAME_INTERVAL_MS)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun invokeOnMain(method: String, arguments: Any?) {
        mainHandler.post {
            try {
                methodChannel?.invokeMethod(method, arguments)
            } catch (_: Throwable) {
                // Engine sudah dilepas; abaikan.
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopCapture()
            stopSelf()
            return START_NOT_STICKY
        }

        val resultCode = intent?.getIntExtra(EXTRA_RESULT_CODE, 0) ?: 0
        @Suppress("DEPRECATION")
        val data = intent?.getParcelableExtra<Intent>(EXTRA_DATA)
        if (resultCode == 0 || data == null) {
            stopSelf()
            return START_NOT_STICKY
        }

        startForegroundCapture()
        startProjection(resultCode, data)
        return START_NOT_STICKY
    }

    private fun startForegroundCapture() {
        val notification: Notification = NotificationCompat.Builder(this, NOTIFICATION_CHANNEL_ID)
            .setContentTitle("Mat TV — Subtitle layar aktif")
            .setContentText("Membaca teks di layar untuk diterjemahkan ke Bahasa Indonesia")
            .setSmallIcon(android.R.drawable.ic_menu_view)
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .build()

        if (Build.VERSION.SDK_INT >= 34) {
            ServiceCompat.startForeground(
                this,
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            )
        } else {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, 0)
        }
    }

    @Suppress("DEPRECATION")
    private fun startProjection(resultCode: Int, data: Intent) {
        try {
            val manager = getSystemService(MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            val mp = manager.getMediaProjection(resultCode, data)
                ?: throw IllegalStateException("MediaProjection tidak tersedia.")
            projection = mp
            mp.registerCallback(object : MediaProjection.Callback() {
                override fun onStop() {
                    stopCapture()
                    stopSelf()
                }
            }, mainHandler)

            val thread = HandlerThread("mat-tv-screen-ocr").also { it.start() }
            ocrThread = thread
            ocrHandler = Handler(thread.looper)

            recognizer = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
            languageIdentifier = LanguageIdentification.getClient()

            createVirtualDisplay(mp)
            capturing = true
            ocrHandler?.post(captureLoop)
        } catch (t: Throwable) {
            invokeOnMain("captureError", t.message ?: "Gagal memulai capture layar.")
            stopCapture()
            stopSelf()
        }
    }

    @Suppress("DEPRECATION")
    private fun displaySize(): Pair<Int, Int> {
        // Konteks Service tidak terikat ke satu window, jadi WindowManager
        // currentWindowMetrics tidak bisa dipakai; ambil ukuran dari display
        // default lewat DisplayManager.
        val displayManager = getSystemService(DISPLAY_SERVICE) as DisplayManager
        val display = displayManager.getDisplay(android.view.Display.DEFAULT_DISPLAY)
        val metrics = DisplayMetrics()
        if (display != null) {
            display.getRealMetrics(metrics)
        } else {
            metrics.setTo(resources.displayMetrics)
        }
        return metrics.widthPixels to metrics.heightPixels
    }

    private fun createVirtualDisplay(mp: MediaProjection) {
        val (realWidth, realHeight) = displaySize()
        val longest = maxOf(realWidth, realHeight)
        val scale = if (longest > MAX_CAPTURE_EDGE) MAX_CAPTURE_EDGE.toFloat() / longest else 1f
        val width = ((realWidth * scale).toInt() / 2) * 2
        val height = ((realHeight * scale).toInt() / 2) * 2
        frameWidth = width
        frameHeight = height

        val density = resources.displayMetrics.densityDpi
        val dpi = (density * scale).toInt().coerceAtLeast(80)

        imageReader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 3)
        virtualDisplay = mp.createVirtualDisplay(
            "mat-tv-screen-ocr",
            width,
            height,
            dpi,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
            imageReader?.surface,
            null,
            ocrHandler
        )
    }

    private fun captureFrame() {
        if (ocrBusy) return
        val reader = imageReader ?: return
        val image = reader.acquireLatestImage() ?: return
        val bitmap: Bitmap?
        try {
            bitmap = imageToBitmap(image)
        } finally {
            image.close()
        }
        if (bitmap == null || bitmap.width == 0 || bitmap.height == 0) return

        // Buang area status bar (atas) dan area overlay subtitle aplikasi
        // sendiri (bawah) supaya OCR tidak membaca teks hasil terjemahan kita
        // sendiri — kalau tidak, terjemahan bisa berputar-putar.
        val top = (bitmap.height * TOP_INSET).toInt()
        val bottomExclusive =
            (bitmap.height * (1f - BOTTOM_INSET)).toInt().coerceAtMost(bitmap.height)
        if (bottomExclusive - top < 40) return
        val region = Rect(0, top, bitmap.width, bottomExclusive)
        val cropped = Bitmap.createBitmap(
            bitmap,
            region.left,
            region.top,
            region.width(),
            region.height()
        )
        if (cropped !== bitmap) bitmap.recycle()

        val handler = ocrHandler
        val client = recognizer
        if (handler == null || client == null) {
            cropped.recycle()
            ocrBusy = false
            return
        }

        val cropWidth = cropped.width
        val cropHeight = cropped.height
        val input = InputImage.fromBitmap(cropped, 0)
        val executor = Executor { command -> handler.post(command) }
        ocrBusy = true
        client.process(input)
            .addOnSuccessListener(executor) { result ->
                try {
                    handleRecognizedText(result, cropWidth, cropHeight)
                } catch (_: Throwable) {
                } finally {
                    cropped.recycle()
                    ocrBusy = false
                }
            }
            .addOnFailureListener(executor) { _ ->
                cropped.recycle()
                ocrBusy = false
            }
    }

    private fun imageToBitmap(image: Image): Bitmap? {
        val plane = image.planes.firstOrNull() ?: return null
        val buffer = plane.buffer
        val pixelStride = plane.pixelStride
        val rowStride = plane.rowStride
        val rowPadding = rowStride - pixelStride * image.width

        val paddedWidth = image.width + rowPadding / pixelStride
        var bitmap = Bitmap.createBitmap(paddedWidth, image.height, Bitmap.Config.ARGB_8888)
        buffer.rewind()
        bitmap.copyPixelsFromBuffer(buffer)

        if (paddedWidth != image.width) {
            val cropped = Bitmap.createBitmap(bitmap, 0, 0, image.width, image.height)
            if (cropped !== bitmap) bitmap.recycle()
            bitmap = cropped
        }
        return bitmap
    }

    private fun handleRecognizedText(result: Text, width: Int, height: Int) {
        val candidate = pickCaptionCandidate(result, width, height) ?: return
        val normalized = normalize(candidate)
        if (normalized.length < 3) return
        if (normalized == lastNormalizedText) return
        val now = System.currentTimeMillis()
        if (now - lastEmitAt < MIN_EMIT_GAP_MS &&
            similarity(normalized, lastNormalizedText) > 0.85
        ) {
            return
        }
        lastNormalizedText = normalized
        lastEmitAt = now

        val identifier = languageIdentifier
        val handler = ocrHandler
        if (identifier == null || handler == null) {
            invokeOnMain("screenText", mapOf("text" to candidate, "language" to null))
            return
        }
        val executor = Executor { command -> handler.post(command) }
        identifier.identifyLanguage(candidate)
            .addOnSuccessListener(executor) { code ->
                val language = if (code.isNullOrBlank() || code == "und") null else code
                invokeOnMain("screenText", mapOf("text" to candidate, "language" to language))
            }
            .addOnFailureListener(executor) {
                invokeOnMain("screenText", mapOf("text" to candidate, "language" to null))
            }
    }

    /**
     * Memilih blok teks yang paling mirip subtitle: banyak kata, berada di
     * tengah layar, dan bukan elemen UI (jam, nama aplikasi, tombol).
     */
    private fun pickCaptionCandidate(result: Text, width: Int, height: Int): String? {
        var bestScore = 0f
        var bestText: String? = null

        for (block in result.textBlocks) {
            val lines = block.lines.mapNotNull { line ->
                val text = line.text.trim()
                if (text.isEmpty()) return@mapNotNull null
                text to line.boundingBox
            }
            if (lines.isEmpty()) continue

            val text = lines.joinToString(" ") { it.first }
            val letters = text.count { it.isLetter() }
            if (letters < 4) continue
            if (text.length > MAX_CAPTION_LENGTH) continue
            if (looksLikeUiChrome(text)) continue

            val box = block.boundingBox ?: continue
            val safeWidth = if (width > 0) width.toFloat() else frameWidth.toFloat().coerceAtLeast(1f)
            val safeHeight = if (height > 0) height.toFloat() else frameHeight.toFloat().coerceAtLeast(1f)
            val centerX = box.exactCenterX() / safeWidth
            val centerY = box.exactCenterY() / safeHeight
            val centered = (1f - (kotlin.math.abs(centerX - 0.5f) * 2f)).coerceIn(0f, 1f)
            val wordCount = text.split(Regex("\\s+")).count { it.isNotBlank() }
            // Subtitle biasanya di bagian bawah-tengah frame video.
            val lowerBias = if (centerY > 0.45f) 1f else 0.4f
            val sentenceBonus =
                if (text.any { it == '.' || it == '?' || it == '!' }) 1.5f else 0.0f

            val score = (wordCount.coerceAtMost(12) * 1.0f) +
                (centered * 4f) +
                (lowerBias * 2f) +
                sentenceBonus +
                (lines.size * 0.5f)

            if (score > bestScore) {
                bestScore = score
                bestText = text.replace(Regex("\\s+"), " ").trim()
            }
        }
        return bestText
    }

    private fun looksLikeUiChrome(text: String): Boolean {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return true
        // Jam / tanggal / persentase / sinyal.
        if (Regex("^[0-9:./%\\s-]+$").matches(trimmed)) return true
        if (Regex("^\\d{1,2}[:.]\\d{2}").containsMatchIn(trimmed)) return true
        // Nama aplikasi & label tombol pemutar.
        val lower = trimmed.lowercase()
        if (lower == "tv viewer" || lower == "mat tv" || lower == "mattv") return true
        if (lower.startsWith("http")) return true
        return false
    }

    private fun normalize(text: String): String =
        text.lowercase().replace(Regex("[^\\p{L}\\p{N} ]"), " ").replace(Regex("\\s+"), " ").trim()

    private fun similarity(a: String, b: String): Double {
        if (a.isEmpty() || b.isEmpty()) return 0.0
        val setA = a.split(' ').filter { it.isNotEmpty() }.toSet()
        val setB = b.split(' ').filter { it.isNotEmpty() }.toSet()
        if (setA.isEmpty() || setB.isEmpty()) return 0.0
        val inter = setA.intersect(setB).size.toDouble()
        val union = setA.union(setB).size.toDouble()
        return if (union == 0.0) 0.0 else inter / union
    }

    private fun stopCapture() {
        capturing = false
        ocrHandler?.removeCallbacksAndMessages(null)
        try {
            virtualDisplay?.release()
        } catch (_: Throwable) {
        }
        virtualDisplay = null
        try {
            imageReader?.close()
        } catch (_: Throwable) {
        }
        imageReader = null
        try {
            recognizer?.close()
        } catch (_: Throwable) {
        }
        recognizer = null
        try {
            languageIdentifier?.close()
        } catch (_: Throwable) {
        }
        languageIdentifier = null
        try {
            projection?.stop()
        } catch (_: Throwable) {
        }
        projection = null
        ocrThread?.quitSafely()
        ocrThread = null
        ocrHandler = null
    }

    override fun onDestroy() {
        stopCapture()
        super.onDestroy()
    }

    companion object {
        const val ACTION_START = "id.maden.mattv.action.START_SCREEN_TEXT_CAPTURE"
        const val ACTION_STOP = "id.maden.mattv.action.STOP_SCREEN_TEXT_CAPTURE"
        const val EXTRA_RESULT_CODE = "extra_result_code"
        const val EXTRA_DATA = "extra_data"
        const val NOTIFICATION_CHANNEL_ID = "mattv_screen_text"
        const val NOTIFICATION_ID = 4217

        @JvmField
        var methodChannel: MethodChannel? = null

        private const val MAX_CAPTURE_EDGE = 1280
        private const val FRAME_INTERVAL_MS = 1200L
        private const val MIN_EMIT_GAP_MS = 900L
        private const val TOP_INSET = 0.05f
        private const val BOTTOM_INSET = 0.10f
        private const val MAX_CAPTION_LENGTH = 320
    }
}
