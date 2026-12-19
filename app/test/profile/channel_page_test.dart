import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/repository.dart' show NotFoundException;
import 'package:solo_tube/features/channels/channel_screen.dart';
import 'package:solo_tube/features/profile/saved_videos.dart';
import 'package:solo_tube/models/clip.dart';
import 'package:solo_tube/models/discover_models.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/models/profile_models.dart';
import 'package:solo_tube/theme/app_theme.dart';

import '../clips/fakes.dart' show makeClip;
import '../discover/fakes.dart';
import '../support/harness.dart' show loadFonts;

const cityId = 'UCaaaaaaaaaaaaaaaaaaaaaa';

class ChannelRepo extends FakeRepo {
  String description = 'Budget travel and everyday life in big cities, told slowly and clearly.';
  int learners = 12400;
  List<ChannelWord> words = const [ChannelWord('budget', 'ngân sách'), ChannelWord('commute', 'đi lại'), ChannelWord('fare', '')];
  List<Clip> clips = [makeClip('k1', videoId: 'aaaaaaaaaaa', start: 42, channel: cityId), makeClip('k2', videoId: 'aaaaaaaaaaa', start: 90, channel: cityId)];
  final wordCalls = <String>[];

  @override
  Future<ChannelSummary> channel(String id) async => ChannelSummary(
    id: cityId,
    title: 'City Diaries',
    thumbnailUrl: '',
    videoCount: 86,
    levelMin: 5,
    levelMax: 7,
    topicId: 5,
    description: description,
    subscriberCount: 99000,
    learnerCount: learners,
  );

  @override
  Future<FeedPage> channelVideos(String id, {ChannelSort sort = ChannelSort.latest, String? cursor}) async =>
      FeedPage([card('aaaaaaaaaaa', title: 'I tried living on \$10 a day in London')], null);

  @override
  Future<List<ChannelWord>> channelWords(String channelId, {int limit = 6}) async {
    wordCalls.add(channelId);
    return words;
  }

  @override
  Future<ClipPage> channelClips(String channelId, {String? cursor}) async => ClipPage(clips, null);
}

class MissingChannelRepo extends ChannelRepo {
  int calls = 0;
  @override
  Future<ChannelSummary> channel(String id) async {
    calls++;
    throw const NotFoundException();
  }
}

Future<ProviderContainer> _pump(WidgetTester t, ChannelRepo repo) async {
  await t.runAsync(loadFonts);
  final store = await memoryStore({'level': 5.0});
  final c = ProviderContainer(
    overrides: [localStoreProvider.overrideWithValue(store), repositoryProvider.overrideWithValue(repo), authServiceProvider.overrideWithValue(FakeAuth())],
  );
  addTearDown(c.dispose);
  final router = GoRouter(
    initialLocation: '/home',
    routes: [
      GoRoute(
        path: '/home',
        builder: (_, _) => const Scaffold(body: Text('HOME')),
      ),
      GoRoute(
        path: '/channel/:id',
        builder: (_, s) => ChannelScreen(channelId: s.pathParameters['id']!),
      ),
      GoRoute(
        path: '/watch/:id',
        builder: (_, s) => Scaffold(body: Text('WATCH ${s.pathParameters['id']} t=${s.uri.queryParameters['t']}')),
      ),
    ],
  );
  addTearDown(router.dispose);
  t.view.physicalSize = const Size(390 * 3, 844 * 3);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(theme: buildTheme(Brightness.dark), routerConfig: router),
    ),
  );
  router.push('/channel/$cityId');
  await t.pumpAndSettle();
  return c;
}

void main() {
  testWidgets('an unknown channel link says so at once, with Back and Go to Home (QA round 4 #5)', (tester) async {
    final repo = MissingChannelRepo();
    await _pump(tester, repo);
    expect(find.text('Channel not found'), findsOneWidget);
    expect(repo.calls, 1, reason: 'a missing channel is not retried');
    expect(find.byTooltip('Back'), findsOneWidget);
    await tester.tap(find.text('Go to Home'));
    await tester.pumpAndSettle();
    expect(find.text('HOME'), findsOneWidget);
  });

  testWidgets('channel page: description, learners, words you will hear, Videos and Clips tabs', (tester) async {
    final repo = ChannelRepo();
    await _pump(tester, repo);
    expect(find.text('B1–B2 · 86 videos · 12.4K learners'), findsOneWidget);
    expect(find.textContaining('Budget travel and everyday life'), findsOneWidget);
    expect(find.text("Words you'll hear often here"), findsOneWidget);
    expect(find.textContaining('ngân sách'), findsOneWidget);
    expect(find.textContaining('fare'), findsOneWidget);
    expect(repo.wordCalls, [cityId]);
    expect(find.text('Latest'), findsOneWidget);
    expect(find.text('Easiest first'), findsOneWidget);
    expect(find.text(r'I tried living on $10 a day in London'), findsOneWidget);

    await tester.tap(find.text('Clips'));
    await tester.pumpAndSettle();
    expect(find.text('Clip k1'), findsOneWidget);
    expect(find.text('Clip k2'), findsOneWidget);
    expect(find.text(r'I tried living on $10 a day in London'), findsNothing);
    await tester.ensureVisible(find.text('Clip k2'));
    await tester.tap(find.text('Clip k2'));
    await tester.pumpAndSettle();
    expect(find.text('WATCH aaaaaaaaaaa t=90.0'), findsOneWidget);
  });

  testWidgets('a channel without a description or words: an about line, no words card', (tester) async {
    final repo = ChannelRepo()
      ..description = ''
      ..words = const []
      ..learners = 0;
    await _pump(tester, repo);
    expect(find.text('B1–B2 · 86 videos · 99K subscribers'), findsOneWidget);
    expect(find.text('Travel videos in B1–B2 English, with English and Vietnamese subtitles.'), findsOneWidget);
    expect(find.text("Words you'll hear often here"), findsNothing);
  });

  testWidgets('an initialism stored lower-case shows in capitals on its chip', (tester) async {
    final repo = ChannelRepo()..words = const [ChannelWord('gdp', 'tổng sản phẩm quốc nội'), ChannelWord('budget', 'ngân sách')];
    await _pump(tester, repo);
    expect(find.textContaining('GDP'), findsOneWidget);
    expect(find.textContaining('gdp'), findsNothing);
    expect(find.textContaining('budget'), findsOneWidget);
  });

  testWidgets('the words are fetched again when the level changes', (tester) async {
    final repo = ChannelRepo();
    final c = await _pump(tester, repo);
    await c.read(profileProvider.notifier).setLevel(3);
    await tester.pumpAndSettle();
    expect(repo.wordCalls, [cityId, cityId]);
  });

  testWidgets('video menu on a channel page: Save for later, no "Go to channel"', (tester) async {
    final c = await _pump(tester, ChannelRepo());
    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Go to'), findsNothing);
    await tester.tap(find.text('Save for later'));
    await tester.pumpAndSettle();
    expect(find.text('Saved for later'), findsOneWidget);
    expect([for (final v in c.read(savedVideosProvider)) v.video.id], ['aaaaaaaaaaa']);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('Saved for later'), findsNothing, reason: 'goes away by itself (QA round 5 M3)');
    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    expect(find.text('Remove from Saved videos'), findsOneWidget);
  });

  testWidgets('videos that failed to load come back on a pull, as the message says', (tester) async {
    final repo = _PagedChannelRepo()..videosFail = true;
    await _pump(tester, repo);
    expect(find.text("Can't load videos. Pull to try again."), findsOneWidget);
    repo.videosFail = false;
    await tester.fling(find.byType(ListView), const Offset(0, 400), 1500);
    await tester.pumpAndSettle();
    expect(find.text('Video one'), findsOneWidget);
  });

  testWidgets('a short first page of videos or clips loads the rest, without repeats', (tester) async {
    final repo = _PagedChannelRepo();
    await _pump(tester, repo);
    expect(find.text('Video one'), findsOneWidget);
    expect(find.text('Video two'), findsOneWidget);
    expect(repo.videoCursors, [null, '1']);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.tap(find.text('Clips'));
    await tester.pumpAndSettle();
    expect(repo.clipCursors, [null, '1']);
    expect(find.text('Clip k1'), findsOneWidget);
    await tester.ensureVisible(find.text('Clip k3'));
    expect(find.text('Clip k3'), findsOneWidget);

    // A pull on the Clips tab loads the clips again from the first page.
    await tester.drag(find.byType(ListView), const Offset(0, 2000)); // back to the top and past it
    await tester.pumpAndSettle();
    expect(repo.clipCursors, [null, '1', null, '1']);
  });
}

/// Videos and clips in two pages each; the second repeats the first's last item.
class _PagedChannelRepo extends ChannelRepo {
  bool videosFail = false;
  final videoCursors = <String?>[], clipCursors = <String?>[];

  @override
  Future<FeedPage> channelVideos(String id, {ChannelSort sort = ChannelSort.latest, String? cursor}) async {
    videoCursors.add(cursor);
    if (videosFail) throw Exception('offline');
    return cursor == null
        ? FeedPage([card('vidone00000', title: 'Video one')], '1')
        : FeedPage([card('vidone00000', title: 'Video one'), card('vidtwo00000', title: 'Video two')], null);
  }

  @override
  Future<ClipPage> channelClips(String channelId, {String? cursor}) async {
    clipCursors.add(cursor);
    final k1 = makeClip('k1', channel: cityId), k3 = makeClip('k3', channel: cityId);
    return cursor == null ? ClipPage([k1], '1') : ClipPage([k1, k3], null);
  }
}
