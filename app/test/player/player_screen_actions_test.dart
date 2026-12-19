import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/app_frame.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/features/player/player_screen.dart';
import 'package:solo_tube/features/player/player_session.dart';
import 'package:solo_tube/features/player/subtitle_band.dart';
import 'package:solo_tube/features/translate/word_sheet.dart';
import 'package:solo_tube/models/models.dart';

import '../support/player_harness.dart';

class _Repo extends PlayerRepo {
  bool failFollow = false;
  final followCalls = <(String, bool)>[];
  List<VideoCard> relatedVideos = const [];

  @override
  Future<void> setFollow(String channelId, bool follow) async {
    followCalls.add((channelId, follow));
    if (failFollow) throw StateError('offline');
  }

  @override
  Future<List<VideoCard>> related(String id) async => relatedVideos;
}

PlayerSession _session(WidgetTester t) => (t.state(find.byType(PlayerScreen)) as dynamic).s as PlayerSession;

const _next = VideoCard(
  id: 'vid00000002',
  title: 'How bridges stand up',
  thumbnailUrl: 'https://i.ytimg.com/x.jpg',
  durationSec: 125,
  publishedAt: null,
  level: 5,
  topicIds: [1],
  channel: ChannelRef(id: 'ch2', title: 'Practical Engineering', thumbnailUrl: ''),
);

void main() {
  tearDown(() {
    AppFrame.fullWindow.reset();
    AppFrame.modals.reset();
  });

  testWidgets('Follow: on at once, then saved; a failure turns it back with a message', (t) async {
    final repo = _Repo();
    final h = await pumpPlayer(t, repo: repo);
    await h.at(5);
    await t.tap(find.text('Follow'));
    await t.pump();
    expect(find.text('Following'), findsOneWidget);
    expect(repo.followCalls, [('ch1', true)]);

    repo.failFollow = true;
    await t.tap(find.text('Following'));
    await t.pump();
    await t.pump();
    expect(repo.followCalls.last, ('ch1', false));
    expect(find.text('Following'), findsOneWidget, reason: 'turned back');
    expect(find.text("Couldn't update. Check your connection."), findsOneWidget);
    await closePlayer(t);
  });

  testWidgets('the channel row opens the channel page', (t) async {
    final h = await pumpPlayer(t);
    await h.at(5);
    await t.tap(find.byKey(const ValueKey('player-channel')));
    expect(h.router.canPop(), isFalse);
    await t.pumpAndSettle();
    expect(find.text('route:channel ch1'), findsOneWidget);
    await closePlayer(t);
  });

  testWidgets('Up next lists related videos; one opens in place of this one', (t) async {
    final repo = _Repo()..relatedVideos = const [_next];
    final h = await pumpPlayer(t, repo: repo);
    await h.at(5);
    await t.scrollUntilVisible(find.text('How bridges stand up'), 200, scrollable: find.byType(Scrollable).last);
    expect(find.text('UP NEXT'), findsOneWidget);
    expect(find.text('Practical Engineering · 2:05'), findsOneWidget);
    await t.tap(find.text('How bridges stand up'));
    await t.pump();
    await t.pump();
    expect(h.router.routerDelegate.currentConfiguration.uri.path, '/watch/vid00000002');
    await closePlayer(t);
    await t.pump(const Duration(seconds: 31)); // the second player's wait for YouTube
  });

  testWidgets('subtitle and auto-pause chips change the saved player preferences', (t) async {
    await pumpPlayer(t);
    final c = ProviderScope.containerOf(t.element(find.byType(PlayerScreen)));
    final before = c.read(playerPrefsProvider);
    await t.tap(find.bySemanticsLabel('English subtitles'));
    await t.pump();
    expect(c.read(playerPrefsProvider).showEn, !before.showEn);
    await t.tap(find.bySemanticsLabel('Vietnamese subtitles'));
    await t.pump();
    expect(c.read(playerPrefsProvider).showNative, !before.showNative);
    await t.tap(find.bySemanticsLabel('Auto-pause after each sentence'));
    await t.pump();
    expect(c.read(playerPrefsProvider).autoPause, !before.autoPause);
    expect(_session(t).rules.autoPause, !before.autoPause);
    await closePlayer(t);
  });

  testWidgets('dragging the timeline seeks where it is let go', (t) async {
    await pumpPlayer(t);
    final slider = find.byType(Slider).first;
    final r = t.getRect(slider);
    await t.dragFrom(Offset(r.left + 10, r.center.dy), Offset(r.width / 2 - 10, 0));
    await t.pump();
    expect(_session(t).position, closeTo(150, 20));
    await closePlayer(t);
  });

  testWidgets('a double tap on the right skips ahead 5 s and says so', (t) async {
    await pumpPlayer(t);
    final s = _session(t);
    await s.seekTo(20);
    final video = t.getRect(find.byType(PlayerScreen)).topRight + const Offset(-40, 80);
    await t.tapAt(video);
    await t.pump(const Duration(milliseconds: 50));
    await t.tapAt(video);
    await t.pump();
    expect(find.text('+5s'), findsOneWidget);
    expect(s.position, 25);
    await t.pump(const Duration(milliseconds: 700));
    expect(find.text('+5s'), findsNothing);
    await closePlayer(t);
  });

  testWidgets('the word sheet\'s replay plays the sentence again from its start', (t) async {
    final h = await pumpPlayer(t);
    await h.at(5);
    final band = find.byWidgetPredicate((w) => w is BilingualLine && w.key == null && !w.overlay);
    final text = find.descendant(of: band, matching: find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().contains('monumental')));
    final p = t.renderObject<RenderParagraph>(text.first);
    final start = p.text.toPlainText().indexOf('monumental');
    final boxes = p.getBoxesForSelection(TextSelection(baseOffset: start, extentOffset: start + 10));
    await t.tapAt(p.localToGlobal(boxes.first.toRect().center));
    await t.pumpAndSettle();
    expect(find.byType(WordSheet), findsOneWidget);
    await t.tap(find.byTooltip('Replay this sentence'));
    await t.pumpAndSettle();
    expect(find.byType(WordSheet), findsNothing);
    expect(_session(t).position, 4);
    expect(h.page.scripts.last, contains('playVideo'));
    await closePlayer(t);
  });
}
