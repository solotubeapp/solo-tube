// Clips: Follow from a clip (and its failure), the word sheet over a clip the
// learner paused, Replay from the word sheet, the app going to the background, and
// a next page that fails to load.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/features/translate/word_sheet.dart';
import 'package:solo_tube/models/clip.dart';

import 'clips_screen_test.dart' show pumpClips, threeClips;
import 'fakes.dart';

void main() {
  final follow = find.widgetWithText(FilledButton, 'Follow');

  testWidgets('Follow follows the clip\'s channel, logs it, and Following unfollows', (tester) async {
    final h = await pumpClips(tester, threeClips());
    await tester.tap(follow.first);
    await tester.pump();
    expect(h.repo.followCalls, [('UCchannel000000000000001', true)]);
    expect(h.logged.where((e) => e.$1 == 'follow').single.$2, {'clip_id': 'a'});
    expect(find.widgetWithText(FilledButton, 'Following'), findsWidgets);
    await tester.tap(find.widgetWithText(FilledButton, 'Following').first);
    await tester.pump();
    expect(h.repo.followCalls.last, ('UCchannel000000000000001', false));
    expect(h.logged.where((e) => e.$1 == 'unfollow'), hasLength(1));
  });

  testWidgets('a refused Follow goes back and says so', (tester) async {
    final repo = threeClips()..followError = Exception('offline');
    await pumpClips(tester, repo);
    await tester.tap(follow.first);
    await tester.pump();
    expect(find.text("Couldn't update. Check your connection."), findsOneWidget);
    expect(follow, findsWidgets, reason: 'still not following');
  });

  testWidgets('a word of a clip the learner paused: closing leaves it paused', (tester) async {
    final h = await pumpClips(tester, threeClips());
    final a = h.recorder.of('a');
    a.tick(22);
    await a.togglePlay(); // the learner pauses
    await tester.pump();
    await tester.tapOnText(find.textRange.ofSubstring('second'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final sheet = tester.widget<WordSheet>(find.byType(WordSheet));
    expect(sheet.resumesVideo, isFalse);
    await tester.tapAt(const Offset(20, 40));
    await tester.pump(const Duration(milliseconds: 400));
    expect(a.playing, isFalse);
  });

  testWidgets('Replay this sentence in the word sheet plays the line again', (tester) async {
    final h = await pumpClips(tester, threeClips());
    final a = h.recorder.of('a');
    a.tick(22);
    await tester.pump();
    await tester.tapOnText(find.textRange.ofSubstring('second'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle(); // the dictionary answers
    final replay = find.byTooltip('Replay this sentence', skipOffstage: false);
    await tester.ensureVisible(replay);
    await tester.pumpAndSettle();
    await tester.tap(replay);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(WordSheet), findsNothing);
    expect(a.calls.where((c) => c.startsWith('seek:')), isNotEmpty);
    expect(a.playing, isTrue);
  });

  testWidgets('the app in the background pauses the clip; back, it plays again', (tester) async {
    final h = await pumpClips(tester, threeClips());
    final a = h.recorder.of('a');
    expect(a.playing, isTrue);
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump();
    expect(a.playing, isFalse);
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump();
    expect(a.playing, isTrue);
  });

  testWidgets('a first page of one clip: swiping to the end loads the next page (it used to spin for good)', (tester) async {
    final repo = _NextPageFails(
      pages: {
        ClipTab.forYou: [
          ClipPage([makeClip('a')], '1', requestId: 'r1'),
          ClipPage([makeClip('b', videoId: 'vid00000002')], null, requestId: 'r2'),
        ],
        ClipTab.following: const [],
      },
    )..fails = false;
    final h = await pumpClips(tester, repo);
    await tester.fling(find.byType(PageView), const Offset(0, -600), 2000);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(repo.feedCalls.map((c) => c.$2), [null, '1']);
    expect(h.recorder.of('b'), isNotNull, reason: 'the next clip is on screen');
  });

  testWidgets('the next page fails: "Couldn\'t load more clips" with Try again', (tester) async {
    final repo = _NextPageFails(
      pages: {
        ClipTab.forYou: [
          ClipPage([makeClip('a')], '1', requestId: 'r1'),
          ClipPage([makeClip('b', videoId: 'vid00000002')], null, requestId: 'r2'),
        ],
        ClipTab.following: const [],
      },
    );
    await pumpClips(tester, repo);
    await tester.fling(find.byType(PageView), const Offset(0, -600), 2000);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text("Couldn't load more clips"), findsOneWidget);
    repo.fails = false;
    await tester.tap(find.text('Try again'));
    await tester.pump();
    await tester.pump();
    expect(repo.feedCalls.where((c) => c.$2 == '1').length, greaterThanOrEqualTo(2));
  });
}

/// The first page loads; the next one fails while [fails].
class _NextPageFails extends FakeRepo {
  _NextPageFails({super.pages});
  bool fails = true;
  @override
  Future<ClipPage> clipsFeed(ClipTab tab, {String? cursor}) async {
    if (cursor != null && fails) {
      feedCalls.add((tab, cursor));
      throw Exception('offline');
    }
    return super.clipsFeed(tab, cursor: cursor);
  }
}
