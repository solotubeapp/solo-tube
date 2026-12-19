import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/core/streak.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/features/profile/saved_videos.dart';
import 'package:solo_tube/models/discover_models.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/models/profile_models.dart';
import 'package:solo_tube/theme/colors.dart';

import '../support/fakes.dart';
import '../support/harness.dart';

VideoCard _card(String id, {String title = 'A video', String channel = 'City Diaries'}) => VideoCard(
  id: id,
  title: title,
  thumbnailUrl: '',
  durationSec: 768,
  publishedAt: DateTime.utc(2026, 12, 1),
  level: 5,
  topicIds: const [4],
  channel: ChannelRef(id: 'UCcitycitycitycitycityci', title: channel, thumbnailUrl: ''),
);

/// The learner-state fake plus the Profile calls: an account with saved videos,
/// history and minutes watched on other devices.
class ProfileRepo extends FakeRepo {
  ProfileRepo({super.syncs});
  WatchTime serverMinutes = {};
  final watchTimeCalls = <(int, int)>[];
  final saves = <String>[];
  List<ListedVideo> serverSaved = [];
  List<ListedVideo> history = [];
  List<ChannelSummary> followed = [];

  /// Videos the server knows (a save lists them as they are in the catalog).
  final catalog = <String, VideoCard>{};

  @override
  Future<WatchTime> watchTime(int days, int tz) async {
    watchTimeCalls.add((days, tz));
    if (offline) throw offlineError();
    return serverMinutes;
  }

  @override
  Future<void> saveVideo(String videoId, bool saved) async {
    if (offline) throw offlineError();
    saves.add('$videoId $saved');
    final v = [
      for (final l in serverSaved)
        if (l.video.id == videoId) l,
    ];
    serverSaved = [
      if (saved) v.isNotEmpty ? v.first : ListedVideo(catalog[videoId] ?? _card(videoId, title: 'Video $videoId'), DateTime.utc(2026, 12, 18)),
      for (final l in serverSaved)
        if (l.video.id != videoId) l,
    ];
  }

  @override
  Future<VideoListPage> savedVideos({String? cursor}) async {
    if (offline) throw offlineError();
    return VideoListPage(serverSaved, null, total: serverSaved.length);
  }

  @override
  Future<VideoListPage> watchHistory({String? cursor}) async {
    if (offline) throw offlineError();
    return VideoListPage(history, null);
  }

  @override
  Future<List<ChannelSummary>> followedChannels() async => followed;
}

void main() {
  final now = DateTime(2026, 12, 18, 9); // a Friday

  testWidgets('Profile: identity, Premium entry, gear to Settings, list rows', (tester) async {
    final repo = ProfileRepo(syncs: false)..followed = [const ChannelSummary(id: 'UCcitycitycitycitycityci', title: 'City Diaries', thumbnailUrl: '')];
    await pumpApp(tester, location: '/profile', now: now, repo: repo, prefs: {'onboarded': true, 'level': 5.0});
    expect(find.text('Guest'), findsOneWidget);
    expect(find.text('B1 Intermediate · Free plan'), findsOneWidget);
    expect(find.text('Channels you follow'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Channels you follow'), findsOneWidget);
    expect(find.descendant(of: find.widgetWithText(ListTile, 'Channels you follow'), matching: find.text('1')), findsOneWidget);

    await tester.tap(find.text('Try Premium free for 7 days'));
    await tester.pumpAndSettle();
    expect(find.text('Understand every word you hear'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Subscription'), findsOneWidget);
    expect(find.text('English level'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Watch history'));
    await tester.tap(find.text('Watch history'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing watched yet'), findsOneWidget);
  });

  testWidgets('Profile > Invite friends opens the Invite screen (the preview explains invites are in the app)', (tester) async {
    await pumpApp(tester, location: '/profile', now: now, prefs: {'onboarded': true, 'level': 5.0});
    await tester.ensureVisible(find.text('Invite friends'));
    expect(find.descendant(of: find.widgetWithText(ListTile, 'Invite friends'), matching: find.text('Get +100')), findsOneWidget);
    await tester.tap(find.text('Invite friends'));
    await tester.pumpAndSettle();
    expect(find.text('Give 100, get 100'), findsOneWidget);
    expect(find.text('Invites work in the Solo Tube app'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Give 100, get 100'), findsNothing);
    expect(find.text('Invite friends'), findsOneWidget, reason: 'back on Profile');
  });

  testWidgets('Premium accounts see no banner', (tester) async {
    await pumpApp(
      tester,
      location: '/profile',
      now: now,
      prefs: {
        'onboarded': true,
        'settings': jsonEncode({'dev_premium': true}),
      },
    );
    expect(find.text('Try Premium free for 7 days'), findsNothing);
    expect(find.textContaining('· Premium'), findsOneWidget);
  });

  String streakPrefs(Map<String, int> watch) => jsonEncode({
    'days': <String>[],
    'totals': {
      for (final e in watch.entries) e.key: [e.value, 0, 0],
    },
  });

  testWidgets('Minutes watched: this device without a backend', (tester) async {
    final semantics = tester.ensureSemantics();
    final h = await pumpApp(
      tester,
      location: '/profile',
      now: now,
      prefs: {
        'onboarded': true,
        'streak': streakPrefs({'2026-12-18': 1200, '2026-12-15': 600, '2026-12-01': 9000}),
      },
    );
    expect(find.text('30m'), findsOneWidget, reason: 'This week: today 20m + Tuesday 10m (the 1st is outside the week)');
    expect(find.text('This week'), findsOneWidget);
    final chart = tester.getSemantics(find.bySemanticsLabel(RegExp('last 7 days: ')));
    expect(chart.label, contains('Saturday 0m'));
    expect(chart.label, contains('Tuesday 10m'));
    expect(chart.label, contains('Friday 20m'));
    semantics.dispose();
    // Watching updates the chart as it happens.
    await h.container.read(streakProvider.notifier).recordActivity(ActivityKind.watch, seconds: 600);
    await tester.pumpAndSettle();
    expect(find.text('40m'), findsOneWidget);
  });

  testWidgets('Minutes watched: no green bar for a 0-minute today; it turns green once watched', (tester) async {
    final h = await pumpApp(tester, location: '/profile', now: now, prefs: {'onboarded': true});
    Color bar() => (tester.widget<AnimatedContainer>(find.byKey(ValueKey('watch-bar-${now.weekday}'))).decoration! as BoxDecoration).color!;
    expect(bar(), isNot(StColors.green), reason: 'nothing watched today');
    expect(find.byKey(const ValueKey('watch-empty')), findsOneWidget, reason: 'review #21: an empty week says so');
    await h.container.read(streakProvider.notifier).recordActivity(ActivityKind.watch, seconds: 600);
    await tester.pumpAndSettle();
    expect(bar(), StColors.green);
    expect(find.byKey(const ValueKey('watch-empty')), findsNothing);
  });

  testWidgets('Minutes watched: under a minute today is no full green bar next to "0m" (QA round 4 #15)', (tester) async {
    final h = await pumpApp(tester, location: '/profile', now: now, prefs: {'onboarded': true});
    await h.container.read(streakProvider.notifier).recordActivity(ActivityKind.watch, seconds: 25);
    await tester.pumpAndSettle();
    final bar = tester.widget<AnimatedContainer>(find.byKey(ValueKey('watch-bar-${now.weekday}')));
    expect((bar.decoration! as BoxDecoration).color, isNot(StColors.green));
    expect(tester.getSize(find.byKey(ValueKey('watch-bar-${now.weekday}'))).height, lessThan(10));
    expect(find.byKey(const ValueKey('watch-empty')), findsOneWidget);
  });

  testWidgets('Minutes watched: the larger of this device and the account per day', (tester) async {
    final semantics = tester.ensureSemantics();
    final repo = ProfileRepo()..serverMinutes = {'2026-12-15': 3000, '2026-12-17': 900, '2026-12-18': 60};
    await pumpApp(
      tester,
      location: '/profile',
      now: now,
      repo: repo,
      syncs: true,
      prefs: {
        'onboarded': true,
        'streak': streakPrefs({'2026-12-18': 1200, '2026-12-15': 600}),
      },
    );
    expect(repo.watchTimeCalls.single.$1, 7);
    // 18th: 1200 (device), 17th: 900 (server), 15th: 3000 (server) = 85 min.
    expect(find.text('1h 25m'), findsOneWidget);
    final chart = tester.getSemantics(find.bySemanticsLabel(RegExp('last 7 days: ')));
    expect(chart.label, contains('Tuesday 50m'));
    expect(chart.label, contains('Thursday 15m'));
    semantics.dispose();
  });

  testWidgets('Save for later: menu, list, remove with undo; synced to the account', (tester) async {
    final flat = _card('aaaaaaaaaaa', title: 'Living in a tiny flat');
    final repo = ProfileRepo()..catalog[flat.id] = flat;
    final h = await pumpApp(tester, location: '/profile', now: now, repo: repo, syncs: true, prefs: {'onboarded': true});
    await h.container.read(savedVideosProvider.notifier).setSaved(flat, true);
    await tester.pumpAndSettle();
    expect(repo.saves, ['aaaaaaaaaaa true']);
    expect(find.descendant(of: find.widgetWithText(ListTile, 'Saved videos'), matching: find.text('1')), findsOneWidget);

    await tester.tap(find.text('Saved videos'));
    await tester.pumpAndSettle();
    expect(find.text('Living in a tiny flat'), findsOneWidget);

    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    expect(find.text('Go to City Diaries'), findsOneWidget);
    await tester.tap(find.text('Remove from Saved videos'));
    await tester.pumpAndSettle();
    expect(find.text('No saved videos yet'), findsOneWidget);
    expect(repo.saves.last, 'aaaaaaaaaaa false');
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('Living in a tiny flat'), findsOneWidget);
    expect(repo.saves.last, 'aaaaaaaaaaa true');

    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Go to City Diaries'));
    await tester.pumpAndSettle();
    expect(find.text('route:channel UCcitycitycitycitycityci'), findsOneWidget);
  });

  testWidgets('Watch history lists the account history, newest first', (tester) async {
    final repo = ProfileRepo()
      ..history = [
        ListedVideo(_card('bbbbbbbbbbb', title: 'Is Paris really that expensive?'), now.subtract(const Duration(hours: 2))),
        ListedVideo(_card('ccccccccccc', title: '48 hours in New York'), now.subtract(const Duration(days: 1))),
      ];
    await pumpApp(tester, location: '/history', now: now, repo: repo, syncs: true, prefs: {'onboarded': true});
    expect(find.text('Watch history'), findsOneWidget);
    final first = tester.getTopLeft(find.text('Is Paris really that expensive?'));
    final second = tester.getTopLeft(find.text('48 hours in New York'));
    expect(first.dy, lessThan(second.dy));
    await tester.tap(find.text('48 hours in New York'));
    await tester.pumpAndSettle();
    expect(find.text('route:watch ccccccccccc t=null'), findsOneWidget);
  });

  group('saved videos sync', () {
    testWidgets('offline saves are kept and sent later; the account list wins after', (tester) async {
      final repo = ProfileRepo()..serverSaved = [ListedVideo(_card('sssssssssss', title: 'Saved on the phone'), DateTime.utc(2026, 12, 10))];
      final h = await pumpApp(tester, location: '/profile', now: now, repo: repo, syncs: true, prefs: {'onboarded': true});
      final saved = h.container.read(savedVideosProvider.notifier);
      expect([for (final v in h.container.read(savedVideosProvider)) v.video.id], ['sssssssssss'], reason: 'pulled at start');

      repo.offline = true;
      await saved.setSaved(_card('ooooooooooo'), true);
      await saved.setSaved(_card('sssssssssss'), false);
      await tester.pumpAndSettle();
      expect(repo.saves, isEmpty);
      expect([for (final v in h.container.read(savedVideosProvider)) v.video.id], ['ooooooooooo']);
      expect(h.local.savedVideosSync!['pending'], {'ooooooooooo': true, 'sssssssssss': false});

      repo.offline = false;
      await saved.sync();
      await tester.pumpAndSettle();
      expect(repo.saves, ['ooooooooooo true', 'sssssssssss false']);
      expect([for (final v in h.container.read(savedVideosProvider)) v.video.id], ['ooooooooooo']);
      expect(h.local.savedVideosSync!['pending'], isEmpty);
    });

    testWidgets("an account's list is not shown to the next identity; unsent saves wait for it", (tester) async {
      final repo = ProfileRepo();
      final h = await pumpApp(tester, location: '/profile', now: now, repo: repo, syncs: true, prefs: {'onboarded': true});
      final auth = h.container.read(authServiceProvider) as FakeAuth;
      auth.switchTo(const AuthState(AuthKind.account, uid: 'acct-1', email: 'a@b.c'));
      await tester.pumpAndSettle();
      repo.offline = true;
      await h.container.read(savedVideosProvider.notifier).setSaved(_card('ppppppppppp'), true);
      // Signs out; a new guest comes next.
      auth.switchTo(const AuthState(AuthKind.guest, uid: 'guest-2'));
      await tester.pumpAndSettle();
      expect(h.container.read(savedVideosProvider), isEmpty);
      expect((h.local.savedVideosSync!['parked'] as Map).keys, ['acct-1']);
      // The account signs in again: its save is sent with its own identity.
      repo.offline = false;
      auth.switchTo(const AuthState(AuthKind.account, uid: 'acct-1', email: 'a@b.c'));
      await tester.pumpAndSettle();
      expect(repo.saves, ['ppppppppppp true']);
      expect([for (final v in h.container.read(savedVideosProvider)) v.video.id], ['ppppppppppp']);
    });

    testWidgets('a video gone from the catalog is dropped from the queue', (tester) async {
      final repo = _GoneRepo();
      final h = await pumpApp(tester, location: '/profile', now: now, repo: repo, syncs: true, prefs: {'onboarded': true});
      await h.container.read(savedVideosProvider.notifier).setSaved(_card('ggggggggggg'), true);
      await tester.pumpAndSettle();
      expect(h.local.savedVideosSync!['pending'], isEmpty);
    });
  });
}

class _GoneRepo extends ProfileRepo {
  _GoneRepo() : super(syncs: true);
  @override
  Future<void> saveVideo(String videoId, bool saved) async => throw const NotFoundException();
}
