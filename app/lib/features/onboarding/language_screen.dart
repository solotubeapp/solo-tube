import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';

class _Lang {
  const _Lang(this.code, this.name, this.local, {this.soon = false});
  final String code, name, local;
  final bool soon;
}

const _langs = [
  _Lang('vi', 'Vietnamese', 'Tiếng Việt'),
  _Lang('th', 'Thai', 'ภาษาไทย', soon: true),
  _Lang('id', 'Indonesian', 'Bahasa Indonesia', soon: true),
  _Lang('ja', 'Japanese', '日本語', soon: true),
  _Lang('ko', 'Korean', '한국어', soon: true),
  _Lang('zh', 'Chinese', '中文', soon: true),
];

class LanguageScreen extends ConsumerWidget {
  const LanguageScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final current = ref.watch(profileProvider).nativeLang;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const StepHeader(step: 1),
              const SizedBox(height: 24),
              const ScreenTitle(
                "What's your native language?",
                subtitle: 'Subtitles, word meanings and explanations will be shown in this language. Vietnamese is available now; more languages are coming soon.',
              ),
              const SizedBox(height: 20),
              Expanded(
                child: ListView.separated(
                  itemCount: _langs.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, i) {
                    final l = _langs[i];
                    final on = l.code == current && !l.soon;
                    return Semantics(
                      button: true,
                      selected: on,
                      enabled: !l.soon,
                      child: Material(
                        color: on ? p.raised : p.surface,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                          side: BorderSide(color: on ? p.text : p.border, width: on ? 1.5 : 1),
                        ),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: l.soon ? null : () => ref.read(profileProvider.notifier).setNativeLang(l.code),
                          child: Opacity(
                            opacity: l.soon ? 0.6 : 1,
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
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w800,
                                        color: p.text2,
                                        letterSpacing: 0.5,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(l.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                                        Text(l.local, style: TextStyle(fontSize: 13, color: p.muted)),
                                      ],
                                    ),
                                  ),
                                  if (l.soon)
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: p.raised,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        'Coming soon',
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
                  },
                ),
              ),
              const SizedBox(height: 12),
              PrimaryButton(label: 'Continue', onPressed: () => context.push('/onboarding/level')),
            ],
          ),
        ),
      ),
    );
  }
}
