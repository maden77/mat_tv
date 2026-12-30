part of 'package:flutter_whisper/flutter_whisper.dart';

/// Whisper model variants with sizes, RAM requirements, and characteristics.
enum WhisperModel {
  /// ~74 MB, multilingual default variant; fastest, lowest accuracy.
  tiny,

  /// ~141 MB, multilingual default variant; cepat dengan akurasi cukup baik
  /// untuk dialog TV yang jelas di CPU HP.
  base,

  /// ~465 MB, multilingual, akurasi lebih baik tetapi lebih berat di CPU.
  small,

  /// ~1.4 GB, multilingual, akurasi tinggi.
  medium,

  /// ~2.9 GB, multilingual, presisi tinggi.
  large;

  /// Ukuran file ggml-*.bin resmi (bytes).
  int get fileSizeBytes => switch (this) {
        WhisperModel.tiny => 77691713,
        WhisperModel.base => 147951465,
        WhisperModel.small => 487601967,
        WhisperModel.medium => 1537379430,
        WhisperModel.large => 3093265266,
      };

  /// Ukuran file terbaca manusia (MiB).
  String get fileSizeHuman => switch (this) {
        WhisperModel.tiny => '74 MB',
        WhisperModel.base => '141 MB',
        WhisperModel.small => '465 MB',
        WhisperModel.medium => '1.4 GB',
        WhisperModel.large => '2.9 GB',
      };

  /// Estimated runtime RAM consumption in megabytes during inference.
  int get requiredRamMb => switch (this) {
        WhisperModel.tiny => 150,
        WhisperModel.base => 250,
        WhisperModel.small => 500,
        WhisperModel.medium => 1200,
        WhisperModel.large => 2500,
      };

  /// Relative speed rating on mobile CPUs (1 = slowest, 5 = fastest).
  int get relativeSpeedRating => switch (this) {
        WhisperModel.tiny => 5,
        WhisperModel.base => 4,
        WhisperModel.small => 3,
        WhisperModel.medium => 2,
        WhisperModel.large => 1,
      };

  /// Relative accuracy rating (1 = basic, 5 = best).
  int get relativeAccuracyRating => switch (this) {
        WhisperModel.tiny => 2,
        WhisperModel.base => 3,
        WhisperModel.small => 4,
        WhisperModel.medium => 5,
        WhisperModel.large => 5,
      };

  /// Model default `ggml-<name>.bin` adalah multibahasa; varian khusus
  /// Inggris memakai sufiks `.en` dan tidak ada di enum ini.
  bool get isMultilingual => true;

  /// Recommended use-case description for this model size.
  String get recommendedUseCase => switch (this) {
        WhisperModel.tiny =>
          'Real-time chat, quick voice commands, and memory-constrained devices.',
        WhisperModel.base =>
          'Standard mobile voice dictation with balanced speed and accuracy.',
        WhisperModel.small =>
          'Multilingual transcription, meetings, interviews, and notes.',
        WhisperModel.medium =>
          'Podcasts, lectures, accented audio, and long-form recording.',
        WhisperModel.large =>
          'Studio audio, complex domain terminology, and professional subtitling.',
      };

  /// URL utama (HuggingFace resmi).
  String get downloadUrl => downloadUrls.first;

  /// Daftar URL unduhan berurutan:
  /// 1. HuggingFace resmi (kecepatan terbaik saat DNS normal).
  /// 2. Aset GitHub Releases repo ini — dipakai saat DNS `huggingface.co`
  ///    gagal di jaringan HP (error `Failed host lookup` / errno 7);
  ///    `github.com` umumnya tetap terjangkau.
  /// 3. Mirror hf-mirror.com sebagai cadangan tambahan.
  /// Downloader rotasi ke URL berikutnya tiap kegagalan dan melanjutkan
  /// file `.part` (resume), jadi tidak mengulang unduhan dari nol.
  List<String> get downloadUrls => [
        'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-$name.bin',
        'https://github.com/maden77/mat_tv/releases/download/model-ggml-$name/ggml-$name.bin',
        'https://hf-mirror.com/ggerganov/whisper.cpp/resolve/main/ggml-$name.bin',
      ];
}
