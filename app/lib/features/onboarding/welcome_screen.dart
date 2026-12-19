import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/logo.dart';
import '../../widgets/more_below.dart';

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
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
                          const Align(alignment: Alignment.centerLeft, child: LogoWordmark(size: 34, fontSize: 22)),
                          SizedBox(height: gap),
                          _DemoPlayer(sceneHeight: compact ? 124 : 168),
                          SizedBox(height: gap),
                          Text(
                            'Learn English from videos you actually enjoy',
                            style: TextStyle(fontSize: compact ? 27 : 32, height: 1.12, fontWeight: FontWeight.w800, letterSpacing: compact ? -0.6 : -1),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            'Bilingual subtitles on every video, picked for your level. Tap any word to see what it means.',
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
                      PrimaryButton(label: 'Get started', onPressed: () => context.push('/onboarding/language')),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: () => context.push('/signin?from=welcome'),
                        style: TextButton.styleFrom(foregroundColor: p.text, minimumSize: const Size.fromHeight(48)),
                        child: const Text('I already have an account', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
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
  const _DemoPlayer({this.sceneHeight = 168});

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
                      const Positioned(left: 10, top: 10, child: _Badge()),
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
                      const Text(
                        'Tiền đi lại mỗi ngày còn đắt hơn bữa trưa của tôi.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: StColors.gold, fontSize: 13, height: 1.35),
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
                  child: const Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: 'commute  ',
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: StColors.text),
                            ),
                            TextSpan(
                              text: '/kəˈmjuːt/ · noun',
                              style: TextStyle(fontSize: 12, color: StColors.muted),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(height: 3),
                      Text('quãng đường đi làm hằng ngày', maxLines: 2, style: TextStyle(fontSize: 14, color: StColors.gold)),
                      SizedBox(height: 5),
                      Text(
                        '+ Save word',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: StColors.green),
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
  const _Badge();
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.65), borderRadius: BorderRadius.circular(6)),
    child: const Text(
      'B1 · Just right',
      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: StColors.green),
    ),
  );
}
