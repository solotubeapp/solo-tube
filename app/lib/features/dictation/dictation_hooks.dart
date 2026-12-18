import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/events.dart';
import '../../core/streak.dart';
import 'checker.dart';
import 'dictation_items.dart';

/// Called once for every dictation sentence the learner finishes (checks), after it
/// was counted. Logs the learning event; this is also where a finished sentence
/// counts as streak activity.
///
void onDictationSentenceDone(WidgetRef ref, DictationItem item, DictationResult result) {
  ref.read(streakProvider.notifier).recordActivity(ActivityKind.dictation);
  ref
      .read(eventsProvider)
      .log(
        'dictation_done',
        videoId: item.videoId,
        positionSec: item.start,
        props: {'cue': item.cue, 'right': result.right, 'total': result.total, 'saved_word': item.fromSavedWord},
      );
}
