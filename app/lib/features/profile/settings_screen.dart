import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/appearance.dart';
import '../../core/config.dart';
import '../../core/entitlements.dart';
import '../../core/providers.dart';
import '../../core/site_links.dart';
import '../../core/streak.dart';
import '../../core/words.dart';
import '../../models/level.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../notifications/notification_settings_sheet.dart'; // wave 2: notifications
import '../seasonal/seasonal_home.dart' show SeasonalSettingsTiles; // wave 3
import '../../widgets/common.dart';
import '../../widgets/sheets.dart';
import 'account_deletion.dart';
import 'appearance_tile.dart';
import 'profile_providers.dart';
import 'saved_videos.dart';
import 'video_list_screens.dart' show ProfilePageHeader;

/// Whether the Settings rows put their values under their titles: large text on a
/// narrow phone (less than 320 px of width per unit of text scale).
bool settingsRowsStacked(BuildContext context) {
  final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
  return MediaQuery.sizeOf(context).width / scale < 320;
}

/// Profile > Settings (design: Settings): account, learning, subtitles, app, notifications.
/// Moved out of Profile (wave 2, QA #10); Profile opens it from the gear.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final profile = ref.watch(profileProvider);
    final authState = ref.watch(authStateProvider).value ?? ref.read(authServiceProvider).current;
    final prefs = ref.watch(playerPrefsProvider);
    final ent = ref.watch(entitlementProvider);
    final premium = ent.isPremium;
    final info = LevelInfo.of(profile.level);

    // Large text on a narrow phone: a row's value goes under its title, so the title
    // keeps the width and wraps between words (QA round 6 Android N4: "Subscriptio/n").
    final stacked = settingsRowsStacked(context);
    final versionLabel = AppConfig.isStatic ? '$appVersionLabel · preview' : appVersionLabel;
    Widget value(String text) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!stacked) ...[Text(text, style: TextStyle(fontSize: 14, color: p.muted)), const SizedBox(width: 2)],
        Icon(Icons.chevron_right_rounded, color: p.muted),
      ],
    );
    Widget? under(String text, [String? subtitle]) {
      final lines = [?subtitle, if (stacked) text];
      if (lines.isEmpty) return null;
      return Text(lines.join('\n'), style: TextStyle(color: p.muted));
    }

    Widget section(String title, List<Widget> children) => Padding(
      padding: const EdgeInsets.only(top: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Semantics(
              header: true,
              child: Text(
                title,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 0.5, color: p.muted),
              ),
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

    final subtitleDefaults = [if (prefs.showEn) 'EN', if (prefs.showNative) 'VI'];
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const ProfilePageHeader('Settings'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                children: [
                  section('ACCOUNT', [
                    if (authState.signedIn)
                      ListTile(
                        leading: const Icon(Icons.person_outline_rounded),
                        title: Text(authState.email ?? authState.displayName ?? 'Signed in', maxLines: 1, overflow: TextOverflow.ellipsis),
                      )
                    else
                      ListTile(
                        leading: const Icon(Icons.person_outline_rounded),
                        title: const Text('Sign in'),
                        subtitle: Text('Keep your words, streak and history on every device', style: TextStyle(color: p.muted)),
                        trailing: Icon(Icons.chevron_right_rounded, color: p.muted),
                        onTap: () => context.push('/signin'),
                      ),
                    ListTile(
                      leading: const Icon(Icons.workspace_premium_outlined),
                      title: const Text('Subscription'),
                      subtitle: under(premium ? 'Premium' : 'Free'),
                      trailing: value(premium ? 'Premium' : 'Free'),
                      onTap: () => showPremium(context, feature: 'Choosing a plan'),
                    ),
                    // Wave 3: the devices using the account's Premium (max 3).
                    ListTile(
                      key: const ValueKey('settings-devices'),
                      leading: const Icon(Icons.devices_rounded),
                      title: const Text('Devices'),
                      subtitle: under(ent.hasAccountPremium ? (premium ? 'Premium here' : 'Not on this device') : 'All devices'),
                      trailing: value(ent.hasAccountPremium ? (premium ? 'Premium here' : 'Not on this device') : 'All devices'),
                      onTap: () => context.push('/settings/devices'),
                    ),
                    // Developer switch: debug builds only, never in a release build.
                    if (kDebugMode)
                      SwitchListTile(
                        key: const ValueKey('dev-premium'),
                        secondary: const Icon(Icons.bug_report_outlined),
                        title: const Text('Dev Premium (debug)'),
                        value: ref.read(localStoreProvider).settings['dev_premium'] == true,
                        onChanged: (v) => ref.read(entitlementProvider.notifier).setDevPremium(v),
                      ),
                  ]),
                  section('LEARNING', [
                    ListTile(
                      leading: const Icon(Icons.language_rounded),
                      title: const Text('Native language'),
                      subtitle: under('Tiếng Việt'),
                      trailing: stacked ? null : Text('Tiếng Việt', style: TextStyle(fontSize: 14, color: p.muted)),
                    ),
                    ListTile(
                      leading: const Icon(Icons.signal_cellular_alt_rounded),
                      title: const Text('English level'),
                      subtitle: under('${profile.level.round()} · ${info.cefr}'),
                      trailing: value('${profile.level.round()} · ${info.cefr}'),
                      onTap: () => _pickLevel(context, ref),
                    ),
                    ListTile(
                      leading: const Icon(Icons.auto_awesome_outlined),
                      title: const Text('Topics'),
                      subtitle: Text(
                        profile.topics.map(Topic.nameOf).join(', '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.muted),
                      ),
                      trailing: value(stacked ? '' : '${profile.topics.length} selected'),
                      onTap: () => context.push('/settings/topics'),
                    ),
                    // Wave 2: which side of a flashcard shows first.
                    ListTile(
                      leading: const Icon(Icons.filter_none_rounded),
                      title: const Text('Flashcard front side'),
                      subtitle: under(ref.watch(flashcardFrontProvider) == FlashcardFront.native ? 'Tiếng Việt' : 'English', 'Word or meaning first'),
                      trailing: value(ref.watch(flashcardFrontProvider) == FlashcardFront.native ? 'Tiếng Việt' : 'English'),
                      onTap: () => _pickFlashcardFront(context, ref),
                    ),
                  ]),
                  section('SUBTITLE DEFAULTS · ${subtitleDefaults.isEmpty ? 'OFF' : subtitleDefaults.join(' + ')}', [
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
                    // S / M / L go under the label when they don't fit beside it.
                    Builder(
                      builder: (context) {
                        final sizes = SegmentedButton<double>(
                          segments: const [
                            ButtonSegment(value: 0.9, label: Text('S')),
                            ButtonSegment(value: 1.0, label: Text('M')),
                            ButtonSegment(value: 1.15, label: Text('L')),
                          ],
                          selected: {prefs.subSize},
                          showSelectedIcon: false,
                          onSelectionChanged: (v) => ref.read(playerPrefsProvider.notifier).update(prefs.copyWith(subSize: v.first)),
                        );
                        return ListTile(
                          title: const Text('Subtitle size'),
                          subtitle: stacked ? Padding(padding: const EdgeInsets.only(top: 8), child: Align(alignment: Alignment.centerLeft, child: sizes)) : null,
                          trailing: stacked ? null : sizes,
                        );
                      },
                    ),
                  ]),
                  section('APP', const [AppearanceTile(), SeasonalSettingsTiles()]), // wave 3: seasonal themes
                  // New-video notifications + Following channels (wave 2)
                  section('NOTIFICATIONS', const [NotificationSettingsTiles()]),
                  section('DATA', [
                    if (authState.signedIn)
                      ListTile(
                        title: const Text('Sign out'),
                        onTap: () async {
                          // Wave 2: send queued words/answers/streak days while the token works.
                          await flushLearnerState(ref);
                          await ref.read(authServiceProvider).signOut();
                        },
                      ),
                    Semantics(
                      button: true,
                      child: ListTile(
                        key: const ValueKey('settings-delete-account'),
                        title: Text('Delete account and data', style: TextStyle(color: p.danger)),
                        onTap: () => _confirmDelete(context, ref),
                      ),
                    ),
                  ]),
                  // Review #9: the documents the learner agreed to, and a way to reach us.
                  section('ABOUT', [
                    for (final (key, icon, label, path) in [
                      ('settings-terms', Icons.description_outlined, 'Terms of Service', SitePages.terms),
                      ('settings-privacy', Icons.privacy_tip_outlined, 'Privacy Policy', SitePages.privacy),
                      ('settings-support', Icons.support_agent_rounded, 'Contact support', SitePages.support),
                    ])
                      Semantics(
                        button: true,
                        link: true,
                        child: ListTile(
                          key: ValueKey(key),
                          leading: Icon(icon),
                          title: Text(label),
                          trailing: Icon(Icons.open_in_new_rounded, size: 18, color: p.muted),
                          onTap: () => openSite(path),
                        ),
                      ),
                    ListTile(
                      key: const ValueKey('settings-version'),
                      leading: const Icon(Icons.info_outline_rounded),
                      title: const Text('Version'),
                      // Under the title when large text would squeeze it (QA round 7 Android L5).
                      subtitle: under(versionLabel),
                      trailing: stacked ? null : Text(versionLabel, style: TextStyle(fontSize: 14, color: p.muted)),
                    ),
                  ]),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickLevel(BuildContext context, WidgetRef ref) async {
    final cur = ref.read(profileProvider).level.round();
    final picked = await showModalBottomSheet<int>(
      useRootNavigator: true, // over the tab bar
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
                  // One choice of ten: radio buttons for screen readers, not the
                  // checkboxes a ChoiceChip reads as on the web (QA round 5).
                  for (final l in LevelInfo.all)
                    ChoiceSemantics(
                      selected: l.n == cur,
                      label: '${l.n} · ${l.cefr}',
                      onTap: () => Navigator.pop(ctx, l.n),
                      child: ExcludeSemantics(
                        child: ChoiceChip(label: Text('${l.n} · ${l.cefr}'), selected: l.n == cur, onSelected: (_) => Navigator.pop(ctx, l.n)),
                      ),
                    ),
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
      useRootNavigator: true, // over the tab bar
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
    final sub = ref.read(entitlementProvider).subscription;
    // Sign in with Apple accounts confirm with Apple first (guideline 5.1.1(v)).
    final deletion = AccountDeletion(ref.read(repositoryProvider), ref.read(authServiceProvider));
    // The account is gone only once the server says so: until then the learner
    // stays signed in, with their data, and can try again (review #3).
    final deleted = await showConfirmSheet(
      context: context,
      title: 'Delete everything?',
      body:
          'Your account, saved words and history will be deleted. This cannot be undone.'
          '${sub?.autoRenew == true ? '\n\nYour Premium subscription is billed by ${sub!.storeName}: cancel it there too, or it keeps renewing.' : ''}',
      confirmLabel: 'Delete account',
      destructive: true,
      confirmKey: const ValueKey('delete-account-confirm'),
      action: deletion.run,
      errorText: AccountDeletion.errorText,
    );
    if (!deleted) return;
    await ref.read(authServiceProvider).signOut().catchError((_) {});
    await ref.read(profileProvider.notifier).reset();
    await ref.read(entitlementProvider.notifier).reset();
    ref.invalidate(savedWordsProvider);
    ref.invalidate(streakProvider);
    ref.invalidate(flashcardFrontProvider);
    ref.invalidate(playerPrefsProvider);
    ref.invalidate(themeModeProvider);
    ref.invalidate(savedVideosProvider);
    ref.invalidate(serverWatchTimeProvider);
    if (context.mounted) context.go('/welcome');
  }
}
