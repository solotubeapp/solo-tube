import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/colors.dart';
import 'notifications_controller.dart';
import 'push_messaging.dart';
import '../../widgets/sheets.dart';

/// The notification settings rows, used in Profile and in the sheet behind the
/// Notifications screen's gear.
class NotificationSettingsTiles extends ConsumerWidget {
  const NotificationSettingsTiles({super.key, this.showChannels = true});
  final bool showChannels;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final s = ref.watch(notificationSettingsProvider);
    final permission = ref.watch(pushControllerProvider);
    final ctrl = ref.read(notificationSettingsProvider.notifier);
    final denied = s.enabled && permission == PushPermission.denied;
    return Column(
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.notifications_none_rounded),
          title: const Text('New video alerts'),
          subtitle: Text(
            denied ? 'Turned off in your phone settings' : 'From channels you follow, max 3 a day',
            style: TextStyle(color: denied ? p.danger : p.muted, fontSize: 13),
          ),
          value: s.enabled,
          onChanged: ctrl.setEnabled,
        ),
        if (denied)
          ListTile(
            leading: const Icon(Icons.settings_outlined),
            title: const Text('Allow notifications in phone settings'),
            subtitle: Text('Your phone won’t ask again, so turn them on there', style: TextStyle(color: p.muted, fontSize: 13)),
            trailing: Icon(Icons.open_in_new_rounded, color: p.muted, size: 20),
            onTap: () => ref.read(pushMessagingProvider).openSettings(),
          ),
        Divider(height: 1, color: p.border, indent: 16),
        ListTile(
          enabled: s.enabled,
          leading: const Icon(Icons.bedtime_outlined),
          title: const Text('Quiet hours'),
          subtitle: Text('Alerts only ${s.hoursLabel}', style: TextStyle(color: p.muted, fontSize: 13)),
          trailing: Icon(Icons.chevron_right_rounded, color: p.muted),
          onTap: () => pickActiveHours(context, ref),
        ),
        if (showChannels) ...[
          Divider(height: 1, color: p.border, indent: 16),
          ListTile(
            leading: const Icon(Icons.people_outline_rounded),
            title: const Text('Channels you follow'),
            subtitle: Text('Mute alerts per channel', style: TextStyle(color: p.muted, fontSize: 13)),
            trailing: Icon(Icons.chevron_right_rounded, color: p.muted),
            onTap: () => context.push('/following'),
          ),
        ],
      ],
    );
  }
}

/// Picks the hours alerts may arrive (local time). Outside them alerts wait.
Future<void> pickActiveHours(BuildContext context, WidgetRef ref) async {
  final s = ref.read(notificationSettingsProvider);
  TimeOfDay tod(int m) => TimeOfDay(hour: m ~/ 60, minute: m % 60);
  // 24-hour like the "Alerts only 8:00–22:00" row, not AM/PM (QA round 5, iPad L3).
  Future<TimeOfDay?> pick(int minutes, String help) => showTimePicker(
    context: context,
    initialTime: tod(minutes),
    helpText: help,
    builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true), child: child!),
  );
  final from = await pick(s.activeStartMin, 'ALERTS FROM');
  if (from == null || !context.mounted) return;
  final to = await pick(s.activeEndMin, 'ALERTS UNTIL');
  if (to == null) return;
  final start = from.hour * 60 + from.minute, end = to.hour * 60 + to.minute;
  await ref.read(notificationSettingsProvider.notifier).update(s.copyWith(activeStartMin: start, activeEndMin: end));
  if (context.mounted && start == end) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Same start and end: alerts can come any time.')));
  }
}

Future<void> showNotificationSettingsSheet(BuildContext context) => showAppSheet<void>(
  context: context,
  builder: (ctx) {
    final p = ctx.pal;
    return Container(
      decoration: BoxDecoration(
        color: p.bg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.fromLTRB(4, 20, 4, 12 + MediaQuery.paddingOf(ctx).bottom),
      // The switch rows draw their ink on this Material, above the sheet color.
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Text('Notification settings', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(height: 8),
            const NotificationSettingsTiles(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(
                'We only tell you when a new video already has subtitles. At most 3 a day, never during quiet hours.',
                style: TextStyle(fontSize: 13, height: 1.4, color: p.muted),
              ),
            ),
          ],
        ),
      ),
    );
  },
);
