import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../l10n/native_language.dart';
import '../../l10n/onboarding_strings.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';

/// The first screen of the first run: the learner's native language. Everything
/// after it in onboarding (Welcome, the level and topic steps) speaks that
/// language, so the picker itself has to read before one is chosen: each language
/// is shown in its own name and in English, and the header follows the language
/// selected (with the English line kept under it).
///
/// Starts with the device's language when it is one the app offers; otherwise
/// nothing is selected until the learner taps one. Also opened from Welcome's
/// language chip (then Continue goes back to Welcome).
class LanguageScreen extends ConsumerStatefulWidget {
  const LanguageScreen({super.key, this.deviceLocales});

  /// The device's languages, most preferred first (tests; null: the platform's).
  final List<Locale>? deviceLocales;

  @override
  ConsumerState<LanguageScreen> createState() => _LanguageScreenState();
}

class _LanguageScreenState extends ConsumerState<LanguageScreen> {
  late String? _choice = _initialChoice();
  bool _busy = false;

  String? _initialChoice() {
    final profile = ref.read(profileProvider);
    if (profile.nativeLangChosen) return NativeLanguage.isAvailable(profile.nativeLang) ? profile.nativeLang : null;
    return NativeLanguage.fromLocales(widget.deviceLocales ?? WidgetsBinding.instance.platformDispatcher.locales);
  }

  Future<void> _continue() async {
    final code = _choice;
    if (code == null) return;
    setState(() => _busy = true);
    await ref.read(profileProvider.notifier).chooseNativeLang(code);
    if (!mounted) return;
    setState(() => _busy = false);
    // Opened from Welcome: back to it, now in this language.
    if (context.canPop()) return context.pop();
    // After signing in to an account that has not finished onboarding (a sign-in link
    // opened first), Welcome's "Get started / I already have an account" is behind them.
    context.go(ref.read(authServiceProvider).current.signedIn ? '/onboarding/level' : '/welcome');
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = OnboardingStrings.of(_choice);
    const en = EnOnboardingStrings();
    final canPop = context.canPop();
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ListView(
                  children: [
                    if (canPop)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Transform.translate(
                          offset: const Offset(-10, 0),
                          child: IconButton(onPressed: () => context.pop(), icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20), tooltip: s.back),
                        ),
                      )
                    else
                      const SizedBox(height: 16),
                    const SizedBox(height: 8),
                    // The icon says "language" in any language.
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(14)),
                        child: Icon(Icons.translate_rounded, size: 26, color: p.accent),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Semantics(
                      header: true,
                      child: Text(
                        s.languageTitle,
                        key: const ValueKey('language-title'),
                        style: const TextStyle(fontSize: 28, height: 1.2, fontWeight: FontWeight.w800, letterSpacing: -0.6),
                      ),
                    ),
                    if (s.code != en.code) ...[
                      const SizedBox(height: 4),
                      Text(
                        en.languageTitle,
                        key: const ValueKey('language-title-en'),
                        style: TextStyle(fontSize: 15, height: 1.35, fontWeight: FontWeight.w600, color: p.muted),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Text(s.languageSubtitle, style: TextStyle(fontSize: 15, height: 1.5, color: p.muted)),
                    const SizedBox(height: 20),
                    for (final l in NativeLanguage.all) ...[_tile(l, s, p), const SizedBox(height: 8)],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              PrimaryButton(
                key: const ValueKey('language-continue'),
                label: _choice == null ? s.chooseLanguage : s.continueLabel,
                loading: _busy,
                onPressed: _choice == null ? null : _continue,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tile(NativeLanguage l, OnboardingStrings s, StPalette p) {
    final on = l.code == _choice && l.available;
    return Semantics(
      button: true,
      selected: on,
      enabled: l.available,
      child: Material(
        color: on ? p.raised : p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: on ? p.text : p.border, width: on ? 1.5 : 1),
        ),
        child: InkWell(
          key: ValueKey('language-${l.code}'),
          borderRadius: BorderRadius.circular(16),
          onTap: l.available ? () => setState(() => _choice = l.code) : null,
          child: Opacity(
            opacity: l.available ? 1 : 0.6,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(10)),
                    child: Text(
                      l.code.toUpperCase(),
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: p.text2, letterSpacing: 0.5),
                    ),
                  ),
                  const SizedBox(width: 12),
                  // Its own name first (what a learner who reads no English looks for),
                  // then the English one.
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(l.localName, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                        Text(l.englishName, style: TextStyle(fontSize: 13, color: p.muted)),
                      ],
                    ),
                  ),
                  if (!l.available)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(6)),
                      child: Text(
                        s.comingSoon,
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: p.text2),
                      ),
                    ),
                  if (on)
                    Container(
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(color: p.text, shape: BoxShape.circle),
                      child: Icon(Icons.check_rounded, size: 16, color: p.bg),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
