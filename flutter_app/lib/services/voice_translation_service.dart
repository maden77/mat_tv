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
  Timer? _captionTimer;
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
  String? _lockedLanguageCode;
  final Map<String, int> _languageVotes = {};
  DateTime? _captionUpdatedAt;
  bool _sourceUnsupported = false;
  int _silentTicks = 0;
  bool _autoFellBack = false;

  VoiceTranslationStatus _status = VoiceTranslationStatus.idle;
  String _originalText = '';
  String _translatedText = '';
  String _statusMessage = '';
  String? _errorText;

  // Capture internal AudioRecord jalan di 48 kHz mono 16-bit (laju paling
  // didukung di perangkat); native Whisper meresampling ke 16 kHz. Buffer
  // sengaja dibatasi agar HP tidak tertinggi menumpuk audio saat prosesor
  // Whisper masih sibuk; yang lama dibuang dan yang terbaru yang diproses.
  static const int _sampleRate = 48000;
  static const int _bytesPerSecond = _sampleRate * 2; // 16-bit PCM mono
  static const int _maxBufferBytes = _bytesPerSecond * 4;
  static const int _processBytes = _bytesPerSecond * 2;
  static const Duration _segmentDuration = Duration(milliseconds: 1800);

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
      _lockedLanguageCode = null;
      _languageVotes.clear();
      _sourceUnsupported = false;
      _captionUpdatedAt = null;
      _captionTimer?.cancel();
      _captionTimer = Timer.periodic(const Duration(seconds: 1), (_) => _expireCaption());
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
    _captionTimer?.cancel();
    _captionTimer = null;
    _processingAudio = false;
    _pcmBuffer.clear();
    _pcmBytes = 0;
    _silentTicks = 0;
    _detectedLanguageCode = null;
    _lockedLanguageCode = null;
    _languageVotes.clear();
    _sourceUnsupported = false;
    _translationPending = false;
    _translatorReady = false;
    _lastTranslateError = null;
    _captionUpdatedAt = null;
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

  void _appendPcm(Uint8List bytes) {
    _pcmBuffer.addAll(bytes);
    // Buang audio lama bila pemrosesan Whisper ketinggalan; caption harus selalu
    // mengikuti suara terbaru, bukan antrean transkripsi yang lambat.
    if (_pcmBuffer.length > _maxBufferBytes) {
      _pcmBuffer.removeRange(0, _pcmBuffer.length - _maxBufferBytes);
    }
    _pcmBytes = _pcmBuffer.length;
  }

  /// Subtitle gaya bioskop: hilangkan teks lama bila tidak ada dialog baru
  /// selama beberapa detik, agar layar tidak dipenuhi riwayat terjemahan.
  void _expireCaption() {
    if (!_active || _processingAudio) return;
    final updatedAt = _captionUpdatedAt;
    if (updatedAt != null &&
        DateTime.now().difference(updatedAt).inSeconds >= 4 &&
        _translatedText.isNotEmpty) {
      _translatedText = '';
      notifyListeners();
    }
  }

  void _showCaption(String text) {
    final clean = text.trim();
    _translatedText = clean;
    if (clean.isNotEmpty) _captionUpdatedAt = DateTime.now();
  }

  String? _majorityLanguage() {
    if (_languageVotes.isEmpty) return null;
    String bestCode = _languageVotes.keys.first;
    var bestCount = _languageVotes[bestCode] ?? 0;
    var total = 0;
    for (final entry in _languageVotes.entries) {
      total += entry.value;
      if (entry.value > bestCount) {
        bestCode = entry.key;
        bestCount = entry.value;
      }
    }
    if (bestCount >= 3 && bestCount * 2 >= total) return bestCode;
    return null;
  }

  /// Bersihkan tag narasi `[Music]`, `[suara]`, baris ganda, dan spasi/baris
  /// berlebih. Whisper base kadang menambahkan label suara atau mengulang
  /// frasa pendek saat audio siaran sedikit bising.
  String _cleanCaptionText(String raw) {
    var text = raw
        .replaceAll(RegExp(r'[\r\n]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    text = text
        .replaceAll(RegExp(r'\[[^\[\]\n]{0,120}\]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    final sentences = text
        .split(RegExp(r'[.!?]+\s+'))
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList();
    final seen = <String>{};
    final kept = <String>[];
    for (final sentence in sentences) {
      final key = sentence.toLowerCase().replaceAll(RegExp(r'[^a-z0-9 ]'), '');
      if (key.isEmpty || seen.add(key)) kept.add(sentence);
    }
    if (kept.isEmpty) return text;
    final cleaned = kept.join(' ');
    return cleaned.length > 420 ? cleaned.substring(0, 420).trim() : cleaned;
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
          _appendPcm(bytes);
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
    if (_pcmBuffer.length < (_bytesPerSecond * 3 ~/ 4)) return;

    _processingAudio = true;
    final takeCount = _pcmBuffer.length <= _processBytes
        ? _pcmBuffer.length
        : _pcmBuffer.length - _processBytes;
    final audio = Uint8List.fromList(_pcmBuffer.sublist(takeCount));
    if (audio.length < 32000) {
      // Kurang dari sekitar 0,3 detik PCM: tunda dulu sampai antrean cukup,
      // jangan kirim chunk kosong/terlalu pendek ke plugin native.
      _processingAudio = false;
      return;
    }
    _pcmBuffer.clear();
    _pcmBytes = 0;

    try {
      _setStatus(VoiceTranslationStatus.transcribing, 'Mengubah suara menjadi teks...');
      // PCM16 mono dari capture 48 kHz dikirim langsung ke Whisper; tidak
      // dibungkus WAV sementara dan tidak lewat decoder file (sumber
      // kegagalan TRANSCRIPTION_FAILED).
      final result = await _whisper.transcribePcm(
        audio,
        sampleRate: _sampleRate,
        options: WhisperOptions(
          language: _lockedLanguageCode ?? '',
          translate: false,
          vad: true,
          maxSegmentLength: 8.0,
          suppressBlank: true,
        ),
      );

      final segments = result.segments
          .where((segment) => segment.text.trim().isNotEmpty)
          .toList();
      final rawSource = segments.length >= 2
          ? segments.sublist(segments.length - 2).map((e) => e.text.trim()).join(' ')
          : segments.isEmpty
              ? result.text.trim()
              : segments.last.text.trim();
      final source = _cleanCaptionText(rawSource);
      if (source.isEmpty) {
        _setStatus(VoiceTranslationStatus.listening, 'Mendengarkan audio siaran...');
        return;
      }

      final detected = result.language.trim();
      _detectedLanguageCode = detected;
      _originalText = source;

      final detectedBcp = TranslationLanguageMapper.normalize(detected);
      if (detectedBcp != null) {
        _languageVotes[detectedBcp] = (_languageVotes[detectedBcp] ?? 0) + 1;
        _lockedLanguageCode ??= _majorityLanguage();
      }
      final bcp = _lockedLanguageCode ?? detectedBcp;

      if (bcp == null) {
        // Tidak ada model ML Kit offline untuk bahasa ini: tampilkan teks
        // transkripsi asli alih-alih menggagalkan seluruh pipeline.
        _sourceUnsupported = true;
        _translationPending = false;
        _translatorReady = false;
        _showCaption(source);
        _setStatus(VoiceTranslationStatus.listening, 'Mendengarkan audio siaran...');
        return;
      }

      if (bcp == 'id') {
        // Sudah Bahasa Indonesia; tidak perlu tahap terjemahan.
        _sourceUnsupported = false;
        _translationPending = false;
        _translatorReady = true;
        _showCaption(source);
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
        _showCaption(source);
      } else {
        try {
          final translated = _cleanCaptionText(await translator.translateText(source));
          if (translated.isEmpty) {
            _translationPending = true;
            _showCaption(source);
          } else {
            _translatorReady = true;
            _translationPending = false;
            _showCaption(translated);
          }
        } catch (e) {
          // Model sumber belum siap / unduhan gagal: jangan tampilkan error
          // merah yang mematikan seluruh pipeline; segmen berikutnya mencoba
          // lagi setelah ML Kit menyelesaikan unduhan di latar belakang.
          _translationPending = true;
          _translatorReady = false;
          _lastTranslateError = e.toString();
          _showCaption(source);
        }
      }
      _setStatus(VoiceTranslationStatus.listening, 'Mendengarkan audio siaran...');
    } catch (e) {
      if (e is PlatformException && e.code == 'INVALID_ARGS') {
        // Chunk pendek/senyap; jangan memunculkan banner merah saat siaran
        // belum menghasilkan audio internal yang cukup.
        _setStatus(VoiceTranslationStatus.listening, 'Mendengarkan audio siaran...');
      } else {
        _errorText = e.toString();
        _setStatus(VoiceTranslationStatus.error, 'Gagal memproses segmen audio.');
      }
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
