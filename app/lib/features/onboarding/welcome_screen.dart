import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/onboarding_gate.dart';
import '../../core/providers.dart';
import '../../l10n/native_language.dart';
import '../../l10n/onboarding_strings.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/logo.dart';
import '../../widgets/more_below.dart';

/// The app's introduction, after the language picker and in the language picked
/// ([onboardingStringsProvider]); the demo subtitle's English line stays English.
class WelcomeScreen extends ConsumerWidget {
  const WelcomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final s = ref.watch(onboardingStringsProvider);
    final lang = NativeLanguage.byCode(ref.watch(profileProvider.select((p) => p.nativeLang)));
    return Scaffold(
      body: SafeArea(
        // The two buttons stay on screen on every phone (review #15: "I already have
        // an account" fell below the fold); the story above them scrolls if needed.
        child: LayoutBuilder(
          builder: (context, box) {
            // Short screens (iPhone SE, a 15 in Safari): a smaller scene and headline,
            // so the story fits above the buttons or clearly runs on (QA round 4 #8).
            final compact = box.maxHeight < 700;
            final gap = compact ? 18.0 : 28.0;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: MoreBelowFade(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    child: SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(24, compact ? 16 : 24, 24, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              const LogoWordmark(size: 34, fontSize: 22),
                              const SizedBox(width: 12),
                              if (lang != null)
                                Expanded(
                                  child: Align(
                                    alignment: Alignment.centerRight,
                                    child: _LanguageChip(name: lang.localName, label: s.changeLanguage),
                                  ),
                                ),
                            ],
                          ),
                          SizedBox(height: gap),
                          _DemoPlayer(strings: s, sceneHeight: compact ? 124 : 168),
                          SizedBox(height: gap),
                          Text(
                            s.welcomeHeadline,
                            style: TextStyle(fontSize: compact ? 27 : 32, height: 1.12, fontWeight: FontWeight.w800, letterSpacing: compact ? -0.6 : -1),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            s.welcomeBody,
                            style: TextStyle(fontSize: 16, height: 1.5, color: p.muted),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      PrimaryButton(label: s.getStarted, onPressed: () => context.push('/onboarding/level')),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: () => context.push('/signin?from=welcome'),
                        style: TextButton.styleFrom(foregroundColor: p.text, minimumSize: const Size.fromHeight(48)),
                        child: Text(s.haveAccount, textAlign: TextAlign.center, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// The mini player from the design: a scene, bilingual subtitle, and the word popup.
class _DemoPlayer extends StatelessWidget {
  const _DemoPlayer({required this.strings, this.sceneHeight = 168});

  /// The word card's and the translation line's words.
  final OnboardingStrings strings;

  /// The video scene's height (smaller on short screens).
  final double sceneHeight;

  /// Players narrower than this give the word popup their whole width.
  static const narrowWidth = 300.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) => _build(context, box.maxWidth < narrowWidth));

  Widget _build(BuildContext context, bool narrow) {
    // Under the level badge (its text grows with the text size).
    final popupTop = 10 + 6 + MediaQuery.textScalerOf(context).scale(11) * 1.3 + 4;
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: ColoredBox(
        color: StColors.black,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Column(
              children: [
                SizedBox(
                  height: sceneHeight,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF24475A), Color(0xFF1F3A4A)]),
                        ),
                      ),
                      Positioned(
                        right: 54,
                        top: 26,
                        child: Container(
                          width: 54,
                          height: 54,
                          decoration: const BoxDecoration(color: Color(0xFFE8B04B), shape: BoxShape.circle),
                        ),
                      ),
                      Positioned(
                        left: -30,
                        right: -30,
                        bottom: -70,
                        child: Container(
                          height: 150,
                          decoration: const BoxDecoration(
                            color: Color(0xFF2D5568),
                            borderRadius: BorderRadius.vertical(top: Radius.elliptical(400, 150)),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 40,
                        bottom: 0,
                        child: Container(
                          width: 56,
                          height: 96,
                          decoration: const BoxDecoration(
                            color: Color(0xFF3A6275),
                            borderRadius: BorderRadius.vertical(top: Radius.circular(5)),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 104,
                        bottom: 0,
                        child: Container(
                          width: 40,
                          height: 70,
                          decoration: const BoxDecoration(
                            color: Color(0xFF2B5468),
                            borderRadius: BorderRadius.vertical(top: Radius.circular(5)),
                          ),
                        ),
                      ),
                      Positioned(left: 10, top: 10, child: _Badge(strings.demoBadge)),
                      Positioned(
                        left: 0,
                        bottom: 0,
                        child: Container(width: 0.38 * 342, height: 3, color: StColors.green),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                  child: Column(
                    children: [
                      Text.rich(
                        TextSpan(
                          children: [
                            const TextSpan(text: 'My daily '),
                            WidgetSpan(
                              alignment: PlaceholderAlignment.baseline,
                              baseline: TextBaseline.alphabetic,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 3),
                                decoration: BoxDecoration(color: StColors.text, borderRadius: BorderRadius.circular(3)),
                                child: const Text(
                                  'commute',
                                  style: TextStyle(color: StColors.bg, fontSize: 15, fontWeight: FontWeight.w700),
                                ),
                              ),
                            ),
                            const TextSpan(text: ' costs more than my lunch.'),
                          ],
                        ),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700, height: 1.35),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        strings.demoTranslation,
                        key: const ValueKey('demo-translation'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: StColors.gold, fontSize: 13, height: 1.35),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            // The word popup over the scene; on a narrow phone it keeps inside the
            // player (the meaning used to run off the card on iPhone SE). Its bottom
            // stays just above the subtitle, however tall it gets, and a narrow player
            // gives it the whole width so it stays short (QA round 5, iPhone L6: it
            // covered "My daily commute costs more…" at 320x568).
            // Large text (QA round 8 Android, 130% at 320 dp): the card would grow over
            // the subtitle and the badge; it is drawn smaller instead.
            Positioned(
              left: narrow ? 12 : 56,
              right: 12,
              top: popupTop,
              height: sceneHeight + 4 - popupTop, // the subtitle starts 10 px below the scene
              child: Align(
                alignment: Alignment.bottomLeft,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.bottomLeft,
                  child: Container(
                  key: const ValueKey('demo-word-popup'),
                  constraints: const BoxConstraints(maxWidth: 250),
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  decoration: BoxDecoration(
                    color: StColors.sheet,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: StColors.border),
                    boxShadow: const [BoxShadow(color: Color(0x80000000), blurRadius: 30, offset: Offset(0, 12))],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text.rich(
                        TextSpan(
                          children: [
                            const TextSpan(
                              text: 'commute  ',
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: StColors.text),
                            ),
                            TextSpan(
                              text: '/kəˈmjuːt/ · ${strings.demoPartOfSpeech}',
                              style: const TextStyle(fontSize: 12, color: StColors.muted),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(strings.demoMeaning, maxLines: 2, style: const TextStyle(fontSize: 14, color: StColors.gold)),
                      const SizedBox(height: 5),
                      Text(
                        strings.demoSave,
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: StColors.green),
                      ),
                    ],
                  ),
                ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.65), borderRadius: BorderRadius.circular(6)),
    child: Text(
      text,
      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: StColors.green),
    ),
  );
}

/// The language picked, beside the logo: opens the picker again ("Change language").
/// Where its name doesn't fit beside the logo (a narrow phone with large text), the
/// icon alone.
class _LanguageChip extends StatelessWidget {
  const _LanguageChip({required this.name, required this.label});
  final String name, label;

  static const _nameStyle = TextStyle(fontSize: 13, fontWeight: FontWeight.w600, fontFamily: 'Inter');

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final text = TextPainter(
        text: TextSpan(text: name, style: DefaultTextStyle.of(context).style.merge(_nameStyle)),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final withName = 12 + 16 + 6 + text.width.ceilToDouble() + 12 <= box.maxWidth;
      text.dispose();
      return _chip(context, withName);
    },
  );

  Widget _chip(BuildContext context, bool withName) {
    final p = context.pal;
    return Semantics(
      button: true,
      label: '$label, $name',
      excludeSemantics: true,
      child: Material(
        color: p.surface,
        shape: StadiumBorder(side: BorderSide(color: p.border)),
        child: InkWell(
          key: const ValueKey('welcome-language'),
          customBorder: const StadiumBorder(),
          onTap: () => context.push(languagePickerPath),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.translate_rounded, size: 16, color: p.text2),
                  if (withName) ...[const SizedBox(width: 6), Text(name, maxLines: 1, style: _nameStyle.copyWith(color: p.text2))],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
