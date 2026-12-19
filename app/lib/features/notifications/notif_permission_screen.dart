import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/logo.dart';
import '../../widgets/snack_bars.dart';
import 'notifications_controller.dart';
import 'push_messaging.dart';
import '../../widgets/nav.dart';

/// Our own pre-permission screen (design: NotifPermission), shown before the system
/// prompt the first time the learner follows a channel. The system prompt can only be
/// shown once, so it appears only after the learner says yes here.
class NotifPermissionScreen extends ConsumerStatefulWidget {
  const NotifPermissionScreen({super.key, this.channelTitle});
  final String? channelTitle;

  @override
  ConsumerState<NotifPermissionScreen> createState() => _NotifPermissionScreenState();
}

class _NotifPermissionScreenState extends ConsumerState<NotifPermissionScreen> {
  bool _busy = false;

  void _close() => popOrGo(context, '/home');

  Future<void> _turnOn() async {
    setState(() => _busy = true);
    final ok = await ref.read(pushControllerProvider.notifier).requestAndRegister();
    final settings = ref.read(notificationSettingsProvider);
    if (ok && !settings.enabled) await ref.read(notificationSettingsProvider.notifier).update(settings.copyWith(enabled: true));
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      HapticFeedback.mediumImpact();
    } else {
      // The system stops asking after a refusal (twice on Android): offer its settings.
      final push = ref.read(pushMessagingProvider);
      // Shown as this screen closes: it stays on the page underneath, for a while.
      const off = Text('Notifications are off. You can turn them on in your phone settings.');
      ScaffoldMessenger.of(context).showSnackBar(
        push.supported
            ? actionSnackBar(context, content: off, action: SnackBarAction(label: 'Settings', onPressed: push.openSettings))
            : const SnackBar(content: off),
      );
    }
    _close();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final supported = ref.watch(pushMessagingProvider).supported;
    final channel = (widget.channelTitle?.isNotEmpty ?? false) ? widget.channelTitle! : 'City Diaries';
    final lang = ref.watch(profileProvider.select((s) => s.nativeLang)).toUpperCase();
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Spacer(),
              Center(
                child: Container(
                  width: 300,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.4), blurRadius: 40, offset: const Offset(0, 20))],
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const AppLogo(size: 28),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'Solo Tube',
                                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.text),
                                  ),
                                ),
                                Text('now', style: TextStyle(fontSize: 12, color: p.muted)),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '$channel posted a new video',
                              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.35),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '“A week of eating in Tokyo on a budget” · EN + $lang subtitles ready',
                              style: TextStyle(fontSize: 13, color: p.muted, height: 1.35),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 34),
              const Text(
                'Know when your channels post',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 26, height: 1.2, fontWeight: FontWeight.w800, letterSpacing: -0.5),
              ),
              const SizedBox(height: 10),
              Text(
                supported
                    ? 'We only tell you when a new video already has subtitles. At most 3 a day, never at night.'
                    : 'Alerts come with the Solo Tube app: only when a new video already has subtitles, at most 3 a day, never at night. '
                          'In this preview, new videos show up under the bell on Home.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 15, height: 1.5, color: p.muted),
              ),
              const Spacer(),
              if (supported) ...[
                PrimaryButton(label: 'Turn on notifications', height: 54, loading: _busy, onPressed: _turnOn),
                const SizedBox(height: 10),
                Center(
                  child: TextButton(
                    onPressed: _busy ? null : _close,
                    child: Text(
                      'Maybe later',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.muted),
                    ),
                  ),
                ),
              ] else
                PrimaryButton(label: 'Got it', height: 54, onPressed: _close),
            ],
          ),
        ),
      ),
    );
  }
}
