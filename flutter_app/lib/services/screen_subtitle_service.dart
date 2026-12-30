import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

import 'translation_language_mapper.dart';

/// Dilempar saat model terjemahan ML Kit tidak bisa disiapkan/diunduh, supaya
/// pemutar bisa menampilkan pesan yang bisa dibaca pengguna, bukan crash.
class SubtitleModelException implements Exception {
  final String message;
  SubtitleModelException(this.message);

  @override
  String toString() => message;
}

/// Status pipeline subtitle layar.
enum ScreenSubtitleStatus {
  idle,
  preparingModels,
  requestingPermission,
  readingScreen,
  translating,
  error,
}

/// Membaca teks yang tampil di layar lewat MediaProjection + OCR (ML Kit) di
/// sisi Android, lalu menerjemahkan teks itu ke Bahasa Indonesia dengan ML Kit
/// Translation on-device.
///
/// Tidak ada audio yang direkam dan tidak ada mikrofon yang dipakai: sumber
/// teks sepenuhnya berasal dari tampilan layar (mis. subtitle/teks terjemahan
/// yang sudah menempel di siaran).
class ScreenSubtitleService extends ChangeNotifier {
  static const MethodChannel _channel = MethodChannel('mattv/screen_text');

  final OnDeviceTranslatorModelManager _modelManager =
      OnDeviceTranslatorModelManager();
  OnDeviceTranslator? _translator;
  String? _translatorSourceCode;

  Timer? _resetTimer;
  bool _active = false;
  bool _mlReady = false;
  bool _translatorReady = false;
  bool _translationPending = false;
  int _requestGeneration = 0;

  String? _lastSourceNormalized;
  String? _lastTranslateError;
  String? _detectedLanguageCode;
  String? _lockedLanguageCode;
  final Map<String, int> _languageVotes = {};
  bool _sourceUnsupported = false;
  DateTime? _captionUpdatedAt;

  ScreenSubtitleStatus _status = ScreenSubtitleStatus.idle;
  String _originalText = '';
  String _translatedText = '';
  String _statusMessage = '';
  String? _errorText;

  /// Subtitle dibersihkan bila tidak ada teks baru selama durasi ini, supaya
  /// layar tidak terus menampilkan kalimat lama saat adegan berganti.
  static const Duration _captionTtl = Duration(seconds: 9);

  ScreenSubtitleStatus get status => _status;
  bool get isActive => _active;
  bool get mlReady => _mlReady;

  /// BCP-47 kode bahasa sumber hasil deteksi OCR (mis. `en`, `it`).
  String? get detectedLanguageCode => _detectedLanguageCode;

  /// True bila bahasa sumber tidak punya model ML Kit offline, sehingga
  /// subtitle menampilkan teks asli apa adanya.
  bool get sourceUnsupported => _sourceUnsupported;

  /// True bila segmen terakhir belum bisa diterjemahkan (model masih diunduh
  /// atau panggilan terjemahan gagal); [translatedText] sementara berisi teks
  /// asli.
  bool get translationPending => _translationPending;
  bool get translatorReady => _translatorReady;
  String? get lastTranslateError => _lastTranslateError;
  String get originalText => _originalText;
  String get translatedText => _translatedText;
  String get statusMessage => _statusMessage;
  String? get errorText => _errorText;

  bool get isBusy =>
      _status == ScreenSubtitleStatus.preparingModels ||
      _status == ScreenSubtitleStatus.requestingPermission ||
      _status == ScreenSubtitleStatus.translating;

  Future<void> start() async {
    if (_active) return;
    _errorText = null;
    _setStatus(
      ScreenSubtitleStatus.preparingModels,
      'Menyiapkan model terjemahan Bahasa Indonesia...',
    );

    try {
      await _ensureIndonesianModel();

      _channel.setMethodCallHandler(_onNativeCall);
      _setStatus(
        ScreenSubtitleStatus.requestingPermission,
        'Meminta izin merekam layar...',
      );
      final started = await _channel.invokeMethod<bool>('start') ?? false;
      if (!started) {
        _setStatus(
          ScreenSubtitleStatus.error,
          'Izin merekam layar tidak diberikan.',
        );
        return;
      }

      _active = true;
      _lastSourceNormalized = null;
      _detectedLanguageCode = null;
      _lockedLanguageCode = null;
      _languageVotes.clear();
      _sourceUnsupported = false;
      _translationPending = false;
      _captionUpdatedAt = null;
      _resetTimer?.cancel();
      _resetTimer = Timer.periodic(const Duration(seconds: 1), (_) => _expireCaption());
      _setStatus(
        ScreenSubtitleStatus.readingScreen,
        'Membaca teks di layar...',
      );
      notifyListeners();
    } catch (e) {
      _active = false;
      _errorText = _friendlyError(e);
      _setStatus(ScreenSubtitleStatus.error, 'Gagal memulai subtitle layar.');
    }
  }

  Future<void> stop() async {
    _resetTimer?.cancel();
    _resetTimer = null;
    _requestGeneration++;
    _active = false;
    _lastSourceNormalized = null;
    _detectedLanguageCode = null;
    _lockedLanguageCode = null;
    _languageVotes.clear();
    _sourceUnsupported = false;
    _translationPending = false;
    _translatorReady = false;
    _lastTranslateError = null;
    _captionUpdatedAt = null;
    _originalText = '';
    _translatedText = '';
    try {
      await _channel.invokeMethod<bool>('stop');
    } catch (_) {
      // Layanan native mungkin sudah berhenti; state Dart tetap dibersihkan.
    }
    _setStatus(ScreenSubtitleStatus.idle, '');
    notifyListeners();
  }

  @override
  void dispose() {
    try {
      _resetTimer?.cancel();
      _channel.setMethodCallHandler(null);
    } catch (_) {}
    try {
      _translator?.close();
    } catch (_) {}
    _translator = null;
    super.dispose();
  }

  String _friendlyError(Object e) {
    final raw = e.toString();
    if (raw.contains('PROJECTION_DENIED')) {
      return 'Izin merekam layar ditolak. Subtitle layar butuh izin tersebut; '
          'ketuk tombol subtitle lalu pilih "Mulai sekarang".';
    }
    if (raw.contains('Failed host lookup') ||
        raw.contains('SocketException') ||
        raw.contains('modelDownloadFailed') ||
        raw.contains('Unduhan model gagal')) {
      return 'Model terjemahan belum selesai diunduh karena koneksi terputus. '
          'Sambungkan internet stabil lalu ketuk tombol subtitle lagi.';
    }
    return raw;
  }

  Future<void> _ensureIndonesianModel() async {
    bool downloaded = false;
    try {
      downloaded = await _modelManager
          .isModelDownloaded(TranslateLanguage.indonesian.bcpCode);
      if (!downloaded) {
        downloaded = await _modelManager
            .downloadModel(
              TranslateLanguage.indonesian.bcpCode,
              isWifiRequired: false,
            )
            .timeout(const Duration(seconds: 120), onTimeout: () => false);
      }
    } catch (_) {
      downloaded = false;
    }

    if (!downloaded) {
      throw SubtitleModelException(
        'Model Bahasa Indonesia (ML Kit) tidak siap. Periksa koneksi internet '
        'dan layanan Google Play di perangkat.',
      );
    }
    _mlReady = true;
  }

  Future<OnDeviceTranslator?> _ensureTranslatorFor(String bcpCode) async {
    if (bcpCode == TranslateLanguage.indonesian.bcpCode) return null;

    final source = BCP47Code.fromRawValue(bcpCode);
    if (source == null) return null;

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
      case 'screenText':
        final args = call.arguments;
        if (args is Map) {
          final text = (args['text'] as String?)?.trim() ?? '';
          final language = (args['language'] as String?)?.trim();
          await _handleScreenText(text, language);
        }
        break;
      case 'captureError':
        _errorText = call.arguments?.toString() ?? 'Gagal membaca layar.';
        _setStatus(ScreenSubtitleStatus.error, 'Pembaca layar gagal.');
        break;
    }
  }

  Future<void> _handleScreenText(String text, String? language) async {
    if (!_active) return;
    final source = _cleanText(text);
    if (source.isEmpty) return;

    final normalized = _normalize(source);
    if (normalized == _lastSourceNormalized) return;
    // Penjaga umpan balik: jangan menerjemahkan teks yang persis sama dengan
    // subtitle yang sedang kita tampilkan.
    if (_translatedText.isNotEmpty &&
        _similarity(normalized, _normalize(_translatedText)) > 0.8) {
      return;
    }
    _lastSourceNormalized = normalized;
    _originalText = source;

    final detectedBcp = language == null
        ? null
        : TranslationLanguageMapper.normalize(language);
    if (detectedBcp != null) {
      _detectedLanguageCode = detectedBcp;
      _languageVotes[detectedBcp] = (_languageVotes[detectedBcp] ?? 0) + 1;
      _lockedLanguageCode ??= _majorityLanguage();
    }
    final bcp = _lockedLanguageCode ?? detectedBcp;

    if (bcp == null) {
      _sourceUnsupported = true;
      _translationPending = false;
      _translatorReady = false;
      _showCaption(source);
      _setStatus(
        ScreenSubtitleStatus.readingScreen,
        'Membaca teks di layar...',
      );
      return;
    }

    if (bcp == 'id') {
      _sourceUnsupported = false;
      _translationPending = false;
      _translatorReady = true;
      _showCaption(source);
      _setStatus(
        ScreenSubtitleStatus.readingScreen,
        'Membaca teks di layar...',
      );
      return;
    }

    final generation = ++_requestGeneration;
    _sourceUnsupported = false;
    _translationPending = false;
    _lastTranslateError = null;
    _setStatus(
      ScreenSubtitleStatus.translating,
      'Menerjemahkan ke Bahasa Indonesia...',
    );

    final translator = await _ensureTranslatorFor(bcp);
    if (generation != _requestGeneration) return;
    if (translator == null) {
      _sourceUnsupported = true;
      _showCaption(source);
      _setStatus(
        ScreenSubtitleStatus.readingScreen,
        'Membaca teks di layar...',
      );
      return;
    }

    try {
      final translated = _cleanText(await translator.translateText(source));
      if (generation != _requestGeneration) return;
      if (translated.isEmpty) {
        _translationPending = true;
        _showCaption(source);
      } else {
        _translatorReady = true;
        _translationPending = false;
        _showCaption(translated);
      }
    } catch (e) {
      // Model sumber belum siap / unduhan gagal: tampilkan teks asli, jangan
      // matikan pipeline dengan banner error merah.
      _translationPending = true;
      _translatorReady = false;
      _lastTranslateError = e.toString();
      _showCaption(source);
    }
    _setStatus(
      ScreenSubtitleStatus.readingScreen,
      'Membaca teks di layar...',
    );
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
    if (bestCount >= 2 && bestCount * 2 >= total) return bestCode;
    return null;
  }

  void _expireCaption() {
    if (!_active) return;
    final updatedAt = _captionUpdatedAt;
    if (updatedAt != null &&
        DateTime.now().difference(updatedAt) > _captionTtl &&
        _translatedText.isNotEmpty) {
      _translatedText = '';
      _lastSourceNormalized = null;
      notifyListeners();
    }
  }

  void _showCaption(String text) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    _translatedText = clean;
    _captionUpdatedAt = DateTime.now();
    notifyListeners();
  }

  String _cleanText(String raw) {
    var text = raw
        .replaceAll(RegExp(r'[\r\n]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    text = text
        .replaceAll(RegExp(r'\[[^\[\]\n]{0,120}\]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (text.length > 400) text = text.substring(0, 400).trim();
    return text;
  }

  String _normalize(String text) => text
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N} ]', unicode: true), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  double _similarity(String a, String b) {
    final setA = a.split(' ').where((w) => w.isNotEmpty).toSet();
    final setB = b.split(' ').where((w) => w.isNotEmpty).toSet();
    if (setA.isEmpty || setB.isEmpty) return 0;
    final inter = setA.intersection(setB).length.toDouble();
    final union = setA.union(setB).length.toDouble();
    return union == 0 ? 0 : inter / union;
  }

  void _setStatus(ScreenSubtitleStatus status, String message) {
    _status = status;
    _statusMessage = message;
    notifyListeners();
  }
}
