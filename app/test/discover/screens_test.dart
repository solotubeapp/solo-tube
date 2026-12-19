import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/channels/channel_screen.dart';
import 'package:solo_tube/features/channels/channel_widgets.dart';
import 'package:solo_tube/features/channels/following_screen.dart';
import 'package:solo_tube/features/notifications/notif_permission_screen.dart';
import 'package:solo_tube/features/notifications/notification_settings_sheet.dart';
import 'package:solo_tube/features/notifications/notifications_controller.dart';
import 'package:solo_tube/features/notifications/notifications_screen.dart';
import 'package:solo_tube/features/notifications/push_messaging.dart';
import 'package:solo_tube/features/search/search_screen.dart';
import 'package:solo_tube/models/discover_models.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/widgets/common.dart' show VideoThumb;

import '../support/harness.dart' show loadFonts;
import 'fakes.dart';

const cityId = 'UCaaaaaaaaaaaaaaaaaaaaaa';

class ScreensRepo extends FakeRepo {
  var followed = <ChannelSummary>[];
  final muted = <String, bool>{};
  bool followedFails = false;
  int followedCalls = 0;

  @override
  Future<List<ChannelSummary>> followedChannels() async {
    followedCalls++;
    if (followedFails) throw Exception('offline');
    return followed;
  }

  @override
  Future<ChannelSummary> channel(String id) async =>
      const ChannelSummary(id: cityId, title: 'City Diaries', thumbnailUrl: '', videoCount: 2, levelMin: 4, levelMax: 6, description: 'Walks.');

  @override
  Future<FeedPage> channelVideos(String id, {ChannelSort sort = ChannelSort.latest, String? cursor}) async => FeedPage(
    sort == ChannelSort.latest
        ? [card('aaaaaaaaaaa', title: 'Newest walk'), card('bbbbbbbbbbb', title: 'Easy walk', level: 3)]
        : [card('bbbbbbbbbbb', title: 'Easy walk', level: 3), card('aaaaaaaaaaa', title: 'Newest walk')],
    null,
  );

  @override
  Future<void> setChannelMuted(String channelId, bool muted) async => this.muted[channelId] = muted;
}

/// Opens [location] over Home, or as the first page ([link]: a shared link or a reload).
Future<(ProviderContainer, GoRouter)> pump(
  WidgetTester t,
  String location,
  FakeRepo repo, {
  LocalStore? local,
  PushMessaging? push,
  bool link = false,
  Brightness brightness = Brightness.dark,
}) async {
  final store = local ?? await memoryStore();
  final c = ProviderContainer(
    overrides: [
      localStoreProvider.overrideWithValue(store),
      repositoryProvider.overrideWithValue(repo),
      authServiceProvider.overrideWithValue(FakeAuth()),
      if (push != null) pushMessagingProvider.overrideWithValue(push),
    ],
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
        path: '/search',
        builder: (_, s) => SearchScreen(initialQuery: s.uri.queryParameters['q'] ?? ''),
      ),
      GoRoute(path: '/notifications', builder: (_, _) => const NotificationsScreen()),
      GoRoute(
        path: '/notifications/permission',
        builder: (_, s) => NotifPermissionScreen(channelTitle: s.uri.queryParameters['channel']),
      ),
      GoRoute(path: '/following', builder: (_, _) => const FollowingScreen()),
      GoRoute(
        path: '/tiles',
        builder: (_, _) => const Scaffold(body: NotificationSettingsTiles(showChannels: false)),
      ),
      GoRoute(
        path: '/channel/:id',
        builder: (_, s) => ChannelScreen(channelId: s.pathParameters['id']!),
      ),
      GoRoute(
        path: '/watch/:id',
        builder: (_, s) => Scaffold(body: Text('WATCH ${s.pathParameters['id']}')),
      ),
    ],
  );
  addTearDown(router.dispose);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(theme: buildTheme(brightness), routerConfig: router),
    ),
  );
  link ? router.go(location) : router.push(location);
  await t.pumpAndSettle();
  return (c, router);
}

/// Real Inter metrics (the default test font draws every glyph as a square, so a
/// layout that fits on phones would "overflow" here).
Future<void> loadInter() async {
  final loader = FontLoader('Inter');
  for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
    final bytes = File('assets/fonts/Inter-$w.ttf').readAsBytesSync();
    loader.addFont(Future.value(ByteData.sublistView(bytes)));
  }
  await loader.load();
}

/// The inbox fails until [fail] is cleared.
class _FailingInboxRepo extends ScreensRepo {
  bool fail = true;
  int calls = 0;
  @override
  Future<InboxPage> notifications({String? cursor}) async {
    calls++;
    if (fail) throw Exception('offline');
    return super.notifications(cursor: cursor);
  }
}

/// Two pages of inbox rows: 20 today, then 20 more behind a cursor.
class _PagedInboxRepo extends ScreensRepo {
  final cursors = <String?>[];
  @override
  Future<InboxPage> notifications({String? cursor}) async {
    cursors.add(cursor);
    final base = cursor == null ? 0 : 20;
    return InboxPage([for (var i = 0; i < 20; i++) inboxItem('${base + i}')], cursor == null ? 'next' : null, 0);
  }
}

void main() {
  setUpAll(loadInter);
  group('notifications screen corners', () {
    testWidgets('Back goes to the page below', (t) async {
      await pump(t, '/notifications', ScreensRepo());
      await t.tap(find.byTooltip('Back'));
      await t.pumpAndSettle();
      expect(find.text('HOME'), findsOneWidget);
    });

    testWidgets('a failed inbox offers Try again, which loads it', (t) async {
      final repo = _FailingInboxRepo()..inbox = [inboxItem('1')];
      await pump(t, '/notifications', repo);
      expect(find.text("Can't load notifications"), findsOneWidget);
      expect(repo.readCalls, isEmpty, reason: 'nothing is marked read while the list failed');
      expect(find.byTooltip('Notification settings'), findsNothing);
      repo.fail = false;
      await t.tap(find.text('Try again'));
      await t.pumpAndSettle();
      expect(find.textContaining('Video 1'), findsOneWidget);
      expect(repo.calls, 2, reason: 'one load on opening, one on Try again');
    });

    testWidgets('opening the inbox loads it once; coming back reloads it', (t) async {
      final repo = _FailingInboxRepo()..fail = false;
      final (_, router) = await pump(t, '/notifications', repo);
      expect(repo.calls, 1);
      router.pop();
      await t.pumpAndSettle();
      router.push('/notifications');
      await t.pumpAndSettle();
      expect(repo.calls, 2);
    });

    testWidgets('the empty inbox sends the learner to search', (t) async {
      await pump(t, '/notifications', ScreensRepo());
      await t.tap(find.text('Find channels'));
      await t.pumpAndSettle();
      expect(find.byType(SearchScreen), findsOneWidget);
    });

    testWidgets('scrolling near the end loads the next page once', (t) async {
      final repo = _PagedInboxRepo();
      await pump(t, '/notifications', repo);
      expect(repo.cursors, [null]);
      await t.drag(find.byType(ListView), const Offset(0, -3000));
      await t.pumpAndSettle();
      expect(repo.cursors, [null, 'next']);
      await t.drag(find.byType(ListView), const Offset(0, -6000));
      await t.pumpAndSettle();
      expect(repo.cursors, [null, 'next'], reason: 'no cursor left, no more calls');
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('the gear opens the settings sheet; its channels row opens Following', (t) async {
      final repo = ScreensRepo()..inbox = [inboxItem('1')];
      await pump(t, '/notifications', repo);
      await t.tap(find.byTooltip('Notification settings'));
      await t.pumpAndSettle();
      expect(find.text('Notification settings'), findsOneWidget);
      expect(find.textContaining('At most 3 a day'), findsOneWidget);
      await t.tap(find.text('Channels you follow'));
      await t.pumpAndSettle();
      expect(find.byType(FollowingScreen), findsOneWidget);
    });

    testWidgets('the bell opens the inbox', (t) async {
      final c = ProviderContainer(
        overrides: [
          localStoreProvider.overrideWithValue(await memoryStore()),
          repositoryProvider.overrideWithValue(ScreensRepo()),
          authServiceProvider.overrideWithValue(FakeAuth()),
        ],
      );
      addTearDown(c.dispose);
      final r = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const Scaffold(body: NotificationBell())),
          GoRoute(path: '/notifications', builder: (_, _) => const Scaffold(body: Text('INBOX'))),
        ],
      );
      addTearDown(r.dispose);
      await t.pumpWidget(UncontrolledProviderScope(container: c, child: MaterialApp.router(theme: buildTheme(Brightness.dark), routerConfig: r)));
      await t.pumpAndSettle();
      await t.tap(find.bySemanticsLabel('Notifications'));
      await t.pumpAndSettle();
      expect(find.text('INBOX'), findsOneWidget);
    });
  });

  group('quiet hours picker', () {
    testWidgets('Cancel on the first picker keeps the hours', (t) async {
      final (c, _) = await pump(t, '/tiles', ScreensRepo());
      await t.tap(find.text('Quiet hours'));
      await t.pumpAndSettle();
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(find.text('ALERTS UNTIL'), findsNothing);
      expect(c.read(notificationSettingsProvider).activeStartMin, 8 * 60);
    });

    testWidgets('Cancel on the second picker keeps the hours', (t) async {
      final (c, _) = await pump(t, '/tiles', ScreensRepo());
      await t.tap(find.text('Quiet hours'));
      await t.pumpAndSettle();
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(c.read(notificationSettingsProvider).activeEndMin, 22 * 60);
    });

    testWidgets('the same start and end warn that alerts can come any time', (t) async {
      final (c, _) = await pump(t, '/tiles', ScreensRepo());
      final n = c.read(notificationSettingsProvider.notifier);
      await n.update(c.read(notificationSettingsProvider).copyWith(activeStartMin: 9 * 60, activeEndMin: 9 * 60));
      await t.pumpAndSettle();
      await t.tap(find.text('Quiet hours'));
      await t.pumpAndSettle();
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();
      expect(find.text('Same start and end: alerts can come any time.'), findsOneWidget);
    });
  });
  testWidgets('search: recent searches and topics, then results and the empty state', (t) async {
    final repo = ScreensRepo()
      ..onSearch = (q, f, topic, cur) => q == 'walk'
          ? SearchResult(
              videos: [card('aaaaaaaaaaa', title: 'A walk in Hanoi')],
              channels: const [ChannelSummary(id: cityId, title: 'City Diaries', thumbnailUrl: '', videoCount: 12, levelMin: 4, levelMax: 6)],
            )
          : const SearchResult();
    final local = await memoryStore({
      'recent_searches': ['street food'],
    });
    await pump(t, '/search', repo, local: local);

    expect(find.text('Recent searches'), findsOneWidget);
    expect(find.text('street food'), findsOneWidget);
    expect(find.text('Browse topics'), findsOneWidget);
    // The 9 topics: TV Shows was retired.
    expect(find.text('Entertainment'), findsOneWidget);
    expect(find.text('TV Shows'), findsNothing);

    await t.enterText(find.byType(TextField), 'walk');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect(find.text('A walk in Hanoi'), findsOneWidget);
    expect(find.text('City Diaries'), findsWidgets);
    expect(local.recentSearches.first, 'walk');
    // Review #19: results stand alone, without recent searches and topics below.
    expect(find.text('Recent searches'), findsNothing);
    expect(find.text('Browse topics'), findsNothing);

    await t.enterText(find.byType(TextField), 'zzzz');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect(find.text('No videos found'), findsOneWidget);
    expect(find.text('Suggest a channel'), findsOneWidget);
    expect(local.recentSearches, isNot(contains('zzzz')), reason: 'a search that found nothing is not kept');
  });

  testWidgets('search: the query goes into the address, replacing the entry (QA round 4 #11)', (t) async {
    final repo = ScreensRepo()..onSearch = (q, f, topic, cur) => SearchResult(videos: [card('aaaaaaaaaaa', title: 'A walk in Hanoi')]);
    final (_, router) = await pump(t, '/search', repo);
    await t.enterText(find.byType(TextField), 'walk in');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect(router.state.uri.toString(), '/search?q=walk+in');
    expect(find.text('A walk in Hanoi'), findsOneWidget);
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, 'walk in', reason: 'the same screen, not a new one');
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();
    expect(find.text('HOME'), findsOneWidget, reason: 'one Back leaves search: the query replaced the entry');
  });

  testWidgets('search: a channel result is a button for screen readers, beside Follow (QA round 4 #12)', (t) async {
    final handle = t.ensureSemantics();
    final repo = ScreensRepo()
      ..onSearch = (q, f, topic, cur) => const SearchResult(
        channels: [ChannelSummary(id: cityId, title: 'City Diaries', thumbnailUrl: '', videoCount: 12, levelMin: 4, levelMax: 6)],
      );
    await pump(t, '/search?q=city', repo);
    final row = find.bySemanticsLabel(RegExp('^City Diaries, '));
    expect(row, findsOneWidget);
    final data = t.getSemantics(row).getSemanticsData();
    expect(data.flagsCollection.isButton, isTrue);
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    expect(find.bySemanticsLabel('Follow'), findsOneWidget);
    expect(t.getRect(find.bySemanticsLabel('Follow')).height, greaterThanOrEqualTo(44));
    t.semantics.tap(find.semantics.byLabel(RegExp('^City Diaries, ')));
    await t.pumpAndSettle();
    expect(find.byType(ChannelScreen), findsOneWidget);
    handle.dispose();
  });

  testWidgets('search opened from a link: Back goes Home', (t) async {
    await pump(t, '/search?q=walk', ScreensRepo(), link: true);
    expect(find.byType(SearchScreen), findsOneWidget);
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.text('HOME'), findsOneWidget);
  });

  group('search results on small phones (QA round 5, iPhone L4)', () {
    test('the thumbnail keeps 150 px from 375 wide and shrinks below, never under 96', () {
      expect(videoRowThumbWidth(375 - 32), 150);
      expect(videoRowThumbWidth(428 - 32), 150);
      expect(videoRowThumbWidth(360 - 32), 136);
      expect(videoRowThumbWidth(320 - 32), 96);
      expect(videoRowThumbWidth(320 - 32, menu: false), 144);
      expect(videoRowThumbWidth(200), 96);
    });

    for (final (width, thumb) in [(320.0, 96.0), (375.0, 150.0)]) {
      testWidgets('${width.toInt()} wide: titles keep 132 px or more, the subtitle match is not cut', (t) async {
        t.view.physicalSize = Size(width * 3, 568 * 3);
        t.view.devicePixelRatio = 3;
        addTearDown(t.view.reset);
        const title = 'Is Motorola Finally Back? The Razr Ultra after one month';
        final repo = ScreensRepo()
          ..onSearch = (q, f, topic, cur) => SearchResult(
            videos: [card('aaaaaaaaaaa', title: title)],
            spokenMatches: const {'aaaaaaaaaaa'},
          );
        await pump(t, '/search', repo);
        await t.enterText(find.byType(TextField), 'motorola');
        await t.testTextInput.receiveAction(TextInputAction.search);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(t.getSize(find.byType(VideoThumb)).width, thumb);
        expect(t.getSize(find.text(title)).width, greaterThanOrEqualTo(132));
        final hint = find.text('Said in the video: “motorola”');
        expect(
          t.renderObject<RenderParagraph>(find.descendant(of: hint, matching: find.byType(RichText))).didExceedMaxLines,
          isFalse,
          reason: 'the whole match line fits',
        );
        expect(t.getTopLeft(hint).dx, width < 360 ? 16 + 18 : 16 + thumb + 12 + 18, reason: 'under the whole row on small phones');
      });
    }
  });

  testWidgets('search: the hint matches Home; the Channels filter talks about channels; subtitle matches say so', (t) async {
    final repo = ScreensRepo()
      ..onSearch = (q, f, topic, cur) => f == SearchFilter.channels
          ? const SearchResult()
          : SearchResult(
              videos: [
                card('aaaaaaaaaaa', title: 'Life in Singapore'),
                card('bbbbbbbbbbb', title: 'How to study'),
              ],
              spokenMatches: const {'bbbbbbbbbbb'},
            );
    await pump(t, '/search', repo);
    expect(find.text('Search videos, channels or words'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'singapore');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect(find.text('Said in the video: “singapore”'), findsOneWidget, reason: 'only under the video found through its subtitles');
    expect(t.getTopLeft(find.text('Said in the video: “singapore”')).dy, greaterThan(t.getTopLeft(find.text('How to study')).dy));
    await t.tap(find.text('Channels'));
    await t.pumpAndSettle();
    expect(find.text('No channels found'), findsOneWidget);
    expect(find.text('No videos found'), findsNothing);
  });

  testWidgets('search: following a channel from the results', (t) async {
    final repo = ScreensRepo()
      ..onSearch = (q, f, topic, cur) => const SearchResult(
        channels: [ChannelSummary(id: cityId, title: 'City Diaries', thumbnailUrl: '', videoCount: 12, levelMin: 4, levelMax: 6)],
      );
    await pump(t, '/search?q=city', repo, local: await memoryStore({'notif_permission_asked': true}));
    await t.tap(find.text('Follow').first);
    await t.pumpAndSettle();
    expect(repo.follows, [(cityId, true)]);
    expect(find.text('Following'), findsWidgets);
  });

  testWidgets('notifications: empty state', (t) async {
    await pump(t, '/notifications', ScreensRepo());
    expect(find.text('You’re all caught up'), findsOneWidget);
    expect(find.text('Find channels'), findsOneWidget);
  });

  testWidgets('notifications: grouped list, opening clears the badge, tap opens the video', (t) async {
    final now = DateTime.now();
    final repo = ScreensRepo()
      ..inbox = [inboxItem('1', at: now), inboxItem('2', at: now.subtract(const Duration(days: 20)), read: true)]
      ..unread = 1;
    await pump(t, '/notifications', repo);
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Earlier'), findsOneWidget);
    expect(repo.readCalls.single.all, isTrue);
    await t.tap(find.textContaining('Video 1').first);
    await t.pumpAndSettle();
    expect(find.textContaining('WATCH '), findsOneWidget);
  });

  testWidgets('notifications: an old upload is the channel\'s latest video, not a new post (QA round 5, iPhone L2)', (t) async {
    final now = DateTime.now();
    InboxItem item(String id, Duration age, {bool read = false}) {
      final v = card('vid$id'.padRight(11, '0'), title: 'Video $id');
      return InboxItem(
        id: id,
        kind: 'new_video',
        createdAt: now.subtract(age),
        read: read,
        channel: v.channel,
        video: VideoCard(
          id: v.id,
          title: v.title,
          thumbnailUrl: '',
          durationSec: 300,
          publishedAt: now.subtract(age),
          level: 5,
          topicIds: const [1],
          channel: v.channel,
        ),
      );
    }

    final repo = ScreensRepo()
      ..inbox = [item('1', const Duration(hours: 2)), item('2', const Duration(days: 10), read: true), item('3', const Duration(days: 6 * 365), read: true)]
      ..unread = 1;
    await pump(t, '/notifications', repo);
    String row(String title) => t.widgetList<RichText>(find.byType(RichText)).map((r) => r.text.toPlainText()).singleWhere((text) => text.contains('“$title”'));
    expect(row('Video 1'), 'City Diaries posted a new video with EN + VI subtitles: “Video 1”');
    expect(row('Video 2'), 'City Diaries posted: “Video 2”');
    expect(row('Video 3'), 'City Diaries’s latest video: “Video 3”');
    expect(find.text('6 years ago'), findsOneWidget);
  });

  testWidgets('bell shows the unread badge', (t) async {
    final repo = ScreensRepo()..unread = 3;
    final c = ProviderContainer(overrides: [localStoreProvider.overrideWithValue(await memoryStore()), repositoryProvider.overrideWithValue(repo)]);
    addTearDown(c.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: buildTheme(Brightness.dark),
          home: const Scaffold(body: NotificationBell()),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.bySemanticsLabel('Notifications, 3 unread'), findsOneWidget);
  });

  testWidgets('pre-permission: turning on asks the system and closes', (t) async {
    final push = FakePush();
    final repo = ScreensRepo();
    await pump(t, '/notifications/permission?channel=City+Diaries', repo, push: push);
    expect(find.text('Know when your channels post'), findsOneWidget);
    expect(find.textContaining('City Diaries'), findsWidgets);
    await t.tap(find.text('Turn on notifications'));
    await t.pumpAndSettle();
    expect(push.requests, 1);
    expect(repo.pushTokens, hasLength(1));
    expect(find.text('HOME'), findsOneWidget);
  });

  testWidgets('pre-permission: declined, then the snackbar opens the phone settings (round 4 #15)', (t) async {
    final push = FakePush(grant: false);
    await pump(t, '/notifications/permission', ScreensRepo(), push: push);
    await t.tap(find.text('Turn on notifications'));
    await t.pumpAndSettle();
    expect(find.text('Notifications are off. You can turn them on in your phone settings.'), findsOneWidget);
    await t.tap(find.text('Settings'));
    await t.pumpAndSettle();
    expect(push.settingsOpened, 1);
  });

  testWidgets('settings: alerts on but blocked by the phone offer its settings (round 4 #15)', (t) async {
    final push = FakePush(grant: false);
    final (c, _) = await pump(t, '/tiles', ScreensRepo(), push: push);
    expect(find.text('Allow notifications in phone settings'), findsNothing);
    await c.read(pushControllerProvider.notifier).requestAndRegister();
    await t.pumpAndSettle();
    expect(find.text('Turned off in your phone settings'), findsOneWidget);
    await t.tap(find.text('Allow notifications in phone settings'));
    expect(push.settingsOpened, 1);
  });

  testWidgets('quiet hours: the time pickers are 24-hour like the row, no AM/PM (QA round 5, iPad L3)', (t) async {
    final (c, _) = await pump(t, '/tiles', ScreensRepo());
    expect(find.text('Alerts only 8:00–22:00'), findsOneWidget);
    await t.tap(find.text('Quiet hours'));
    await t.pumpAndSettle();
    expect(find.text('ALERTS FROM'), findsOneWidget);
    expect(find.text('AM'), findsNothing);
    expect(find.text('PM'), findsNothing);
    expect(MediaQuery.of(t.element(find.text('ALERTS FROM'))).alwaysUse24HourFormat, isTrue);
    await t.tap(find.text('OK'));
    await t.pumpAndSettle();
    expect(find.text('ALERTS UNTIL'), findsOneWidget);
    expect(find.text('PM'), findsNothing);
    expect(find.text('22'), findsWidgets, reason: 'the hour shows as 22, not 10 PM');
    await t.tap(find.text('OK'));
    await t.pumpAndSettle();
    expect(c.read(notificationSettingsProvider).activeStartMin, 8 * 60);
    expect(c.read(notificationSettingsProvider).activeEndMin, 22 * 60);
    expect(find.text('Alerts only 8:00–22:00'), findsOneWidget);
  });

  testWidgets('pre-permission: maybe later never prompts', (t) async {
    final push = FakePush();
    await pump(t, '/notifications/permission', ScreensRepo(), push: push);
    await t.tap(find.text('Maybe later'));
    await t.pumpAndSettle();
    expect(push.requests, 0);
    expect(find.text('HOME'), findsOneWidget);
  });

  testWidgets('channels you follow: list with mute', (t) async {
    final repo = ScreensRepo()
      ..followed = [const ChannelSummary(id: cityId, title: 'City Diaries', thumbnailUrl: '', videoCount: 3, levelMin: 4, levelMax: 6, following: true)];
    await pump(t, '/following', repo);
    expect(find.text('City Diaries'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('Mute alerts for City Diaries'));
    await t.pumpAndSettle();
    expect(repo.muted[cityId], isTrue);
    expect(find.text('Alerts muted for City Diaries'), findsOneWidget);
    await t.pump(const Duration(seconds: 3));
    await t.pumpAndSettle();
  });

  testWidgets('channels you follow: long names and old videos wrap, then end in an ellipsis', (t) async {
    final repo = ScreensRepo()
      ..followed = [
        ChannelSummary(
          id: cityId,
          title: 'CNBC International and Business Startup Stories Weekly',
          thumbnailUrl: '',
          videoCount: 3,
          levelMin: 4,
          levelMax: 6,
          following: true,
          topicId: 1,
          latestVideoAt: DateTime.now().subtract(const Duration(days: 7 * 365)),
        ),
      ];
    await pump(t, '/following', repo);
    final meta = find.textContaining('Business & Startup');
    final text = t.widget<Text>(meta);
    expect(text.overflow, TextOverflow.ellipsis);
    expect(text.data, endsWith('latest video 7 years ago'), reason: 'an old upload is not "new" (QA round 5, iPhone L2)');
    final name = t.widget<Text>(find.textContaining('CNBC International'));
    expect((name.maxLines, name.overflow), (2, TextOverflow.ellipsis));
  });

  for (final brightness in Brightness.values) {
    testWidgets('channels you follow: "Marques Brownlee" fits on one line beside the bell and the pill (review #29, ${brightness.name})', (t) async {
      await t.runAsync(loadFonts);
      t.view.physicalSize = const Size(393 * 3, 852 * 3);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      final repo = ScreensRepo()
        ..followed = [
          const ChannelSummary(id: cityId, title: 'Marques Brownlee', thumbnailUrl: '', videoCount: 3, levelMin: 6, levelMax: 8, following: true, topicId: 2),
        ];
      await pump(t, '/following', repo, brightness: brightness);
      final name = find.text('Marques Brownlee');
      expect(t.getSize(name).height, lessThan(15 * 1.3 * 2 - 1), reason: 'one line');
      expect(find.text('Following'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('channels you follow: empty; Find channels opens search', (t) async {
    await pump(t, '/following', ScreensRepo());
    expect(find.text('No channels yet'), findsOneWidget);
    await t.tap(find.text('Find channels'));
    await t.pumpAndSettle();
    expect(find.byType(SearchScreen), findsOneWidget);
  });

  testWidgets('channels you follow: a failed load offers Try again', (t) async {
    final repo = ScreensRepo()..followedFails = true;
    await pump(t, '/following', repo);
    expect(find.text("Can't load your channels"), findsOneWidget);
    repo
      ..followedFails = false
      ..followed = [const ChannelSummary(id: cityId, title: 'City Diaries', thumbnailUrl: '', following: true)];
    await t.tap(find.text('Try again'));
    await t.pumpAndSettle();
    expect(find.text('City Diaries'), findsOneWidget);
  });

  testWidgets('channels you follow: a pull reloads the list; a row opens the channel; Back goes back', (t) async {
    final repo = ScreensRepo()..followed = [const ChannelSummary(id: cityId, title: 'City Diaries', thumbnailUrl: '', following: true)];
    await pump(t, '/following', repo);
    final calls = repo.followedCalls;
    await t.fling(find.byType(ListView), const Offset(0, 400), 1500);
    await t.pumpAndSettle();
    expect(repo.followedCalls, calls + 1);
    await t.tap(find.text('City Diaries'));
    await t.pumpAndSettle();
    expect(find.byType(ChannelScreen), findsOneWidget);
    await t.tap(find.byTooltip('Back').first);
    await t.pumpAndSettle();
    expect(find.byType(FollowingScreen), findsOneWidget);
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();
    expect(find.text('HOME'), findsOneWidget);
  });

  testWidgets('channel page: videos latest or easiest first', (t) async {
    await pump(t, '/channel/$cityId', ScreensRepo());
    expect(find.text('City Diaries'), findsWidgets);
    expect(find.text('Newest walk'), findsOneWidget);
    expect(t.getTopLeft(find.text('Newest walk')).dy, lessThan(t.getTopLeft(find.text('Easy walk')).dy));
    await t.tap(find.text('Easiest first'));
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.text('Easy walk')).dy, lessThan(t.getTopLeft(find.text('Newest walk')).dy));
  });
}
