/// Normalizes the language code reported by Whisper into the BCP-47 code used
/// by ML Kit on-device translation, and reports whether ML Kit has a model for
/// that source language.
///
/// Kept free of plugin imports so the normalization rules can be unit tested
/// without downloading any ML Kit model.
class TranslationLanguageMapper {
  const TranslationLanguageMapper._();

  /// BCP-47 codes supported by `google_mlkit_translation`
  /// (`TranslateLanguage` bcpCode values). Target language is always `id`
  /// (Bahasa Indonesia); this set describes the possible source languages.
  static const Set<String> supportedBcpCodes = {
    'af', 'sq', 'ar', 'be', 'bn', 'bg', 'ca', 'zh', 'hr', 'cs', 'da',
    'nl', 'en', 'eo', 'et', 'fi', 'fr', 'gl', 'ka', 'de', 'el', 'gu',
    'ht', 'he', 'hi', 'hu', 'is', 'id', 'ga', 'it', 'ja', 'kn', 'ko',
    'lv', 'lt', 'mk', 'ms', 'mt', 'mr', 'no', 'fa', 'pl', 'pt', 'ro',
    'ru', 'sk', 'sl', 'es', 'sw', 'sv', 'tl', 'ta', 'te', 'th', 'tr',
    'uk', 'ur', 'vi', 'cy',
  };

  /// Legacy / alternate codes Whisper may report that map onto a supported
  /// BCP-47 code.
  static const Map<String, String> _legacyCodes = {
    'iw': 'he', // Hebrew legacy code
    'fil': 'tl', // Filipino (Tagalog)
    'cmn': 'zh',
    'yue': 'zh',
  };

  /// Normalizes [raw] (Whisper `TranscriptionResult.language`) to a supported
  /// BCP-47 code, or `null` when ML Kit has no on-device model for it.
  static String? normalize(String raw) {
    var code = raw.trim().toLowerCase();
    if (code.isEmpty) return null;

    // Strip region/script suffixes, e.g. `zh-TW` -> `zh`.
    final dash = code.indexOf('-');
    if (dash > 0) code = code.substring(0, dash);

    code = _legacyCodes[code] ?? code;
    return supportedBcpCodes.contains(code) ? code : null;
  }

  /// True when the detected source language already is Bahasa Indonesia, so
  /// no translation step is required.
  static bool isIndonesian(String raw) => normalize(raw) == 'id';

  /// A short, human-readable label for a raw Whisper language code. Falls
  /// back to the code itself when unknown.
  static String displayName(String raw) {
    final code = normalize(raw) ?? raw.trim().toLowerCase();
    return switch (code) {
      'ar' => 'Arab',
      'he' => 'Ibrani',
      'ru' => 'Rusia',
      'es' => 'Spanyol',
      'fr' => 'Prancis',
      'de' => 'Jerman',
      'en' => 'Inggris',
      'id' => 'Indonesia',
      'zh' => 'Mandarin',
      'ja' => 'Jepang',
      'ko' => 'Korea',
      'fa' => 'Persia',
      'tr' => 'Turki',
      'th' => 'Thailand',
      'vi' => 'Vietnam',
      'hi' => 'Hindi',
      'ur' => 'Urdu',
      'el' => 'Yunani',
      'nl' => 'Belanda',
      'pl' => 'Polandia',
      'uk' => 'Ukraina',
      'it' => 'Italia',
      'pt' => 'Portugis',
      'ta' => 'Tamil',
      'te' => 'Telugu',
      'ms' => 'Melayu',
      'sw' => 'Swahili',
      _ => code.isEmpty ? '?' : code,
    };
  }
}
