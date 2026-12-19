import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/growth.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/growth/invite_screen.dart';
import 'package:solo_tube/models/growth.dart';
import 'package:solo_tube/theme/app_theme.dart';

import '../support/fakes.dart' show FakeAuth;
import '../support/harness.dart' show loadFonts;
import 'fakes.dart';

const _account = AuthState(AuthKind.account, uid: 'u1', displayName: 'Minh Anh');

class InviteApp {
  InviteApp(this.container, this.auth, this.growth);
  final ProviderContainer container;
  final FakeAuth auth;
  final FakeGrowth growth;
}

/// The Invite screen on a 390 × 844 phone, with a sign-in placeholder route.
Future<InviteApp> pumpInvite(
  WidgetTester tester, {
  FakeGrowth? growth,
  AuthState auth = _account,
  Map<String, Object> prefs = const {},
  bool light = false,
  String location = '/invite',
}) async {
  await tester.runAsync(loadFonts);
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues(prefs);
  final local = LocalStore(await SharedPreferences.getInstance());
  final fakeAuth = FakeAuth(state: auth);
  final g = growth ?? FakeGrowth();
  final container = ProviderContainer(
    overrides: [localStoreProvider.overrideWithValue(local), authServiceProvider.overrideWithValue(fakeAuth), growthRepositoryProvider.overrideWithValue(g)],
  );
  addTearDown(container.dispose);
  final router = GoRouter(
    initialLocation: location,
    routes: [
      GoRoute(
        path: '/profile',
        builder: (_, _) => const Scaffold(body: Text('route:profile')),
      ),
      GoRoute(
        path: '/invite',
        builder: (_, s) => InviteScreen(code: s.uri.queryParameters['code']),
      ),
      GoRoute(
        path: '/signin',
        builder: (context, _) => Scaffold(
          body: TextButton(
            onPressed: () {
              fakeAuth.switchTo(_account);
              context.pop();
            },
            child: const Text('fake sign in'),
          ),
        ),
      ),
    ],
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        themeMode: light ? ThemeMode.light : ThemeMode.dark,
        routerConfig: router,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return InviteApp(container, fakeAuth, g);
}

List<String> mockClipboard(WidgetTester tester) {
  final copied = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
    return null;
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return copied;
}

void main() {
  for (final light in [false, true]) {
    testWidgets('signed in (${light ? 'light' : 'dark'}): link, copy, friends, earned, how it works; fits a phone', (tester) async {
      final copied = mockClipboard(tester);
      await pumpInvite(tester, light: light);
      expect(tester.takeException(), isNull);
      expect(find.text('Invite friends'), findsOneWidget);
      expect(find.text('Give 100, get 100'), findsOneWidget);
      expect(find.text('solo.test/i/MINH4K7'), findsOneWidget);
      expect(find.text('+200 earned'), findsOneWidget);
      expect(find.text('Linh Tran'), findsOneWidget);
      expect(find.text('A friend'), findsOneWidget, reason: 'a friend without a display name');
      expect(find.text('+100 each'), findsOneWidget);
      expect(find.text('+100 for them'), findsOneWidget, reason: 'past the cap only the friend got a bonus');

      await tester.tap(find.text('Copy'));
      await tester.pump();
      expect(copied, ['https://solo.test/i/MINH4K7']);
      expect(find.text('Invite link copied'), findsOneWidget);

      await tester.scrollUntilVisible(find.text('How it works'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Have a code?'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final light in [false, true]) {
    testWidgets('a friend who has not used the app yet: Pending, and the rule is explained (${light ? 'light' : 'dark'})', (tester) async {
      final info = ReferralInfo.fromJson({
        'code': 'MINH4K7',
        'url': 'https://solo.test/i/MINH4K7',
        'joined': 2,
        'rewarded': 1,
        'pending': 1,
        'bonus_earned': 100,
        'friends': [
          {'name': 'Bao', 'joined_at': '2026-12-17T00:00:00Z', 'rewarded': true, 'pending': true},
          {'name': 'Linh Tran', 'joined_at': '2026-12-01T00:00:00Z', 'rewarded': true},
        ],
      });
      await pumpInvite(
        tester,
        growth: FakeGrowth(info: info),
        light: light,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Pending'), findsOneWidget);
      expect(find.text('+100 each'), findsOneWidget);
      expect(find.byKey(const ValueKey('invite-pending-note')), findsOneWidget);
      await tester.scrollUntilVisible(find.textContaining('They get +100 free translations right away'), 200, scrollable: find.byType(Scrollable).first);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Have a code?: a typed code is claimed with this install; refusals are explained', (tester) async {
    final app = await pumpInvite(tester);
    await tester.scrollUntilVisible(find.byKey(const ValueKey('invite-code-field')), 200, scrollable: find.byType(Scrollable).first);

    app.growth.redeemError = 'own_code';
    await tester.enterText(find.byKey(const ValueKey('invite-code-field')), 'minh-4k7');
    await tester.tap(find.byKey(const ValueKey('invite-code-apply')));
    await tester.pumpAndSettle();
    expect(app.growth.redeemed.last.$1, 'MINH4K7');
    expect(find.text("That's your own code. Share it with a friend instead."), findsOneWidget);

    app.growth.redeemError = null;
    await tester.enterText(find.byKey(const ValueKey('invite-code-field')), 'abcd 234');
    await tester.tap(find.byKey(const ValueKey('invite-code-apply')));
    await tester.pumpAndSettle();
    expect(app.growth.redeemed.last.$1, 'ABCD234');
    expect(app.growth.redeemed.last.$2, isNotEmpty);
    await tester.scrollUntilVisible(find.byKey(const ValueKey('invite-claimed')), -200, scrollable: find.byType(Scrollable).first);
    expect(find.text('+100 translations added'), findsOneWidget);
    expect(find.text('Thanks to Linh Tran’s invite.'), findsOneWidget);
    expect(find.byKey(const ValueKey('invite-code-field')), findsNothing, reason: 'one invite per account');
  });

  testWidgets('a code that is not a code is caught before the server', (tester) async {
    final app = await pumpInvite(tester);
    await tester.scrollUntilVisible(find.byKey(const ValueKey('invite-code-field')), 200, scrollable: find.byType(Scrollable).first);
    await tester.enterText(find.byKey(const ValueKey('invite-code-field')), 'hi!');
    await tester.tap(find.byKey(const ValueKey('invite-code-apply')));
    await tester.pumpAndSettle();
    expect(app.growth.redeemed, isEmpty);
    expect(find.byKey(const ValueKey('invite-error')), findsOneWidget);
  });

  testWidgets('an invite link opened in the app: the code waits on top, Claim +100 claims it', (tester) async {
    final app = await pumpInvite(tester, location: '/invite?code=abcd234');
    expect(find.byKey(const ValueKey('invite-pending')), findsOneWidget);
    expect(find.text('Claim +100 free translations with code ABCD234'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('invite-claim')));
    await tester.pumpAndSettle();
    expect(app.growth.redeemed.single.$1, 'ABCD234');
    expect(find.byKey(const ValueKey('invite-pending')), findsNothing);
    expect(find.text('+100 translations added'), findsOneWidget);
    expect(app.container.read(pendingInviteProvider), isNull);
  });

  testWidgets('a link invite the server refuses says why on its card, and can be tried again', (tester) async {
    final app = await pumpInvite(tester, location: '/invite?code=abcd234');
    app.growth.redeemError = 'rate_limited'; // the code is kept for a later try
    await tester.tap(find.byKey(const ValueKey('invite-claim')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byKey(const ValueKey('invite-pending')), matching: find.text('Too many tries. Try again in an hour.')), findsOneWidget);
    app.growth.redeemError = null;
    await tester.tap(find.byKey(const ValueKey('invite-claim')));
    await tester.pumpAndSettle();
    expect(find.text('+100 translations added'), findsOneWidget);
  });

  testWidgets('an account that can no longer claim drops a pending code quietly', (tester) async {
    final at = DateTime.now().millisecondsSinceEpoch;
    final app = await pumpInvite(
      tester,
      growth: FakeGrowth(
        info: referralInfo(
          canRedeem: false,
          redeemed: const Redemption(code: 'OLDC0DE', inviterName: 'Quang Huy', bonus: 100),
        ),
      ),
      prefs: {
        'pending_invite': jsonEncode({'code': 'ABCD234', 'at': at}),
      },
    );
    expect(find.byKey(const ValueKey('invite-pending')), findsNothing);
    expect(app.container.read(pendingInviteProvider), isNull);
    await tester.scrollUntilVisible(find.text('You joined with Quang Huy’s invite'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.byKey(const ValueKey('invite-code-field')), findsNothing);
  });

  testWidgets('guests: sign in for a link; a code is kept and claimed right after sign-in', (tester) async {
    final app = await pumpInvite(tester, auth: const AuthState(AuthKind.guest, uid: 'g1'));
    expect(find.text('Sign in to get your link'), findsOneWidget);
    expect(find.text('solo.test/i/MINH4K7'), findsNothing);

    await tester.scrollUntilVisible(find.byKey(const ValueKey('invite-code-field')), 200, scrollable: find.byType(Scrollable).first);
    await tester.enterText(find.byKey(const ValueKey('invite-code-field')), 'abcd234');
    await tester.tap(find.byKey(const ValueKey('invite-code-apply')));
    await tester.pumpAndSettle();
    expect(app.container.read(pendingInviteProvider)?.code, 'ABCD234');
    expect(find.text('fake sign in'), findsOneWidget, reason: 'a guest signs in first');
    expect(app.growth.redeemed, isEmpty);

    await tester.tap(find.text('fake sign in'));
    await tester.pumpAndSettle();
    expect(app.growth.redeemed.single.$1, 'ABCD234', reason: 'claimed as soon as the account exists');
    expect(find.text('+100 translations added'), findsOneWidget);
  });

  testWidgets('guest with a pending code: Sign in to claim', (tester) async {
    final at = DateTime.now().millisecondsSinceEpoch;
    final app = await pumpInvite(
      tester,
      auth: const AuthState(AuthKind.guest, uid: 'g1'),
      prefs: {
        'pending_invite': jsonEncode({'code': 'ABCD234', 'at': at}),
      },
    );
    expect(find.text('Sign in to claim'), findsOneWidget);
    await tester.tap(find.text('Sign in to claim'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('fake sign in'));
    await tester.pumpAndSettle();
    expect(app.growth.redeemed.single.$1, 'ABCD234');
  });

  for (final light in [false, true]) {
    testWidgets('static preview (${light ? 'light' : 'dark'}): explains invites work in the app, shows an opened code', (tester) async {
      final copied = mockClipboard(tester);
      await pumpInvite(
        tester,
        growth: FakeGrowth(online: false),
        auth: const AuthState(AuthKind.guest, uid: 'g1'),
        location: '/invite?code=MINH4K7',
        light: light,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Invites work in the Solo Tube app'), findsOneWidget);
      expect(find.text('Sign in to get your link'), findsNothing, reason: 'no sign-in in the preview');
      expect(find.text('MINH4K7'), findsOneWidget);
      await tester.tap(find.text('Copy'));
      await tester.pump();
      expect(copied, ['MINH4K7']);
    });
  }

  for (final online in [false, true]) {
    testWidgets('a bad invite link (/i/xx) says so and keeps the earlier code (${online ? 'app' : 'static'})', (tester) async {
      final at = DateTime.now().subtract(const Duration(hours: 1)).millisecondsSinceEpoch;
      final app = await pumpInvite(
        tester,
        growth: FakeGrowth(online: online),
        auth: const AuthState(AuthKind.guest, uid: 'g1'),
        prefs: {
          'pending_invite': jsonEncode({'code': 'ABC2345', 'at': at}),
        },
        location: '/invite?code=xx',
      );
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('invite-bad-link')), findsOneWidget);
      expect(find.text('This invite link isn’t valid'), findsOneWidget);
      expect(find.textContaining('“xx” isn’t an invite code'), findsOneWidget);
      expect(find.textContaining('Your earlier code ABC2345 is still saved.'), findsOneWidget);
      expect(app.container.read(pendingInviteProvider)?.code, 'ABC2345');
    });
  }

  testWidgets('a good invite link shows no bad-link note', (tester) async {
    await pumpInvite(
      tester,
      growth: FakeGrowth(online: false),
      auth: const AuthState(AuthKind.guest, uid: 'g1'),
      location: '/invite?code=MINH4K7',
    );
    expect(find.byKey(const ValueKey('invite-bad-link')), findsNothing);
  });

  testWidgets('a server error offers a retry', (tester) async {
    final g = _FailingGrowth();
    await pumpInvite(tester, growth: g);
    expect(find.text("Couldn't load your invite link"), findsOneWidget);
    g.fail = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('solo.test/i/MINH4K7'), findsOneWidget);
  });


  testWidgets('Share invite opens the share sheet with the link; no sheet: copied instead', (tester) async {
    MethodCall? shared;
    var sheet = true;
    const channel = MethodChannel('dev.fluttercommunity.plus/share');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      if (!sheet) throw PlatformException(code: 'none');
      shared = c;
      return 'dev.fluttercommunity.plus/share/success';
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    final copied = mockClipboard(tester);
    await pumpInvite(tester);
    await tester.tap(find.byKey(const ValueKey('invite-share')));
    await tester.pumpAndSettle();
    final args = shared!.arguments as Map;
    expect(args['text'], allOf(contains('+100 free translations'), endsWith('\nhttps://solo.test/i/MINH4K7')));
    expect(args['subject'], 'Join me on Solo Tube');
    expect(args['originWidth'], greaterThan(0), reason: 'the iPad popover points at the button');
    expect(find.text('Link copied'), findsNothing);

    sheet = false;
    await tester.tap(find.byKey(const ValueKey('invite-share')));
    await tester.pump();
    await tester.pump();
    expect(copied.single, contains('https://solo.test/i/MINH4K7'));
    expect(find.text('Link copied'), findsOneWidget);
  });

  testWidgets('a clipboard that refuses says it could not copy', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') throw PlatformException(code: 'denied');
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await pumpInvite(tester);
    await tester.tap(find.text('Copy'));
    await tester.pump();
    expect(find.text("Couldn't copy on this device."), findsOneWidget);
  });

  testWidgets('no friends yet, or more friends than the list shows', (tester) async {
    await pumpInvite(tester, growth: FakeGrowth(info: referralInfo(friends: const [])));
    expect(find.text('No friends yet. When someone signs up with your link, they show up here.'), findsOneWidget);
    expect(find.text('+0 earned'), findsOneWidget);

    final info = ReferralInfo.fromJson({
      'code': 'MINH4K7',
      'url': 'https://solo.test/i/MINH4K7',
      'joined': 5,
      'rewarded': 2,
      'bonus_earned': 200,
      'friends': [
        {'name': 'Bao', 'joined_at': '2026-12-17T00:00:00Z', 'rewarded': true},
        {'name': 'Linh Tran', 'joined_at': '2026-12-01T00:00:00Z', 'rewarded': true},
      ],
    });
    await pumpInvite(tester, growth: FakeGrowth(info: info));
    expect(find.text('and 3 more'), findsOneWidget);
  });

  testWidgets('a claim that fails without an answer says to check the connection', (tester) async {
    final app = await pumpInvite(tester, growth: _Offline());
    await tester.scrollUntilVisible(find.byKey(const ValueKey('invite-code-field')), 200, scrollable: find.byType(Scrollable).first);
    await tester.enterText(find.byKey(const ValueKey('invite-code-field')), 'abcd234');
    await tester.tap(find.byKey(const ValueKey('invite-code-apply')));
    await tester.pumpAndSettle();
    expect(app.growth.redeemed.single.$1, 'ABCD234');
    expect(find.text(const RedeemException('offline').message), findsOneWidget);
    expect(find.byKey(const ValueKey('invite-code-field')), findsOneWidget, reason: 'they can try again');
  });
}

class _Offline extends FakeGrowth {
  @override
  Future<RedeemResult> redeem(String code, {required String deviceId}) async {
    redeemed.add((code, deviceId));
    throw Exception('socket closed');
  }
}

class _FailingGrowth extends FakeGrowth {
  bool fail = true;
  @override
  Future<ReferralInfo> referral() async {
    if (fail) throw Exception('offline');
    return super.referral();
  }
}
