part of 'package:flutter_whisper/flutter_whisper.dart';

/// Main entry point for Flutter Whisper.
///
/// Usage:
/// ```dart
/// final whisper = Whisper();
/// await whisper.initialize(model: WhisperModel.tiny);
/// final result = await whisper.transcribeFile('recording.wav');
/// print(result.text);
/// ```
class Whisper {
  Whisper._internal();
  static final Whisper _instance = Whisper._internal();
  factory Whisper() => _instance;

  WhisperEngine? _engine;
  WhisperModel? _loadedModel;
  bool _isInitialized = false;
  WhisperDownloader? _downloader;
  String? _downloadDir;

  // Last init params — used by resumeDownload().
  WhisperModel? _lastModel;
  WhisperOptions _lastOptions = const WhisperOptions();
  WhisperDownloadConfig _lastConfig = const WhisperDownloadConfig();
  void Function(WhisperDownloadProgress)? _lastOnProgress;

  /// Whether the engine is initialized and ready.
  bool get isInitialized => _isInitialized;

  /// Currently loaded model (if any).
  WhisperModel? get loadedModel => _loadedModel;

  /// Initialize the Whisper engine with a model.
  ///
  /// [model] - Model to load (default: tiny)
  /// [options] - Transcription options (optional)
  /// [downloadConfig] - Download behavior (resume, retries, mirror, integrity)
  /// [onProgress] - Download progress callback, fires while the model
  ///                downloads on first use.
  ///
  /// Throws [WhisperError] on failure.
  Future<void> initialize({
    WhisperModel model = WhisperModel.tiny,
    WhisperOptions options = const WhisperOptions(),
    WhisperDownloadConfig downloadConfig = const WhisperDownloadConfig(),
    void Function(WhisperDownloadProgress)? onProgress,
    @visibleForTesting http.Client? httpClient,
    @visibleForTesting String? downloadDirectory,
  }) async {
    if (_isInitialized && _loadedModel == model) return;

    _lastModel = model;
    _lastOptions = options;
    _lastConfig = downloadConfig;
    _lastOnProgress = onProgress;
    _downloadDir ??= (await getApplicationSupportDirectory()).path;

    // Get model file path (downloads if not cached, resumes if partial).
    final modelPath = await _ensureModel(
      model,
      onProgress: onProgress,
      config: downloadConfig,
      httpClient: httpClient,
    );

    // Create platform engine
    _engine = _createEngine();

    try {
      await _engine!.initialize(modelPath: modelPath, options: options);
      _loadedModel = model;
      _isInitialized = true;
      _cleanupUnusedLargeModel(model);
    } catch (e) {
      _isInitialized = false;
      _loadedModel = null;
      rethrow;
    }
  }

  /// Hapus model `small` F32 (~488 MB) yang mungkin terpasang dari build lama
  /// saat pengguna kini memakai model yang lebih ringan, agar tidak memenuhi
  /// penyimpanan. Bukan kegagalan bila file tidak ada / tidak bisa dihapus.
  void _cleanupUnusedLargeModel(WhisperModel active) {
    if (active == WhisperModel.small || _downloadDir == null) return;
    try {
      final modelDir = Directory('${_downloadDir!}/models');
      for (final name in ['small.bin', 'small.bin.part']) {
        final file = File('${modelDir.path}/$name');
        if (file.existsSync()) file.deleteSync();
      }
    } catch (_) {
      // Best-effort cleanup; tidak boleh menggagalkan inisialisasi model.
    }
  }

  /// Pause an in-flight model download. Partial data is kept on disk;
  /// call [resumeDownload] to continue.
  void pauseDownload() => _downloader?.pause();

  /// Resume a paused/interrupted model download.
  Future<void> resumeDownload() async {
    if (_lastModel == null || _isInitialized) return;
    await initialize(
      model: _lastModel!,
      options: _lastOptions,
      downloadConfig: _lastConfig,
      onProgress: _lastOnProgress,
    );
  }

  /// Cancel any ongoing download or transcription.
  void cancel() {
    _downloader?.cancel();
    _engine?.cancel();
  }

  /// Transcribe an audio file.
  ///
  /// [audioPath] - Path to audio file (wav, mp3, m4a, etc.)
  /// [options] - Override options for this transcription
  /// [onProgress] - Receives 0..100 during transcription
  ///
  /// Returns [TranscriptionResult] with text, segments, language.
  /// Throws [WhisperError] on failure.
  Future<TranscriptionResult> transcribeFile(
    String audioPath, {
    WhisperOptions? options,
    void Function(int)? onProgress,
  }) async {
    _assertInitialized();
    return _engine!
        .transcribeFile(audioPath, options: options, onProgress: onProgress);
  }

  /// Transcribes raw mono 16-bit PCM bytes directly.
  ///
  /// Streaming subtitle pipelines use this path; no temporary WAV file and no
  /// platform audio-file decoder are involved. [sampleRate] (default 48 kHz)
  /// is resampled to 16 kHz in the native engine.
  Future<TranscriptionResult> transcribePcm(
    Uint8List pcm, {
    int sampleRate = 48000,
    WhisperOptions? options,
    void Function(int)? onProgress,
  }) async {
    _assertInitialized();
    return _engine!.transcribePcm(
      pcm,
      sampleRate: sampleRate,
      options: options,
      onProgress: onProgress,
    );
  }

  /// Transcribes in-memory audio bytes directly (WAV or raw PCM).
  ///
  /// If [isRawPcm] is true, the bytes are sent as 16 kHz mono PCM; otherwise
  /// they are wrapped with a standard 16 kHz WAV header and decoded as a file.
  Future<TranscriptionResult> transcribeBytes(
    Uint8List audioBytes, {
    bool isRawPcm = false,
    WhisperOptions? options,
    void Function(int)? onProgress,
  }) async {
    _assertInitialized();
    if (isRawPcm) {
      return transcribePcm(
        audioBytes,
        sampleRate: 16000,
        options: options,
        onProgress: onProgress,
      );
    }

    // Non-raw bytes are assumed to be an already-decodable container/WAV;
    // only raw PCM goes through the direct native PCM channel above.
    final bytes = audioBytes;
    final tempDir = await getTemporaryDirectory();
    final tempFile = File(
      '${tempDir.path}/whisper_buf_${DateTime.now().microsecondsSinceEpoch}.wav',
    );

    try {
      await tempFile.writeAsBytes(bytes, flush: true);
      return await transcribeFile(
        tempFile.path,
        options: options,
        onProgress: onProgress,
      );
    } finally {
      if (tempFile.existsSync()) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }
    }
  }

  /// Start recording from the microphone (16 kHz mono WAV on disk).
  ///
  /// Combine with [stopRecording] → [transcribeFile] for record-and-transcribe.
  Future<void> startRecording() async {
    _assertInitialized();
    await _engine!.startRecording();
  }

  /// Stop recording; returns path to the recorded WAV.
  Future<String> stopRecording() async {
    _assertInitialized();
    return _engine!.stopRecording();
  }

  /// Dispose resources.
  Future<void> dispose() async {
    _downloader?.cancel();
    await _engine?.dispose();
    _engine = null;
    _isInitialized = false;
    _loadedModel = null;
  }

  // Platform-specific engine creation
  WhisperEngine _createEngine() {
    return MethodChannelWhisperEngine();
  }

  void _assertInitialized() {
    if (!_isInitialized || _engine == null) {
      throw WhisperError(
        'Whisper not initialized. Call initialize() first.',
        WhisperErrorCode.engineNotInitialized,
      );
    }
  }

  /// Ensure model is available locally, downloading if needed.
  Future<String> _ensureModel(
    WhisperModel model, {
    required void Function(WhisperDownloadProgress)? onProgress,
    required WhisperDownloadConfig config,
    http.Client? httpClient,
  }) async {
    final dir = _downloadDir ?? (await getApplicationSupportDirectory()).path;
    final downloader = WhisperDownloader(directory: dir, client: httpClient);
    _downloader = downloader;
    try {
      return await downloader.download(model,
          config: config, onProgress: onProgress);
    } finally {
      if (identical(_downloader, downloader)) _downloader = null;
    }
  }
}
