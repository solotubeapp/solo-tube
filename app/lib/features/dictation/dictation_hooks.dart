import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/events.dart';
import 'checker.dart';
import 'dictation_items.dart';

/// Called once for every dictation sentence the learner finishes (checks), after it
/// was counted. Logs the learning event; this is also where a finished sentence
/// counts as streak activity.
///
/// INTEGRATION (wave 2 merge): `streakProvider` lives in app/lib/core/streak.dart
/// (another agent's branch, not in this one). Wire it here, e.g.
/// `ref.read(streakProvider.notifier).recordActivity();`, so dictation keeps the
/// streak alive like watching does.
void onDictationSentenceDone(WidgetRef ref, DictationItem item, DictationResult result) {
  ref
      .read(eventsProvider)
      .log(
        'dictation_done',
        videoId: item.videoId,
        positionSec: item.start,
        props: {'cue': item.cue, 'right': result.right, 'total': result.total, 'saved_word': item.fromSavedWord},
      );
}
