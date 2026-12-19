import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/logo.dart';

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, c) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: c.maxHeight - 48),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Align(alignment: Alignment.centerLeft, child: LogoWordmark(size: 34, fontSize: 22)),
                    const SizedBox(height: 28),
                    const _DemoPlayer(),
                    const SizedBox(height: 28),
                    const Text(
                      'Learn English from videos you actually enjoy',
                      style: TextStyle(fontSize: 32, height: 1.12, fontWeight: FontWeight.w800, letterSpacing: -1),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'Bilingual subtitles on every video, picked for your level. Tap any word to see what it means.',
                      style: TextStyle(fontSize: 16, height: 1.5, color: p.muted),
                    ),
                    const Spacer(),
                    const SizedBox(height: 20),
                    PrimaryButton(label: 'Get started', onPressed: () => context.push('/onboarding/language')),
                    const SizedBox(height: 12),
                    TextButton(
                      onPressed: () => context.push('/signin?from=welcome'),
                      style: TextButton.styleFrom(foregroundColor: p.text, minimumSize: const Size.fromHeight(48)),
                      child: const Text(
                        'I already have an account',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The mini player from the design: a scene, bilingual subtitle, and the word popup.
class _DemoPlayer extends StatelessWidget {
  const _DemoPlayer();

  @override
  Widget build(BuildContext context) {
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
                  height: 168,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Color(0xFF24475A), Color(0xFF1F3A4A)],
                          ),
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
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          height: 1.35,
                        ),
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
            Positioned(
              left: 56,
              top: 78,
              child: Container(
                width: 250,
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: BoxDecoration(
                  color: StColors.sheet,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: StColors.border),
                  boxShadow: const [BoxShadow(color: Color(0x80000000), blurRadius: 30, offset: Offset(0, 12))],
                ),
                child: const Column(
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
                    Text('quãng đường đi làm hằng ngày', style: TextStyle(fontSize: 14, color: StColors.gold)),
                    SizedBox(height: 5),
                    Text(
                      '+ Save word',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: StColors.green),
                    ),
                  ],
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
