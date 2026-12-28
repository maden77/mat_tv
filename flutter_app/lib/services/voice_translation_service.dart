import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_whisper/flutter_whisper.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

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
/// and translates the English Whisper output into Bahasa Indonesia on-device.
///
/// The first run downloads:
/// * Whisper `small` multilingual model (~461 MB);
/// * ML Kit English + Indonesian translation models.
/// All inference runs locally after those models are available.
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
  int _silentTicks = 0;
  bool _autoFellBack = false;

  VoiceTranslationStatus _status = VoiceTranslationStatus.idle;
  String _originalText = '';
  String _translatedText = '';
  String _statusMessage = '';
  String? _errorText;

  static const int _sampleRate = 16000;
  static const int _bytesPerSecond = _sampleRate * 2; // 16-bit PCM mono
  static const Duration _segmentDuration = Duration(seconds: 3);

  VoiceTranslationStatus get status => _status;
  bool get isActive => _active;
  bool get useMic => _useMic;
  int get pcmBytes => _pcmBytes;
  bool get mlReady => _mlReady;
  bool get whisperReady => _whisper.isInitialized;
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
    _setStatus(VoiceTranslationStatus.preparingModels, 'Menyiapkan model terjemahan...');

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
      _setStatus(VoiceTranslationStatus.listening, 'Mendengarkan audio siaran...');
      _flushTimer = Timer.periodic(_segmentDuration, (_) {
        _flushSegment();
        _watchSilence();
      });
      notifyListeners();
    } catch (e) {
      _active = false;
      _errorText = e.toString();
      _setStatus(VoiceTranslationStatus.error, 'Gagal memulai terjemahan suara.');
    }
  }

  Future<void> stop() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    _processingAudio = false;
    _pcmBuffer.clear();
    _pcmBytes = 0;
    _silentTicks = 0;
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
  /// Models already downloaded are kept; only the audio source restarts.
  Future<void> setUseMic(bool value) async {
    if (_useMic == value) return;
    await stop();
    await start(useMic: value);
  }

  /// Most ROMs block internal playback capture of this app; after ~9 seconds
  /// of zero PCM in internal mode, switch once to the microphone fallback so
  /// subtitles can still be produced.
  void _watchSilence() {
    if (!_active || _useMic || _autoFellBack) return;
    if (_pcmBytes == 0) {
      _silentTicks++;
      if (_silentTicks >= 3) {
        _autoFellBack = true;
        notifyListeners();
        unawaited(setUseMic(true));
      }
    } else {
      _silentTicks = 0;
    }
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
    _setStatus(VoiceTranslationStatus.preparingModels, 'Mengunduh model bahasa Inggris–Indonesia...');
    bool enDownloaded = false;
    bool idDownloaded = false;
    try {
      enDownloaded = await _modelManager
          .downloadModel(TranslateLanguage.english.bcpCode, isWifiRequired: false)
          .timeout(const Duration(seconds: 45), onTimeout: () => false);
      idDownloaded = await _modelManager
          .downloadModel(TranslateLanguage.indonesian.bcpCode, isWifiRequired: false)
          .timeout(const Duration(seconds: 45), onTimeout: () => false);
    } catch (_) {
      enDownloaded = false;
      idDownloaded = false;
    }
    if (!enDownloaded || !idDownloaded) {
      throw VoiceModelDownloadException(
        'Model terjemahan ML Kit tidak siap (en=$enDownloaded, id=$idDownloaded). '
        'Periksa koneksi internet dan layanan Google Play perangkat.',
      );
    }
    try {
      _translator?.close();
    } catch (_) {}
    _translator = OnDeviceTranslator(
      sourceLanguage: TranslateLanguage.english,
      targetLanguage: TranslateLanguage.indonesian,
    );
    _mlReady = true;

    if (!_whisper.isInitialized) {
      _setStatus(VoiceTranslationStatus.preparingModels, 'Mengunduh model Whisper (~461 MB sekali saja)...');
      await _whisper.initialize(
        model: WhisperModel.small,
        options: const WhisperOptions(
          language: '',
          translate: true,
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
    // Flush roughly one second of audio (32 000 bytes @16 kHz/16-bit mono);
    // Whisper VAD/suppressBlank filters silent segments, so waiting for a
    // full 3-second buffer left subtitles delayed or invisible on quiet streams.
    if (_pcmBuffer.length < _bytesPerSecond) return;

    _processingAudio = true;
    final Uint8List audio = Uint8List.fromList(_pcmBuffer);
    _pcmBuffer.clear();

    try {
      _setStatus(VoiceTranslationStatus.transcribing, 'Mengubah suara menjadi teks...');
      final result = await _whisper.transcribeBytes(
        audio,
        isRawPcm: true,
        options: const WhisperOptions(
          language: '',
          translate: true,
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

      _originalText = source;
      _setStatus(VoiceTranslationStatus.translating, 'Menerjemahkan ke Bahasa Indonesia...');
      final translated = await _translator?.translateText(source) ?? '';
      _translatedText = translated.trim();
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
