import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/appearance.dart';
import '../../core/providers.dart';
import '../../core/streak.dart';
import '../../core/words.dart';
import '../../models/level.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../notifications/notification_settings_sheet.dart'; // wave 2: notifications
import '../streak/streak_screen.dart';
import 'appearance_tile.dart';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final profile = ref.watch(profileProvider);
    final authState = ref.watch(authStateProvider).value ?? ref.read(authServiceProvider).current;
    final prefs = ref.watch(playerPrefsProvider);
    final info = LevelInfo.of(profile.level);

    Widget section(String title, List<Widget> children) => Padding(
      padding: const EdgeInsets.only(top: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Text(
              title,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 0.5, color: p.muted),
            ),
          ),
          Container(
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: p.border),
            ),
            clipBehavior: Clip.antiAlias,
            // Transparent Material so the tiles' ink shows on the card colour.
            child: Material(
              type: MaterialType.transparency,
              child: Column(
                children: [
                  for (var i = 0; i < children.length; i++) ...[if (i > 0) Divider(height: 1, color: p.border, indent: 16), children[i]],
                ],
              ),
            ),
          ),
        ],
      ),
    );

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
          children: [
            const Text('Profile', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: p.border),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 24,
                    backgroundColor: p.raised,
                    child: Icon(Icons.person_rounded, color: p.muted),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          authState.signedIn
                              ? (authState.displayName?.isNotEmpty == true ? authState.displayName! : (authState.email ?? 'Signed in'))
                              : 'Guest',
                          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          authState.signedIn ? (authState.email ?? '') : 'Your progress is saved on this device',
                          style: TextStyle(fontSize: 13, color: p.muted),
                        ),
                      ],
                    ),
                  ),
                  if (!authState.signedIn)
                    SizedBox(
                      height: 36,
                      child: FilledButton(
                        onPressed: () => context.push('/signin'),
                        style: FilledButton.styleFrom(backgroundColor: p.text, foregroundColor: p.bg, shape: const StadiumBorder()),
                        child: const Text('Sign in', style: TextStyle(fontWeight: FontWeight.w700)),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const ProfileStatsRow(), // wave 2: streak + saved words
            section('LEARNING', [
              ListTile(
                title: const Text('My level'),
                subtitle: Text('Level ${profile.level.round()} · ${info.cefr} ${info.title}', style: TextStyle(color: p.muted)),
                trailing: Icon(Icons.chevron_right_rounded, color: p.muted),
                onTap: () => _pickLevel(context, ref),
              ),
              ListTile(
                title: const Text('Topics'),
                subtitle: Text(
                  profile.topics.map(Topic.nameOf).join(', '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.muted),
                ),
                trailing: Icon(Icons.chevron_right_rounded, color: p.muted),
                onTap: () => context.push('/settings/topics'),
              ),
              ListTile(
                title: const Text('Native language'),
                subtitle: Text('Vietnamese', style: TextStyle(color: p.muted)),
              ),
              // Wave 2: which side of a flashcard shows first.
              ListTile(
                title: const Text('Flashcard front side'),
                subtitle: Text('Word or meaning first', style: TextStyle(color: p.muted)),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(ref.watch(flashcardFrontProvider) == FlashcardFront.native ? 'Tiếng Việt' : 'English', style: TextStyle(fontSize: 14, color: p.muted)),
                    Icon(Icons.chevron_right_rounded, color: p.muted),
                  ],
                ),
                onTap: () => _pickFlashcardFront(context, ref),
              ),
            ]),
            section('SUBTITLES', [
              SwitchListTile(
                title: const Text('English subtitles'),
                value: prefs.showEn,
                onChanged: (v) => ref.read(playerPrefsProvider.notifier).update(prefs.copyWith(showEn: v)),
              ),
              SwitchListTile(
                title: const Text('Vietnamese subtitles'),
                value: prefs.showNative,
                onChanged: (v) => ref.read(playerPrefsProvider.notifier).update(prefs.copyWith(showNative: v)),
              ),
              SwitchListTile(
                title: const Text('Auto-pause after each sentence'),
                value: prefs.autoPause,
                onChanged: (v) => ref.read(playerPrefsProvider.notifier).update(prefs.copyWith(autoPause: v)),
              ),
              ListTile(
                title: const Text('Subtitle size'),
                trailing: SegmentedButton<double>(
                  segments: const [
                    ButtonSegment(value: 0.9, label: Text('S')),
                    ButtonSegment(value: 1.0, label: Text('M')),
                    ButtonSegment(value: 1.15, label: Text('L')),
                  ],
                  selected: {prefs.subSize},
                  showSelectedIcon: false,
                  onSelectionChanged: (v) => ref.read(playerPrefsProvider.notifier).update(prefs.copyWith(subSize: v.first)),
                ),
              ),
            ]),
            section('APP', const [AppearanceTile()]),
            // New-video notifications + Following channels (wave 2)
            section('NOTIFICATIONS', const [NotificationSettingsTiles()]),
            section('ACCOUNT', [
              if (authState.signedIn)
                ListTile(
                  title: const Text('Sign out'),
                  onTap: () async {
                    // Wave 2: send queued words/answers/streak days while the token works.
                    await flushLearnerState(ref);
                    await ref.read(authServiceProvider).signOut();
                  },
                ),
              ListTile(
                title: Text('Delete account and data', style: TextStyle(color: p.danger)),
                onTap: () => _confirmDelete(context, ref),
              ),
            ]),
            const SizedBox(height: 24),
            Center(
              child: Text('Solo Tube · preview build', style: TextStyle(fontSize: 12, color: p.muted)),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickLevel(BuildContext context, WidgetRef ref) async {
    final cur = ref.read(profileProvider).level.round();
    final picked = await showModalBottomSheet<int>(
      context: context,
      builder: (ctx) {
        final p = ctx.pal;
        return Container(
          decoration: BoxDecoration(
            color: p.bg,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.paddingOf(ctx).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Your level', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final l in LevelInfo.all)
                    ChoiceChip(label: Text('${l.n} · ${l.cefr}'), selected: l.n == cur, onSelected: (_) => Navigator.pop(ctx, l.n)),
                ],
              ),
            ],
          ),
        );
      },
    );
    if (picked == null) return;
    await ref.read(profileProvider.notifier).setLevel(picked.toDouble());
    await ref.read(profileProvider.notifier).syncToServer();
  }

  Future<void> _pickFlashcardFront(BuildContext context, WidgetRef ref) async {
    final cur = ref.read(flashcardFrontProvider);
    final picked = await showModalBottomSheet<FlashcardFront>(
      context: context,
      builder: (ctx) {
        final p = ctx.pal;
        return Container(
          decoration: BoxDecoration(
            color: p.bg,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: EdgeInsets.fromLTRB(8, 16, 8, 16 + MediaQuery.paddingOf(ctx).bottom),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: Text('Flashcard front side', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                ),
                for (final (v, title, sub) in [
                  (FlashcardFront.english, 'English word', 'See the word, recall the meaning'),
                  (FlashcardFront.native, 'Tiếng Việt meaning', 'See the meaning, recall the English word'),
                ])
                  ListTile(
                    title: Text(title),
                    subtitle: Text(sub, style: TextStyle(color: p.muted)),
                    trailing: v == cur ? Icon(Icons.check_rounded, color: p.accent) : null,
                    onTap: () => Navigator.pop(ctx, v),
                  ),
              ],
            ),
          ),
        );
      },
    );
    if (picked != null) await ref.read(flashcardFrontProvider.notifier).set(picked);
  }

  Future<void> _confirmDelete(BuildContext context, WidgetRef ref) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete everything?'),
        content: const Text('Your account, saved words and history will be deleted. This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete', style: TextStyle(color: ctx.pal.danger)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(repositoryProvider).deleteAccount();
    } catch (_) {}
    await ref.read(authServiceProvider).signOut().catchError((_) {});
    await ref.read(profileProvider.notifier).reset();
    ref.invalidate(savedWordsProvider);
    ref.invalidate(streakProvider);
    ref.invalidate(flashcardFrontProvider);
    ref.invalidate(playerPrefsProvider);
    ref.invalidate(themeModeProvider);
    if (context.mounted) context.go('/welcome');
  }
}
