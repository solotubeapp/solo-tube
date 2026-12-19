import 'dart:ui' show Locale;

/// A native language the learner can pick: subtitles' second line, word meanings,
/// the dictionary and AI explanations come in it, and so does onboarding
/// ([OnboardingStrings]). The rest of the app's UI is English.
class NativeLanguage {
  const NativeLanguage(this.code, this.englishName, this.localName, {this.available = true});

  /// ISO 639-1 code, as stored on the device and sent to the server.
  final String code;

  /// Its name in English ("Vietnamese") and in itself ("Tiếng Việt").
  final String englishName, localName;

  /// False while it is "Coming soon": shown, but not selectable.
  final bool available;

  /// Every language shown in the picker, available ones first.
  static const all = <NativeLanguage>[
    NativeLanguage('vi', 'Vietnamese', 'Tiếng Việt'),
    NativeLanguage('th', 'Thai', 'ภาษาไทย', available: false),
    NativeLanguage('id', 'Indonesian', 'Bahasa Indonesia', available: false),
    NativeLanguage('ja', 'Japanese', '日本語', available: false),
    NativeLanguage('ko', 'Korean', '한국어', available: false),
    NativeLanguage('zh', 'Chinese', '中文', available: false),
  ];

  /// The language with [code], or null for an unknown one.
  static NativeLanguage? byCode(String? code) {
    for (final l in all) {
      if (l.code == code) return l;
    }
    return null;
  }

  /// Whether [code] can be picked today.
  static bool isAvailable(String? code) => byCode(code)?.available ?? false;

  /// The first of the device's [locales] (most preferred first) that is a language
  /// the learner can pick, or null: the picker then starts with nothing selected.
  static String? fromLocales(Iterable<Locale> locales) {
    for (final l in locales) {
      if (isAvailable(l.languageCode)) return l.languageCode;
    }
    return null;
  }
}
