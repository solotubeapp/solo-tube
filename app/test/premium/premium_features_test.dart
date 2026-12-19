import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/entitlements.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/data/static_repository.dart';
import 'package:solo_tube/features/premium/premium_startup.dart';
import 'package:solo_tube/bootstrap.dart' show appRetry;
import 'package:solo_tube/features/premium/premium_screen.dart';
import 'package:solo_tube/features/premium/stats_screen.dart';
import 'package:solo_tube/features/words/words_pdf.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/models/premium.dart';

import '../support/fakes.dart';
import '../support/harness.dart';

/// The static preview with a dictionary that knows every word except "zzz".
class _Static extends StaticRepository {
  _Static(super.local, {required DateTime Function() now}) : super(now: now);
  @override
  Future<DictEntry> lookup(String word, String lang, {bool audioOnly = false}) async {
    if (word == 'zzz') throw const NotFoundException();
    return DictEntry(lemma: word, ipaUs: '', ipaUk: '', pos: '', meaning: 'm', definition: '', tip: '');
  }
}

final now = DateTime(2026, 12, 18, 9);

LearningStats sampleStats() => LearningStats(
  days: [
    for (var i = 0; i < 30; i++)
      StatsDay(
        day: DateTime(2026, 11, 19).add(Duration(days: i)),
        watchSec: i * 60,
        reviews: i % 4,
        correct: i % 3 == 0 ? i % 4 : 0,
        saved: i % 2,
      ),
  ],
  wordsSaved: 120,
  wordsLearned: 34,
  reviews: 50,
  correct: 41,
  watchSec: 3 * 3600 + 25 * 60,
);

void main() {
  group('static preview', () {
    test('always Free, no store, no devices; translations counted on the device', () async {
      SharedPreferences.setMockInitialValues({});
      final local = LocalStore(await SharedPreferences.getInstance());
      var clock = now;
      final repo = _Static(local, now: () => clock);
      expect((await repo.entitlement()).isPremium, isFalse);
      await expectLater(repo.verifyPurchase(const ApplePurchaseProof('x')), throwsA(isA<PurchaseRejectedException>()));
      expect((await repo.devices()).devices, isEmpty);
      await expectLater(repo.stats(30, 420), throwsA(isA<PremiumRequiredException>()));

      for (var i = 0; i < 20; i++) {
        final r = await repo.translate('word$i', 'vi');
        expect(r.quota!.used, i + 1);
      }
      // The same word again is free; a word with no entry does not count.
      expect((await repo.translate('word3', 'vi')).quota!.used, 20);
      await expectLater(repo.translate('word20', 'vi'), throwsA(isA<TranslateLimitException>()));
      expect((await repo.translationQuota()).reached, isTrue);

      clock = now.add(const Duration(days: 1));
      await expectLater(repo.translate('zzz', 'vi'), throwsA(isA<NotFoundException>()));
      expect((await repo.translationQuota()).used, 0, reason: 'a new day');
    });
  });

  group('detailed stats', () {
    for (final light in [false, true]) {
      testWidgets('Premium: tiles and 30-day charts (${light ? 'light' : 'dark'})', (tester) async {
        final repo = FakeRepo()
          ..statsAnswer = sampleStats()
          ..entitlementAnswer = const Entitlement(isPremium: true, device: DeviceAccess.ok);
        await pumpApp(
          tester,
          location: '/stats',
          now: now,
          repo: repo,
          light: light,
          prefs: {
            'settings': jsonEncode({'dev_premium': true}),
          },
        );
        await tester.pumpAndSettle();
        expect(find.text('Detailed stats'), findsOneWidget);
        expect(find.byKey(const ValueKey('stat-watch')), findsOneWidget);
        expect(find.text('3h 25m'), findsOneWidget);
        expect(find.text('34 of 120'), findsOneWidget);
        expect(find.text('82%'), findsOneWidget);
        expect(find.text('Minutes watched'), findsOneWidget);
        expect(repo.calls.where((c) => c.startsWith('stats 30 ')), hasLength(1));
        await tester.scrollUntilVisible(find.text('Words saved'), 200);
        expect(tester.takeException(), isNull);
      });
    }

    Future<FakeRepo> pumpFailing(WidgetTester tester, Object error) async {
      final repo = FakeRepo()
        ..statsError = error
        ..entitlementAnswer = const Entitlement(isPremium: true, device: DeviceAccess.ok);
      await pumpApp(
        tester,
        location: '/stats',
        now: now,
        repo: repo,
        retry: appRetry,
        prefs: {
          'settings': jsonEncode({'dev_premium': true}),
        },
      );
      await tester.pumpAndSettle();
      return repo;
    }

    testWidgets('the server says Premium is needed on this device: the way to Premium, asked once', (tester) async {
      final repo = await pumpFailing(tester, const PremiumRequiredException());
      expect(find.text('Detailed stats need Premium on this device.'), findsOneWidget);
      expect(repo.calls.where((c) => c.startsWith('stats')), hasLength(1));
      await tester.tap(find.text('See Premium'));
      await tester.pumpAndSettle();
      expect(tester.widget<PremiumScreen>(find.byType(PremiumScreen)).feature, 'Detailed stats');
    });

    testWidgets('a failed load offers Try again; pulling down reloads the stats', (tester) async {
      final repo = await pumpFailing(tester, DioException(requestOptions: RequestOptions(path: '/v1/me/stats'), response: Response<void>(requestOptions: RequestOptions(path: '/v1/me/stats'), statusCode: 400)));
      expect(find.text('Couldn’t load your stats. Check your connection.'), findsOneWidget);
      repo
        ..statsError = null
        ..statsAnswer = sampleStats();
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('3h 25m'), findsOneWidget);
      await tester.fling(find.byType(ListView).first, const Offset(0, 400), 1000);
      await tester.pumpAndSettle();
      expect(repo.calls.where((c) => c.startsWith('stats')), hasLength(3));
    });

    testWidgets('Free: a blurred teaser and the way to Premium, no stats call', (tester) async {
      final repo = FakeRepo();
      await pumpApp(tester, location: '/stats', now: now, repo: repo, light: true);
      expect(find.byKey(const ValueKey('stats-teaser')), findsOneWidget);
      expect(find.text('See how you’re really doing'), findsOneWidget);
      expect(repo.calls.where((c) => c.startsWith('stats')), isEmpty);
      await tester.tap(find.byKey(const ValueKey('stats-premium')));
      await tester.pumpAndSettle();
      expect(find.descendant(of: find.byKey(const ValueKey('premium-highlight')), matching: find.textContaining('stats')), findsOneWidget);
    });

    testWidgets('Profile and Streak link to the stats', (tester) async {
      await pumpApp(tester, location: '/profile', now: now, prefs: {'onboarded': true});
      await tester.scrollUntilVisible(find.byKey(const ValueKey('profile-stats')), 200);
      await tester.tap(find.byKey(const ValueKey('profile-stats')));
      await tester.pumpAndSettle();
      expect(find.byType(StatsScreen), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      GoRouter.of(tester.element(find.byType(Scaffold).first)).push('/streak');
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.byKey(const ValueKey('streak-stats')), 200);
      await tester.tap(find.byKey(const ValueKey('streak-stats')));
      await tester.pumpAndSettle();
      expect(find.byType(StatsScreen), findsOneWidget);
    });
  });

  group('Profile Premium', () {
    testWidgets('ending soon: PREMIUM pill, "ends in 7 days", plan and store', (tester) async {
      final until = DateTime.now().add(const Duration(days: 6, hours: 20));
      final ent = Entitlement(
        isPremium: true,
        accountPremium: true,
        premiumUntil: until,
        device: DeviceAccess.ok,
        subscription: SubscriptionInfo(platform: 'apple', productId: 'solotube.premium.6m', status: 'active', expiresAt: until, autoRenew: false),
      );
      await pumpApp(tester, location: '/profile', now: now, prefs: {'onboarded': true, 'entitlement': jsonEncode(ent.toJson())});
      expect(find.text('PREMIUM'), findsOneWidget);
      expect(find.text('Premium ends in 7 days'), findsOneWidget);
      expect(find.textContaining('6-month plan on the App Store'), findsOneWidget);
      expect(find.byKey(const ValueKey('premium-renew')), findsOneWidget);
      expect(find.text('Try Premium free for 7 days'), findsNothing);
    });

    testWidgets('renewing Premium shows no ending card', (tester) async {
      final until = DateTime.now().add(const Duration(days: 5));
      final ent = Entitlement(
        isPremium: true,
        premiumUntil: until,
        device: DeviceAccess.ok,
        subscription: SubscriptionInfo(platform: 'google', productId: 'solotube.premium.12m', status: 'active', expiresAt: until, autoRenew: true),
      );
      await pumpApp(tester, location: '/profile', now: now, prefs: {'onboarded': true, 'entitlement': jsonEncode(ent.toJson())});
      expect(find.byKey(const ValueKey('premium-ending')), findsNothing);
    });
  });

  group('PDF export', () {
    test('A4 pages with word, IPA, meaning and example; Vietnamese and IPA glyphs embedded', () async {
      final fonts = PdfFonts(
        regular: pw.Font.ttf(File('assets/fonts/Inter-Regular.ttf').readAsBytesSync().buffer.asByteData()),
        bold: pw.Font.ttf(File('assets/fonts/Inter-Bold.ttf').readAsBytesSync().buffer.asByteData()),
      );
      final words = [
        for (var i = 0; i < 60; i++)
          word('w${i.toString().padLeft(2, '0')}', meaning: 'quãng đường đi làm hằng ngày', sentence: 'My daily commute costs more than my lunch.'),
      ];
      final bytes = await buildWordsPdf(words, fonts: fonts, now: now, compress: false);
      final text = latin1.decode(bytes);
      expect(text.startsWith('%PDF'), isTrue);
      expect(RegExp(r'/Type/Page/').allMatches(text).length, greaterThan(3), reason: '60 words take several pages');
      expect(text, contains('/MediaBox[0 0 595.27'), reason: 'A4');
      expect(text, contains('/FontFile2'), reason: 'Inter embedded (Vietnamese and IPA letters)');
      expect(wordsPdfName(now), 'solo-tube-words-2026-12-18.pdf');
      final empty = await buildWordsPdf(const [], fonts: fonts, now: now);
      expect(latin1.decode(empty).startsWith('%PDF'), isTrue);
    });

    test("the export builds the PDF with the app's fonts and hands it to the share sheet, named for the day", () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final shared = <Map<Object?, Object?>>[];
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(const MethodChannel('net.nfet.printing'), (call) async {
        if (call.method == 'sharePdf') shared.add(call.arguments as Map<Object?, Object?>);
        return 1;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(const MethodChannel('net.nfet.printing'), null));
      await exportWordsPdf([word('commute', meaning: 'quãng đường đi làm')], now: now);
      expect(shared.single['name'], 'solo-tube-words-2026-12-18.pdf');
      expect(latin1.decode((shared.single['doc'] as List<int>).take(5).toList()), '%PDF-');
      // Without a date it is named for today.
      final today = DateTime.now();
      await exportWordsPdf(const []);
      expect(shared.last['name'], wordsPdfName(today));
    });
  });

  group('startup', () {
    testWidgets('Premium on 3 other devices opens the device limit once; Free here is remembered', (tester) async {
      final until = DateTime.utc(2027, 6, 18);
      final repo = FakeRepo()
        ..entitlementAnswer = Entitlement(isPremium: false, accountPremium: true, premiumUntil: until, device: DeviceAccess.limit)
        ..deviceList = DeviceList(
          devices: [
            for (final id in ['a', 'b', 'c']) PremiumDevice(id: id, platform: 'ios', name: 'iPhone $id', lastSeen: now),
          ],
          max: 3,
          removalsLeft: 3,
          thisDevice: DeviceAccess.limit,
        );
      final h = await pumpApp(tester, location: '/profile', now: now, repo: repo, prefs: {'onboarded': true});
      final router = GoRouter.of(tester.element(find.byType(Scaffold).first));
      final auth = FakeAuth();
      final startup = PremiumStartup(h.container, router: () => router)..start(auth);
      addTearDown(startup.dispose);
      await tester.pumpAndSettle();
      expect(find.text('Premium is already on 3 devices'), findsOneWidget);
      expect(repo.calls, contains('entitlement'));

      await tester.tap(find.byKey(const ValueKey('device-limit-free')));
      await tester.pumpAndSettle();
      expect(find.text('Premium is already on 3 devices'), findsNothing);

      // A later refresh with the same Premium period does not open it again.
      await h.container.read(entitlementProvider.notifier).refresh();
      await tester.pumpAndSettle();
      expect(find.text('Premium is already on 3 devices'), findsNothing);

      // Signing in to another account starts from Free and asks the server again.
      repo.calls.clear();
      repo.entitlementAnswer = Entitlement.free;
      auth.switchTo(auth.state); // the auth stream starts with the current state
      auth.switchTo(const AuthState(AuthKind.account, uid: 'u-2'));
      await tester.pumpAndSettle();
      expect(repo.calls, contains('entitlement'));
      expect(h.container.read(entitlementProvider).hasAccountPremium, isFalse);

      // Coming back to the app right after a refresh does not ask the server again.
      repo.calls.clear();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(repo.calls, isNot(contains('entitlement')));
    });

    test('device ids live on the device', () async {
      SharedPreferences.setMockInitialValues({});
      final local = LocalStore(await SharedPreferences.getInstance());
      final id = local.deviceId;
      expect(id, isNotEmpty);
      expect(local.deviceId, id);
      final c = ProviderContainer(overrides: [localStoreProvider.overrideWithValue(local), repositoryProvider.overrideWithValue(FakeRepo())]);
      addTearDown(c.dispose);
      expect(c.read(entitlementProvider).isPremium, isFalse);
      unawaited(c.read(entitlementProvider.notifier).refresh());
    });
  });
}
