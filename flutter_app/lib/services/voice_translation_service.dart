import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_whisper/flutter_whisper.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

import 'translation_language_mapper.dart';

/// Thrown when ML Kit language models cannot be downloaded/ready, so the
/// pipeline reports a user-visible error instead of crashing the player.
class VoiceModelDownloadException implements Exception {
  final String message;
  VoiceModelDownloadException(this.message);

  @override
  String toString() => message;
}

/// Lifecycle/status for the optional internal-audio translation pipeline.
enum VoiceTranslationStatus {
  idle,
  preparingModels,
  startingCapture,
  listening,
  transcribing,
  translating,
  error,
}

/// Captures the player's internal PCM stream, transcribes it with Whisper,
/// detects the spoken language on-device, and translates supported source
/// languages (English, Arabic, Hebrew, Russian, Mandarin, …) into Bahasa
/// Indonesia with ML Kit on-device translation.
class VoiceTranslationService extends ChangeNotifier {
  static const MethodChannel _channel = MethodChannel('mattv/translation_capture');

  final Whisper _whisper = Whisper();
  final OnDeviceTranslatorModelManager _modelManager = OnDeviceTranslatorModelManager();
  OnDeviceTranslator? _translator;

  Timer? _flushTimer;
  final List<int> _pcmBuffer = [];
  bool _processingAudio = false;
  bool _active = false;
  bool _useMic = false;
  int _pcmBytes = 0;
  bool _mlReady = false;
  bool _translatorReady = false;
  bool _translationPending = false;
  String? _lastTranslateError;
  String? _translatorSourceCode;
  String? _detectedLanguageCode;
  bool _sourceUnsupported = false;
  int _silentTicks = 0;
  bool _autoFellBack = false;

  VoiceTranslationStatus _status = VoiceTranslationStatus.idle;
  String _originalText = '';
  String _translatedText = '';
  String _statusMessage = '';
  String? _errorText;

  // Capture internal AudioRecord jalan di 48 kHz mono 16-bit (laju paling
  // didukung di perangkat); native Whisper meresampling ke 16 kHz.
  static const int _sampleRate = 48000;
  static const int _bytesPerSecond = _sampleRate * 2; // 16-bit PCM mono
  static const Duration _segmentDuration = Duration(seconds: 3);

  VoiceTranslationStatus get status => _status;
  bool get isActive => _active;
  bool get useMic => _useMic;
  int get pcmBytes => _pcmBytes;
  bool get mlReady => _mlReady;

  /// BCP-47 code of the language detected by Whisper on the latest segment.
  String? get detectedLanguageCode => _detectedLanguageCode;

  /// True when the latest segment's language has no offline ML Kit model, so
  /// the subtitle shows the original transcript instead of a translation.
  bool get sourceUnsupported => _sourceUnsupported;

  bool get whisperReady => _whisper.isInitialized;

  /// True only when the current source language model is present and the last
  /// segment was translated rather than shown as the raw transcript.
  bool get translatorReady => _translatorReady;

  /// True when the latest segment could not be translated yet (model still
  /// downloading or translation call failed); [translatedText] then holds the
  /// original transcript temporarily.
  bool get translationPending => _translationPending;
  String? get lastTranslateError => _lastTranslateError;
  String get originalText => _originalText;
  String get translatedText => _translatedText;
  String get statusMessage => _statusMessage;
  String? get errorText => _errorText;

  bool get isBusy =>
      _status == VoiceTranslationStatus.preparingModels ||
      _status == VoiceTranslationStatus.startingCapture ||
      _status == VoiceTranslationStatus.transcribing ||
      _status == VoiceTranslationStatus.translating;

  Future<void> start({bool useMic = false}) async {
    if (_active) return;
    _useMic = useMic;
    _errorText = null;
    _setStatus(VoiceTranslationStatus.preparingModels, 'Menyiapkan model subtitle...');

    try {
      await _ensureModels();

      _channel.setMethodCallHandler(_onNativeCall);
      _setStatus(VoiceTranslationStatus.startingCapture, 'Meminta izin capture audio...');
      final started =
          await _channel.invokeMethod<bool>('start', {'useMic': _useMic}) ?? false;
      if (!started) {
        _setStatus(VoiceTranslationStatus.error, 'Capture audio tidak dapat dimulai.');
        return;
      }

      _active = true;
      _silentTicks = 0;
      _autoFellBack = false;
      _detectedLanguageCode = null;
      _sourceUnsupported = false;
      _setStatus(VoiceTranslationStatus.listening, 'Mendengarkan audio siaran...');
      _flushTimer = Timer.periodic(_segmentDuration, (_) {
        _flushSegment();
        _watchSilence();
      });
      notifyListeners();
    } catch (e) {
      _active = false;
      final raw = e.toString();
      if (raw.contains('Failed host lookup') ||
          raw.contains('SocketException') ||
          raw.contains('modelDownloadFailed') ||
          raw.contains('Unduhan model gagal')) {
        _errorText =
            'Model subtitle (~141 MB) belum selesai diunduh karena koneksi/DNS '
            'ke server model terputus. Hubungkan WiFi/kuota stabil lalu ulangi '
            'tombol subtitle; unduhan yang sudah ada dilanjutkan otomatis. '
            'Sumber: HuggingFace, GitHub Releases repo ini, lalu mirror.';
      } else {
        _errorText = raw;
      }
      _setStatus(VoiceTranslationStatus.error, 'Gagal memulai subtitle Bahasa Indonesia.');
    }
  }

  Future<void> stop() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    _processingAudio = false;
    _pcmBuffer.clear();
    _pcmBytes = 0;
    _silentTicks = 0;
    _detectedLanguageCode = null;
    _sourceUnsupported = false;
    _translationPending = false;
    _translatorReady = false;
    _lastTranslateError = null;
    _active = false;
    try {
      await _channel.invokeMethod<bool>('stop');
    } catch (_) {
      // Native service may already be stopped; Dart state still needs cleanup.
    }
    _originalText = '';
    _translatedText = '';
    _setStatus(VoiceTranslationStatus.idle, '');
    notifyListeners();
  }

  /// Switch between internal playback capture and the microphone fallback.
  Future<void> setUseMic(bool value) async {
    if (_useMic == value) return;
    await stop();
    await start(useMic: value);
  }

  /// Subtitle-only mode: hanya capture audio internal siaran untuk ditulis
  /// sebagai teks subtitle Bahasa Indonesia. Tidak ada perekam mikrofon dan
  /// tidak ada keluaran suara terjemahan; mode ini sengaja dimatikan.
  void _watchSilence() {
    // intentionally empty — microphone fallback dihapus sesuai permintaan.
  }

  @override
  void dispose() {
    try {
      stop();
      _translator?.close();
    } catch (_) {
      // Best-effort teardown; never let dispose() crash the player route.
    }
    _translator = null;
    try {
      _whisper.dispose();
    } catch (_) {}
    super.dispose();
  }

  Future<void> _ensureModels() async {
    _setStatus(VoiceTranslationStatus.preparingModels, 'Memeriksa model bahasa...');

    // Target (Bahasa Indonesia) wajib ada: setiap segmen diterjemahkan ke ID.
    bool idDownloaded = false;
    try {
      idDownloaded =
          await _modelManager.isModelDownloaded(TranslateLanguage.indonesian.bcpCode);
      if (!idDownloaded) {
        idDownloaded = await _modelManager
            .downloadModel(TranslateLanguage.indonesian.bcpCode, isWifiRequired: false)
            .timeout(const Duration(seconds: 120), onTimeout: () => false);
      }
    } catch (_) {
      idDownloaded = false;
    }

    if (!idDownloaded) {
      throw VoiceModelDownloadException(
        'Model Bahasa Indonesia (ML Kit) tidak siap (id=$idDownloaded). '
        'Periksa koneksi internet dan layanan Google Play perangkat.',
      );
    }

    // Model bahasa sumber (Inggris, Arab, Rusia, dll.) diunduh lazy pada
    // segmen pertama bahasa tersebut terdeteksi (lihat _ensureTranslatorFor),
    // supaya startup tidak menunggu unduhan tambahan sebelum capture jalan.
    _mlReady = true;

    if (!_whisper.isInitialized) {
      // Model `base` multibahasa (~141 MB) dipakai agar transkripsi di CPU HP
      // lebih cepat dibanding `small` (~465 MB); akurasi sedikit lebih rendah
      // tetapi cocok untuk dialog TV yang jelas. Auto-deteksi bahasa
      // (language: '') menggantikan pemaksaan 'en'.
      _setStatus(
          VoiceTranslationStatus.preparingModels, 'Menyiapkan model Whisper multibahasa...');
      await _whisper.initialize(
        model: WhisperModel.base,
        downloadConfig: const WhisperDownloadConfig(
          // Rotasi HuggingFace -> hf-mirror.com saat DNS utama gagal;
          // part file dilanjutkan (resume) tiap percobaan.
          stallTimeout: Duration(seconds: 30),
          maxRetries: 6,
          verifyIntegrity: true,
        ),
        options: const WhisperOptions(
          language: '',
          translate: false,
          vad: true,
          maxSegmentLength: 8.0,
          suppressBlank: true,
        ),
        onProgress: (progress) {
          _statusMessage =
              'Mengunduh Whisper: ${(progress.fraction * 100).clamp(0, 100).toStringAsFixed(0)}%';
          notifyListeners();
        },
      );
    }
  }

  /// Builds (or reuses) the ML Kit translator for [bcpCode] -> Indonesian.
  ///
  /// Returns null when ML Kit has no model for [bcpCode] or the model cannot
  /// be downloaded; callers then keep the original transcript visible instead
  /// of crashing the pipeline.
  Future<OnDeviceTranslator?> _ensureTranslatorFor(String bcpCode) async {
    if (bcpCode == TranslateLanguage.indonesian.bcpCode) return null;

    final source = BCP47Code.fromRawValue(bcpCode);
    if (source == null) return null;

    // Bangun translator untuk bahasa apa pun yang dikenal. ML Kit Android
    // memanggil downloadModelIfNeeded() pada translateText pertama, jadi
    // translator tetap dipakai walaupun pengunduhan via ModelManager belum
    // selesai; segmen berikutnya otomatis diterjemahkan begitu model siap.
    if (_translator == null || _translatorSourceCode != bcpCode) {
      await _rebuildTranslator(bcpCode);
    }

    var ready = await _modelManager
        .isModelDownloaded(source.bcpCode)
        .catchError((_) => false);
    if (!ready) {
      ready = await _modelManager
          .downloadModel(source.bcpCode, isWifiRequired: false)
          .timeout(const Duration(seconds: 180), onTimeout: () => false)
          .catchError((_) => false);
    }
    _translatorReady = ready;
    return _translator;
  }

  Future<void> _rebuildTranslator(String bcpCode) async {
    final source = BCP47Code.fromRawValue(bcpCode);
    if (source == null) return;
    try {
      _translator?.close();
    } catch (_) {}
    _translator = OnDeviceTranslator(
      sourceLanguage: source,
      targetLanguage: TranslateLanguage.indonesian,
    );
    _translatorSourceCode = bcpCode;
  }

  Future<void> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'pcmChunk':
        final bytes = call.arguments;
        if (bytes is Uint8List && bytes.isNotEmpty) {
          _pcmBuffer.addAll(bytes);
          _pcmBytes += bytes.length;
        }
        break;
      case 'captureError':
        _errorText = call.arguments?.toString() ?? 'Gagal capture audio.';
        _setStatus(VoiceTranslationStatus.error, 'Capture audio internal gagal.');
        break;
    }
  }

  Future<void> _flushSegment() async {
    if (_processingAudio || !_active || _pcmBuffer.isEmpty) return;
    if (_pcmBuffer.length < _bytesPerSecond) return;

    _processingAudio = true;
    final Uint8List audio = Uint8List.fromList(_pcmBuffer);
    _pcmBuffer.clear();

    try {
      _setStatus(VoiceTranslationStatus.transcribing, 'Mengubah suara menjadi teks...');
      // PCM16 mono dari capture 48 kHz dikirim langsung ke Whisper; tidak
      // dibungkus WAV sementara dan tidak lewat decoder file (sumber
      // kegagalan TRANSCRIPTION_FAILED).
      final result = await _whisper.transcribePcm(
        audio,
        sampleRate: _sampleRate,
        options: const WhisperOptions(
          language: '',
          translate: false,
          vad: true,
          maxSegmentLength: 8.0,
          suppressBlank: true,
        ),
      );

      final source = result.text.trim();
      if (source.isEmpty) {
        _setStatus(VoiceTranslationStatus.listening, 'Mendengarkan audio siaran...');
        return;
      }

      final detected = result.language.trim();
      _detectedLanguageCode = detected;
      _originalText = source;

      final bcp = TranslationLanguageMapper.normalize(detected);
      if (bcp == null) {
        // Tidak ada model ML Kit offline untuk bahasa ini: tampilkan teks
        // transkripsi asli alih-alih menggagalkan seluruh pipeline.
        _sourceUnsupported = true;
        _translationPending = false;
        _translatorReady = false;
        _translatedText = source;
        _setStatus(VoiceTranslationStatus.listening, 'Mendengarkan audio siaran...');
        return;
      }

      if (bcp == 'id') {
        // Sudah Bahasa Indonesia; tidak perlu tahap terjemahan.
        _sourceUnsupported = false;
        _translationPending = false;
        _translatorReady = true;
        _translatedText = source;
        _setStatus(VoiceTranslationStatus.listening, 'Mendengarkan audio siaran...');
        return;
      }

      _sourceUnsupported = false;
      _translationPending = false;
      _lastTranslateError = null;
      _setStatus(VoiceTranslationStatus.translating, 'Menerjemahkan ke Bahasa Indonesia...');
      final translator = await _ensureTranslatorFor(bcp);
      if (translator == null) {
        // Tidak ada model ML Kit yang dikenal untuk kode ini; tampilkan asli.
        _sourceUnsupported = true;
        _translatedText = source;
      } else {
        try {
          final translated = (await translator.translateText(source)).trim();
          if (translated.isEmpty) {
            _translationPending = true;
            _translatedText = source;
          } else {
            _translatorReady = true;
            _translationPending = false;
            _translatedText = translated;
          }
        } catch (e) {
          // Model sumber belum siap / unduhan gagal: jangan tampilkan error
          // merah yang mematikan seluruh pipeline; segmen berikutnya mencoba
          // lagi setelah ML Kit menyelesaikan unduhan di latar belakang.
          _translationPending = true;
          _translatorReady = false;
          _lastTranslateError = e.toString();
          _translatedText = source;
        }
      }
      _setStatus(VoiceTranslationStatus.listening, 'Mendengarkan audio siaran...');
    } catch (e) {
      _errorText = e.toString();
      _setStatus(VoiceTranslationStatus.error, 'Gagal memproses segmen audio.');
    } finally {
      _processingAudio = false;
      notifyListeners();
    }
  }

  void _setStatus(VoiceTranslationStatus status, String message) {
    _status = status;
    _statusMessage = message;
    notifyListeners();
  }
}
