import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/features/premium/premium_screen.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/models/premium.dart';
import 'package:solo_tube/models/profile_models.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import '../support/fake_url_launcher.dart';
import '../support/fakes.dart';
import '../support/harness.dart';
import 'profile_screen_test.dart' show ProfileRepo;

VideoCard _card(String id) => VideoCard(
  id: id,
  title: 'Video $id',
  thumbnailUrl: '',
  durationSec: 300,
  publishedAt: DateTime.utc(2026, 12, 1),
  level: 5,
  topicIds: const [4],
  channel: const ChannelRef(id: 'UCcitycitycitycitycityci', title: 'City Diaries', thumbnailUrl: ''),
);

ListedVideo _listed(String id) => ListedVideo(_card(id), DateTime.utc(2026, 12, 17));

/// History in pages of [pages] (cursor "1", "2"... for the next one), counting calls.
class _PagedRepo extends ProfileRepo {
  _PagedRepo(this.pages) : super(syncs: true);
  final List<List<ListedVideo>> pages;
  final cursors = <String?>[];
  int savedCalls = 0;

  @override
  Future<VideoListPage> watchHistory({String? cursor}) async {
    cursors.add(cursor);
    if (offline) throw offlineError();
    final i = cursor == null ? 0 : int.parse(cursor);
    return VideoListPage(pages[i], i + 1 < pages.length ? '${i + 1}' : null);
  }

  @override
  Future<VideoListPage> savedVideos({String? cursor}) {
    savedCalls++;
    return super.savedVideos(cursor: cursor);
  }
}

final _now = DateTime(2026, 12, 18, 9);

Future<void> _pull(WidgetTester tester, Finder list) async {
  await tester.fling(list, const Offset(0, 400), 1500);
  await tester.pumpAndSettle();
}

void main() {
  group('Saved videos', () {
    testWidgets('with nothing saved, Find videos goes Home', (tester) async {
      await pumpApp(tester, location: '/saved', now: _now, repo: _PagedRepo([[]]), prefs: {'onboarded': true});
      expect(find.text('No saved videos yet'), findsOneWidget);
      await tester.tap(find.text('Find videos'));
      await tester.pumpAndSettle();
      expect(find.text('route:home'), findsOneWidget);
    });

    testWidgets('pulling the list down asks the account for saves made elsewhere', (tester) async {
      final repo = _PagedRepo([[]])..serverSaved = [_listed('aaaaaaaaaaa')];
      await pumpApp(tester, location: '/saved', now: _now, repo: repo, prefs: {'onboarded': true});
      expect(find.text('Video aaaaaaaaaaa'), findsOneWidget);
      final before = repo.savedCalls;
      repo.serverSaved = [_listed('bbbbbbbbbbb'), _listed('aaaaaaaaaaa')];
      await _pull(tester, find.byType(ListView));
      expect(repo.savedCalls, greaterThan(before));
      expect(find.text('Video bbbbbbbbbbb'), findsOneWidget);
    });
  });

  group('Watch history', () {
    testWidgets('a failed first load offers Try again, which loads the list', (tester) async {
      final repo = _PagedRepo([
        [_listed('aaaaaaaaaaa')],
      ])..offline = true;
      await pumpApp(tester, location: '/history', now: _now, repo: repo, prefs: {'onboarded': true});
      expect(find.text("Can't load your history"), findsOneWidget);
      repo.offline = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Video aaaaaaaaaaa'), findsOneWidget);
    });

    testWidgets('nothing watched: Find videos goes Home', (tester) async {
      await pumpApp(tester, location: '/history', now: _now, repo: _PagedRepo([[]]), prefs: {'onboarded': true});
      await tester.tap(find.text('Find videos'));
      await tester.pumpAndSettle();
      expect(find.text('route:home'), findsOneWidget);
    });

    testWidgets('scrolling near the end loads the next page once, without repeating a video', (tester) async {
      final first = [for (var i = 0; i < 12; i++) _listed('v${'$i'.padLeft(10, '0')}')];
      final repo = _PagedRepo([
        first,
        [first.last, _listed('lastvideo00')],
      ]);
      await pumpApp(tester, location: '/history', now: _now, repo: repo, prefs: {'onboarded': true});
      expect(repo.cursors, [null]);
      await tester.scrollUntilVisible(find.text('Video lastvideo00'), 300);
      await tester.pumpAndSettle();
      expect(repo.cursors, [null, '1']);
      expect(find.text('Video ${first.last.video.id}'), findsOneWidget);
      // The end: no more pages asked for.
      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(repo.cursors, [null, '1']);
    });

    testWidgets('a short first page with more to come loads the next one (its spinner never spun for ever)', (tester) async {
      final repo = _PagedRepo([
        [_listed('aaaaaaaaaaa')],
        [_listed('bbbbbbbbbbb')],
      ]);
      // Nothing to scroll, so no scroll notification: the spinner row asks for more.
      await pumpApp(tester, location: '/history', now: _now, repo: repo, prefs: {'onboarded': true});
      expect(find.text('Video bbbbbbbbbbb'), findsOneWidget);
      expect(repo.cursors, [null, '1']);
    });

    testWidgets('a refresh that fails keeps the list and says so', (tester) async {
      final repo = _PagedRepo([
        [_listed('aaaaaaaaaaa')],
      ]);
      await pumpApp(tester, location: '/history', now: _now, repo: repo, prefs: {'onboarded': true});
      repo.offline = true;
      await _pull(tester, find.byType(ListView));
      expect(find.text("Couldn't refresh. Showing what was loaded."), findsOneWidget);
      expect(find.text('Video aaaaaaaaaaa'), findsOneWidget);
    });
  });

  group('Profile', () {
    testWidgets('a guest signs in from the header', (tester) async {
      await pumpApp(tester, location: '/profile', now: _now, repo: ProfileRepo(syncs: false), prefs: {'onboarded': true});
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await tester.pumpAndSettle();
      expect(find.text('route:signin'), findsOneWidget);
    });

    testWidgets('pulling Profile down reloads minutes watched and saved videos', (tester) async {
      final repo = _PagedRepo([[]]);
      await pumpApp(tester, location: '/profile', now: _now, repo: repo, prefs: {'onboarded': true});
      final watch = repo.watchTimeCalls.length, saved = repo.savedCalls;
      await _pull(tester, find.byType(ListView).first);
      expect(repo.watchTimeCalls.length, greaterThan(watch));
      expect(repo.savedCalls, greaterThan(saved));
    });

    Entitlement ending({SubscriptionInfo? sub}) {
      final until = DateTime.now().add(const Duration(days: 4));
      return Entitlement(isPremium: true, accountPremium: true, premiumUntil: until, device: DeviceAccess.ok, subscription: sub);
    }

    testWidgets('Renew Premium on a store plan opens the store; a failed launch changes nothing', (tester) async {
      final launcher = useFakeUrlLauncher();
      final ent = ending(sub: const SubscriptionInfo(platform: 'apple', productId: 'solotube.premium.6m', status: 'active'));
      final repo = ProfileRepo(syncs: false)..entitlementAnswer = ent;
      await pumpApp(tester, location: '/profile', now: _now, repo: repo, prefs: {'onboarded': true, 'entitlement': jsonEncode(ent.toJson())});
      await tester.tap(find.byKey(const ValueKey('premium-renew')));
      await tester.pumpAndSettle();
      expect(launcher.opened.single, ('https://apps.apple.com/account/subscriptions', PreferredLaunchMode.externalApplication));
      launcher.error = Exception('no store');
      await tester.tap(find.byKey(const ValueKey('premium-renew')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('premium-ending')), findsOneWidget);
    });

    testWidgets('Renew Premium without a store plan (an invite bonus) opens Premium', (tester) async {
      final ent = ending();
      final repo = ProfileRepo(syncs: false)..entitlementAnswer = ent;
      await pumpApp(tester, location: '/profile', now: _now, repo: repo, prefs: {'onboarded': true, 'entitlement': jsonEncode(ent.toJson())});
      expect(find.text('Premium ends in 4 days'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('premium-renew')));
      await tester.pumpAndSettle();
      expect(find.byType(PremiumScreen), findsOneWidget);
    });
  });
}
