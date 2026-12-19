import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/sheets.dart';

/// Asks, on Home, a learner whose topics lost a retired one (TV Shows) and now
/// number fewer than three to pick again ([LocalStore.shouldAskToRepickTopics]);
/// "Pick topics" opens the Settings topic picker.
///
/// It stops asking once the learner has answered: saving new topics (which ends
/// the need) or "Not now". Closing the sheet, or leaving the picker without
/// saving, asks again on the app's next start (QA round 7 Android M2: the flag
/// was set as soon as it showed, so picks lost on Back were never asked for
/// again). At most once per start, so Home never nags.
Future<void> maybeAskToRepickTopics(BuildContext context, WidgetRef ref) async {
  final local = ref.read(localStoreProvider);
  if (!local.shouldAskToRepickTopics || _askedThisRun[local] == true) return;
  _askedThisRun[local] = true;
  final left = ref.read(profileProvider).topics.length;
  final pick = await showAppSheet<bool>(
    context: context,
    builder: (context) {
      final p = context.pal;
      return SheetSurface(
        key: const ValueKey('topics-repick-sheet'),
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Pick your topics again', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, height: 1.25, color: p.text)),
            const SizedBox(height: 8),
            Text(
              'TV Shows is no longer a topic, so ${left == 0 ? 'none of your topics are' : left == 1 ? 'only 1 of your topics is' : 'only $left of your topics are'} left. '
              'Pick at least 3 so For You matches what you like.',
              style: TextStyle(fontSize: 15, height: 1.45, color: p.muted),
            ),
            const SizedBox(height: 22),
            PrimaryButton(label: 'Pick topics', height: 52, onPressed: () => Navigator.of(context).pop(true)),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48), foregroundColor: p.text),
              child: const Text('Not now', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
          ],
        ),
      );
    },
  );
  if (pick == false) await local.setAskedToRepickTopics();
  if (pick == true && context.mounted) await context.push('/settings/topics');
}

/// Whether this run of the app (this store) has asked already.
final _askedThisRun = Expando<bool>('topics-repick-asked');
