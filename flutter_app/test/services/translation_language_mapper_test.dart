import 'package:flutter_test/flutter_test.dart';
import 'package:mattv/services/translation_language_mapper.dart';

/// Unit tests for Whisper language-code -> ML Kit BCP-47 normalization.
/// Pure logic (no plugin/model), so it runs without Android dependencies.
void main() {
  group('TranslationLanguageMapper.normalize', () {
    test('maps common broadcast languages to supported BCP-47 codes', () {
      const supported = {
        'en': 'en',
        'ar': 'ar',
        'he': 'he',
        'ru': 'ru',
        'es': 'es',
        'fr': 'fr',
        'de': 'de',
        'zh': 'zh',
        'ja': 'ja',
        'ko': 'ko',
        'fa': 'fa',
        'tr': 'tr',
        'th': 'th',
        'vi': 'vi',
        'hi': 'hi',
        'ur': 'ur',
        'el': 'el',
        'nl': 'nl',
        'pl': 'pl',
        'uk': 'uk',
        'id': 'id',
      };
      supported.forEach((raw, expected) {
        expect(TranslationLanguageMapper.normalize(raw), expected, reason: raw);
      });
    });

    test('strips region suffixes and normalizes legacy codes', () {
      expect(TranslationLanguageMapper.normalize('zh-TW'), 'zh');
      expect(TranslationLanguageMapper.normalize('ZH-CN'), 'zh');
      expect(TranslationLanguageMapper.normalize('iw'), 'he');
      expect(TranslationLanguageMapper.normalize('fil'), 'tl');
      expect(TranslationLanguageMapper.normalize('cmn'), 'zh');
    });

    test('returns null for languages ML Kit does not support offline', () {
      expect(TranslationLanguageMapper.normalize('xx'), isNull);
      expect(TranslationLanguageMapper.normalize(''), isNull);
      expect(TranslationLanguageMapper.normalize('my'), isNull); // Burmese
      expect(TranslationLanguageMapper.normalize('km'), isNull); // Khmer
      expect(TranslationLanguageMapper.normalize('jv'), isNull); // Javanese
    });
  });

  group('TranslationLanguageMapper.isIndonesian', () {
    test('recognizes Indonesian regardless of case', () {
      expect(TranslationLanguageMapper.isIndonesian('id'), isTrue);
      expect(TranslationLanguageMapper.isIndonesian('ID'), isTrue);
      expect(TranslationLanguageMapper.isIndonesian('en'), isFalse);
      expect(TranslationLanguageMapper.isIndonesian('ar'), isFalse);
    });
  });

  group('TranslationLanguageMapper.displayName', () {
    test('returns known labels and falls back to the raw code', () {
      expect(TranslationLanguageMapper.displayName('ar'), 'Arab');
      expect(TranslationLanguageMapper.displayName('he'), 'Ibrani');
      expect(TranslationLanguageMapper.displayName('ru'), 'Rusia');
      expect(TranslationLanguageMapper.displayName('en'), 'Inggris');
      expect(TranslationLanguageMapper.displayName('id'), 'Indonesia');
      expect(TranslationLanguageMapper.displayName('xx'), 'xx');
    });
  });
}
