import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/features/channels/channel_widgets.dart';
import 'package:solo_tube/models/clip.dart';
import 'package:solo_tube/models/discover_models.dart';
import 'package:solo_tube/models/models.dart';

import 'fakes.dart';
import 'screens_test.dart' show ScreensRepo, cityId, loadInter, pump;

/// A channel page whose loads and follows can fail.
class _Repo extends ScreensRepo {
  bool channelFails = false, videosFail = false, clipsFail = false, followFails = false, muteFails = false;
  List<Clip> clips = const [];
  final videoCursors = <String?>[];

  @override
  Future<ChannelSummary> channel(String id) async {
    if (channelFails) throw Exception('offline');
    return const ChannelSummary(id: cityId, title: 'City Diaries', thumbnailUrl: '', videoCount: 2, levelMin: 4, levelMax: 6, following: true);
  }

  @override
  Future<FeedPage> channelVideos(String id, {ChannelSort sort = ChannelSort.latest, String? cursor}) async {
    if (videosFail) throw Exception('offline');
    videoCursors.add(cursor);
    if (cursor == null) return FeedPage([for (var i = 0; i < 10; i++) card('a${'$i'.padLeft(10, '0')}', title: 'Walk $i')], 'next');
    return FeedPage([card('a0000000000', title: 'Walk 0'), card('b0000000000', title: 'Older walk')], null);
  }

  @override
  Future<ClipPage> channelClips(String channelId, {String? cursor}) async {
    if (clipsFail) throw Exception('offline');
    return ClipPage(clips, null);
  }

  @override
  Future<void> setFollow(String channelId, bool follow) async {
    if (followFails) throw Exception('offline');
    return super.setFollow(channelId, follow);
  }

  @override
  Future<void> setChannelMuted(String channelId, bool muted) async {
    if (muteFails) throw Exception('offline');
    return super.setChannelMuted(channelId, muted);
  }
}

void main() {
  setUpAll(loadInter);

  test('compact counts', () {
    expect(compactCount(999), '999');
    expect(compactCount(1000), '1K');
    expect(compactCount(12400), '12.4K');
    expect(compactCount(123456), '123K');
    expect(compactCount(1200000), '1.2M');
  });

  testWidgets('a channel that fails to load offers to try again', (t) async {
    final repo = _Repo()..channelFails = true;
    await pump(t, '/channel/$cityId', repo);
    expect(find.text('Try again'), findsOneWidget);
    repo.channelFails = false;
    await t.tap(find.text('Try again'));
    await t.pumpAndSettle();
    expect(find.text('City Diaries'), findsWidgets);
  });

  testWidgets('videos that fail to load say so', (t) async {
    final repo = _Repo()..videosFail = true;
    await pump(t, '/channel/$cityId', repo);
    expect(find.text("Can't load videos. Pull to try again."), findsOneWidget);
  });

  testWidgets('scrolling near the end loads more videos, without duplicates', (t) async {
    final repo = _Repo();
    await pump(t, '/channel/$cityId', repo);
    await t.fling(find.byType(Scrollable).first, const Offset(0, -3000), 3000);
    await t.pumpAndSettle();
    expect(repo.videoCursors, [null, 'next']);
    await t.scrollUntilVisible(find.text('Older walk'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.text('Older walk'), findsOneWidget);
  });

  testWidgets('clips tab: empty, or an error', (t) async {
    final repo = _Repo();
    await pump(t, '/channel/$cityId', repo);
    await t.tap(find.text('Clips'));
    await t.pumpAndSettle();
    expect(find.text('No clips from this channel yet.'), findsOneWidget);

    final failing = _Repo()..clipsFail = true;
    await pump(t, '/channel/$cityId', failing);
    await t.tap(find.text('Clips'));
    await t.pumpAndSettle();
    expect(find.text("Can't load clips. Try again in a moment."), findsOneWidget);
  });

  testWidgets('a follow or mute that fails says so', (t) async {
    final repo = _Repo()
      ..followFails = true
      ..muteFails = true;
    await pump(t, '/channel/$cityId', repo);
    await t.tap(find.bySemanticsLabel(RegExp('Mute alerts for City Diaries')));
    await t.pumpAndSettle();
    expect(find.text("Couldn't update. Check your connection."), findsOneWidget);
    ScaffoldMessenger.of(t.element(find.byType(Scaffold).last)).removeCurrentSnackBar();
    await t.pumpAndSettle();
    await t.tap(find.text('Following').first);
    await t.pumpAndSettle();
    expect(find.text("Couldn't update. Check your connection."), findsOneWidget);
  });

  testWidgets('muting confirms with a message', (t) async {
    final repo = _Repo();
    await pump(t, '/channel/$cityId', repo);
    await t.tap(find.bySemanticsLabel(RegExp('Mute alerts for City Diaries')));
    await t.pumpAndSettle();
    expect(find.text('Alerts muted for City Diaries'), findsOneWidget);
    expect(repo.muted[cityId], isTrue);
  });

  testWidgets('back from a channel opened as a link goes Home', (t) async {
    await pump(t, '/channel/$cityId', _Repo(), link: true);
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();
    expect(find.text('HOME'), findsOneWidget);
  });

  group('suggest a channel', () {
    Future<void> openSheet(WidgetTester t) async {
      final repo = ScreensRepo()..onSearch = (q, f, topic, cur) => const SearchResult();
      await pump(t, '/search?q=zzzz', repo, link: true);
      await t.tap(find.text('Suggest a channel'));
      await t.pumpAndSettle();
    }

    testWidgets('sending needs some text; sent: thanks', (t) async {
      await openSheet(t);
      expect(find.text('Paste a YouTube channel link or name. We review every suggestion.'), findsOneWidget);
      await t.tap(find.text('Send suggestion'));
      await t.pumpAndSettle();
      expect(find.text('Send suggestion'), findsOneWidget, reason: 'disabled while empty');
      await t.enterText(find.byType(TextField).last, '@citydiaries');
      await t.pump();
      await t.tap(find.text('Send suggestion'));
      await t.pumpAndSettle();
      expect(find.text("Thanks! We'll take a look."), findsOneWidget);
    });

    // Bug fixed: the sheet's controller was disposed as soon as the sheet was popped,
    // while its text field was still drawn during the closing animation.
    testWidgets('the keyboard\'s send works too; an empty submit closes without thanks', (t) async {
      await openSheet(t);
      await t.enterText(find.byType(TextField).last, '   ');
      await t.testTextInput.receiveAction(TextInputAction.send);
      await t.pumpAndSettle();
      expect(find.text("Thanks! We'll take a look."), findsNothing);
      expect(find.text('Send suggestion'), findsNothing);
      expect(t.takeException(), isNull);

      await t.tap(find.text('Suggest a channel'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).last, '@citydiaries');
      await t.testTextInput.receiveAction(TextInputAction.send);
      await t.pumpAndSettle();
      expect(find.text("Thanks! We'll take a look."), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  });
}
