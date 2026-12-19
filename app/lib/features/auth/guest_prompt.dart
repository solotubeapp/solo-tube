import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';

/// "Sign in to keep your words": shown the first time a guest saves something.
/// Returns without blocking: guests can always continue.
Future<void> showGuestPrompt(BuildContext context, WidgetRef ref) async {
  final auth = ref.read(authServiceProvider);
  if (!auth.current.isGuest && auth.current.signedIn) return;
  if (!auth.supportsGoogle && !auth.supportsEmail) return; // preview without sign-in
  final local = ref.read(localStoreProvider);
  if (local.settings['guest_prompt_shown'] == true) return;
  await local.mergeSettings({'guest_prompt_shown': true});
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) {
      final p = ctx.pal;
      return Container(
        decoration: BoxDecoration(
          color: p.bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        padding: EdgeInsets.fromLTRB(20, 14, 20, 20 + MediaQuery.paddingOf(ctx).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(16)),
              child: const Icon(Icons.bookmark_rounded, color: StColors.green),
            ),
            const SizedBox(height: 12),
            const Text(
              'Sign in to keep your words',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, height: 1.25),
            ),
            const SizedBox(height: 8),
            Text(
              'You’re using Solo Tube as a guest. Sign in and everything you’ve done so far (saved words, history, streak) moves to your account.',
              style: TextStyle(fontSize: 14, height: 1.5, color: p.muted),
            ),
            const SizedBox(height: 16),
            PrimaryButton(
              label: 'Sign in',
              height: 52,
              onPressed: () {
                Navigator.of(ctx).pop();
                context.push('/signin');
              },
            ),
            Center(
              child: TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                style: TextButton.styleFrom(foregroundColor: p.muted),
                child: const Text('Not now', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              ),
            ),
          ],
        ),
      );
    },
  );
}
