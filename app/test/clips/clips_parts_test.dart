// The parts of Clips the screen tests don't reach: a playing ad, the real
// YouTube playback and its factory, a failed player, a new playback under the ad
// announcer, the lines' room, FitColumn's intrinsic sizes, ClipEvent, and who owns
// saved clips across identities.
import 'dart:async';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/auth/local_auth.dart';
import 'package:solo_tube/core/platform/youtube_embed.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/clips/clip_logic.dart';
import 'package:solo_tube/features/clips/clip_player.dart';
import 'package:solo_tube/features/clips/clip_text.dart';
import 'package:solo_tube/features/clips/clip_view.dart';
import 'package:solo_tube/features/clips/clips_controller.dart';

import '../support/fake_webview.dart';
import '../support/fakes.dart' show FakeAuth;
import 'fakes.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('playback', () {
    test('an ad that plays is not the clip starting: no tap cover', () {
      final p = FakePlayback(makeClip('a'), onEvent: (_, _, _) {}, autoStart: false);
      addTearDown(p.dispose);
      p.needsTap = true;
      p.startAd();
      p.reportPlaying(true);
      expect(p.playing, isTrue);
      expect(p.needsTap, isFalse);
      expect(p.started, isFalse, reason: 'the ad playing is not the clip');
    });

    testWidgets('the app\'s factory makes a YouTube playback with its own embed, shown as its video', (t) async {
      FakeWebViewPlatform.install();
      rootBundle.evict(playerHtmlAsset);
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final events = <String>[];
      final p = c.read(clipPlaybackFactoryProvider)(makeClip('a'), onEvent: (_, e, _) => events.add(e.type), rate: 1.25);
      expect(p, isA<YoutubeClipPlayback>());
      final y = p as YoutubeClipPlayback;
      expect(y.embed, isA<IframeYoutubeEmbed>());
      expect(y.rate, 1.25);
      await t.pumpWidget(MaterialApp(home: Builder(builder: y.buildVideo)));
      expect(find.byWidgetPredicate((w) => w.runtimeType.toString() == '_EmbedView'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      y.dispose();
      await t.pump(const Duration(seconds: 31)); // closing waits for a player that never became ready
    });

    test('ClipEvent says what it is', () {
      expect(const ClipEvent('clip_view', {'sec': 3}).toString(), 'ClipEvent(clip_view, {sec: 3})');
    });
  });

  group('ClipView', () {
    Future<void> pumpView(WidgetTester t, ClipPlayback pb, {ValueNotifier<double?>? room}) async {
      t.view.physicalSize = const Size(390, 844) * 3;
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      SharedPreferences.setMockInitialValues({});
      final local = await LocalStore.open();
      final actions = ClipActions(onWord: (_, _, _, _) {}, onSpeed: (_) {}, onSave: (_) {}, onShare: (_) {}, onFollow: (_) {}, onWatchFull: (_) {});
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            localStoreProvider.overrideWithValue(local),
            authServiceProvider.overrideWithValue(LocalAuthService(local)),
            repositoryProvider.overrideWithValue(FakeRepo()),
            silentPronouncer,
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ClipView(clip: pb.clip, playback: pb, actions: actions, linesRoom: room),
            ),
          ),
        ),
      );
      await t.pump();
    }

    testWidgets('a player that failed says so over the video', (t) async {
      final pb = FakePlayback(makeClip('a'), onEvent: (_, _, _) {});
      addTearDown(pb.dispose);
      await pumpView(t, pb);
      pb.fail();
      await t.pump();
      expect(find.byWidgetPredicate((w) => w is Container && w.color == Colors.black.withValues(alpha: 0.6)), findsOneWidget);
    });

    testWidgets('a new playback for the clip: the ad announcer listens to it instead', (t) async {
      final a = FakePlayback(makeClip('a'), onEvent: (_, _, _) {});
      final b = FakePlayback(makeClip('a'), onEvent: (_, _, _) {});
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      final semantics = t.ensureSemantics();
      await pumpView(t, a);
      await pumpView(t, b);
      t.takeAnnouncements();
      a.startAd();
      await t.pump();
      expect(t.takeAnnouncements(), isEmpty, reason: 'the old playback is not listened to');
      b.startAd();
      await t.pump();
      expect(t.takeAnnouncements().map((e) => e.message), contains(clipAdNotice));
      semantics.dispose();
    });

    testWidgets('a phone page keeps no room under the lines: a stale room is cleared', (t) async {
      final pb = FakePlayback(makeClip('a'), onEvent: (_, _, _) {});
      addTearDown(pb.dispose);
      final room = ValueNotifier<double?>(120);
      await pumpView(t, pb, room: room);
      await t.pump();
      expect(room.value, isNull);
    });
  });

  group('FitColumn', () {
    Widget column() => const FitColumn(
      children: [
        SizedBox(width: 120, height: 30),
        FitChild(optional: 1, child: SizedBox(width: 80, height: 20)),
      ],
    );

    testWidgets('its intrinsic sizes add up the heights and take the widest child', (t) async {
      await t.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: Center(child: column())));
      final box = t.renderObject<RenderBox>(find.byType(FitColumn));
      expect(box.getMinIntrinsicHeight(300), 50);
      expect(box.getMaxIntrinsicHeight(300), 50);
      expect(box.getMinIntrinsicWidth(100), 120);
      expect(box.getMaxIntrinsicWidth(100), 120);
    });

    testWidgets('its baseline is its first child\'s, as a Column\'s', (t) async {
      Future<double> top(Widget column) async {
        await t.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: Baseline(baseline: 40, baselineType: TextBaseline.alphabetic, child: column),
            ),
          ),
        );
        return t.getTopLeft(find.text('Hello')).dy;
      }

      const children = [Text('Hello', style: TextStyle(fontSize: 10)), SizedBox(height: 10)];
      final fit = await top(const FitColumn(children: children));
      final column = await top(const Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: children));
      expect(fit, column);
      expect(fit, greaterThan(20), reason: 'moved down so the text sits on the baseline');
    });

    testWidgets('a FitChild outside a FitColumn is a clear error', (t) async {
      await t.pumpWidget(const Directionality(textDirection: TextDirection.ltr, child: Column(children: [FitChild(child: SizedBox())])));
      final e = t.takeException();
      expect('$e', contains('FitColumn'));
    });
  });

  group('saved clips owner', () {
    Future<(ProviderContainer, LocalStore, FakeAuth, FakeRepo)> signedIn(AuthState who) async {
      final auth = FakeAuth(state: who);
      final repo = FakeRepo()..caller = () => auth.current.uid;
      SharedPreferences.setMockInitialValues({});
      final local = await LocalStore.open();
      final c = ProviderContainer(
        overrides: [
          localStoreProvider.overrideWithValue(local),
          repositoryProvider.overrideWithValue(repo),
          authServiceProvider.overrideWithValue(auth),
        ],
      );
      addTearDown(c.dispose);
      final sub = c.listen(savedClipsProvider, (_, _) {});
      addTearDown(sub.close);
      await settle();
      return (c, local, auth, repo);
    }

    test('a guest who links a sign-in method keeps the same list, now an account\'s', () async {
      final (c, local, auth, _) = await signedIn(const AuthState(AuthKind.guest, uid: 'u1'));
      await c.read(savedClipsProvider.notifier).toggle(makeClip('a'));
      await settle();
      expect(local.savedClipsOwner, (uid: 'u1', guest: true));
      auth.switchTo(const AuthState(AuthKind.account, uid: 'u1', email: 'u@example.com'));
      await settle();
      expect(local.savedClipsOwner, (uid: 'u1', guest: false));
      expect(c.read(savedClipsProvider).single.id, 'a', reason: 'the same list');
    });

    test('unsent saves are kept for the last ${SavedClipsNotifier.maxParked} accounts only', () async {
      final (c, local, auth, repo) = await signedIn(const AuthState(AuthKind.account, uid: 'acct-0'));
      repo.saveError = Exception('offline');
      for (var i = 0; i <= SavedClipsNotifier.maxParked + 1; i++) {
        if (i > 0) auth.switchTo(AuthState(AuthKind.account, uid: 'acct-$i'));
        await settle();
        await c.read(savedClipsProvider.notifier).toggle(makeClip('c$i'));
        await settle();
      }
      auth.switchTo(const AuthState(AuthKind.account, uid: 'acct-last'));
      await settle();
      expect(local.parkedClipSaves.keys, ['acct-2', 'acct-3', 'acct-4', 'acct-5', 'acct-6']);
    });

    test('a save that ends after a switch sends the new identity\'s saves next', () async {
      final (c, _, auth, repo) = await signedIn(accountA);
      repo.saveGate = Completer<void>();
      await c.read(savedClipsProvider.notifier).toggle(makeClip('a'));
      await settle();
      auth.switchTo(accountB);
      await settle();
      await c.read(savedClipsProvider.notifier).toggle(makeClip('b')); // waits: a sync is running
      await settle();
      expect(repo.saveCalls, isEmpty);
      repo.saveGate!.complete();
      repo.saveGate = null;
      for (var i = 0; i < 5; i++) {
        await settle();
      }
      expect(repo.saveCalls, [('a', true), ('b', true)]);
      expect(repo.saveCallers.last, 'acct-b');
    });
  });
}

const accountA = AuthState(AuthKind.account, uid: 'acct-a', email: 'a@example.com');
const accountB = AuthState(AuthKind.account, uid: 'acct-b', email: 'b@example.com');
