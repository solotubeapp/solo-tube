import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/app_frame.dart';
import 'package:solo_tube/features/player/player_screen.dart';
import 'package:solo_tube/features/player/player_session.dart';

import '../support/player_harness.dart';

/// QA round 8: the web's cover over YouTube's centre control (landscape, size,
/// buffering, loops), the player during an ad, and a narrow scrubber.
void main() {
  tearDown(() {
    AppFrame.fullWindow.reset();
    AppFrame.modals.reset();
    PlayerSession.web = false;
  });

  const sideways = Size(844, 390);
  final playPause = find.byKey(const ValueKey('play-pause'));
  final ring = find.byKey(const ValueKey('play-pause-loading'));

  PlayerSession session(WidgetTester t) => t.widget<PlayerOverlay>(find.byType(PlayerOverlay)).session;
  Rect video(WidgetTester t) => t.getRect(find.byType(PlayerOverlay));

  /// The size of the round disc inside the play / pause button nearest the
  /// middle of the picture.
  Rect centreDisc(WidgetTester t) {
    final centre = video(t).center;
    Rect? best;
    for (final e in playPause.evaluate()) {
      final material = find.descendant(of: find.byWidget(e.widget), matching: find.byType(Material));
      final r = t.getRect(material.first);
      if (best == null || (r.center - centre).distance < (best.center - centre).distance) best = r;
    }
    return best!;
  }

  group('centreCoverSize (QA round 8 iPad M3)', () {
    test('about 0.18 of the player\'s width, within 60..160', () {
      expect(centreCoverSize(390), greaterThanOrEqualTo(72), reason: 'a phone: as before');
      expect(centreCoverSize(820), greaterThanOrEqualTo(0.18 * 820), reason: 'iPad inline');
      expect(centreCoverSize(693), greaterThanOrEqualTo(0.18 * 693), reason: 'a sideways phone');
      expect(centreCoverSize(1366), 160, reason: 'large fullscreen: capped');
      expect(centreCoverSize(232), 60, reason: 'a small clip box: at least 60');
    });
  });

  group('the cover over YouTube\'s centre control, landscape (QA round 8 iPhone M1)', () {
    testWidgets('sideways phone, controls up after Play: play / pause in the middle, sized to the picture', (t) async {
      PlayerSession.web = true;
      final h = await pumpPlayer(t, view: sideways);
      await t.pump();
      await h.at(1);
      await h.state(1);
      await t.pump(const Duration(milliseconds: 500));
      expect(session(t).youtubeCentreUp, isTrue);
      final v = video(t);
      final disc = centreDisc(t);
      expect((disc.center - v.center).distance, lessThan(1), reason: 'over YouTube\'s centre control');
      expect(disc.width, greaterThanOrEqualTo(0.18 * v.width));
      // Not also in the bottom bar.
      expect(playPause.evaluate().where((e) => t.getRect(find.byWidget(e.widget)).center.dy > v.bottom - 80), isEmpty);
      expect(t.takeException(), isNull);
      await closePlayer(t);
    });

    testWidgets('paused, sideways: play stands in the middle too', (t) async {
      PlayerSession.web = true;
      final h = await pumpPlayer(t, view: sideways);
      await t.pump();
      await h.at(1);
      await h.state(1);
      await h.state(2);
      await t.pump(const Duration(seconds: 7)); // YouTube's seek/start timer is over
      final v = video(t);
      final disc = centreDisc(t);
      expect((disc.center - v.center).distance, lessThan(1));
      expect(find.bySemanticsLabel('Play'), findsWidgets);
      await closePlayer(t);
    });

    testWidgets('natively the short landscape layout keeps play / pause in the bar', (t) async {
      final h = await pumpPlayer(t, view: sideways);
      await t.pump();
      await h.at(1);
      await h.state(2);
      final v = video(t);
      expect(playPause.evaluate().map((e) => t.getRect(find.byWidget(e.widget)).center.dy), everyElement(greaterThan(v.bottom - 80)));
      await closePlayer(t);
    });

    testWidgets('an iPad\'s inline cover grows with the picture', (t) async {
      PlayerSession.web = true;
      final h = await pumpPlayer(t, view: const Size(820, 1180), screen: 820);
      await t.pump();
      await h.at(1);
      await h.state(1);
      await t.pump(const Duration(seconds: 5)); // the controls fade; the cover stays
      expect(session(t).youtubeCentreUp, isTrue);
      final v = video(t);
      expect(centreDisc(t).width, greaterThanOrEqualTo(0.18 * v.width));
      await closePlayer(t);
    });
  });

  group('buffering (QA round 8 iPad M1, iPhone L2)', () {
    testWidgets('a short buffer keeps Pause; a long one shows a loading ring, still a pause button', (t) async {
      PlayerSession.web = true;
      final semantics = t.ensureSemantics();
      final h = await pumpPlayer(t);
      await h.at(1);
      await h.state(1);
      await t.pump(const Duration(seconds: 6));
      await h.state(3); // a seek: YouTube buffers
      expect(find.bySemanticsLabel('Play'), findsNothing, reason: 'no Pause, Play, Pause flicker');
      expect(find.bySemanticsLabel('Pause'), findsWidgets);
      expect(ring, findsNothing);
      await t.pump(const Duration(milliseconds: 700));
      expect(ring, findsWidgets, reason: 'it lasts: loading');
      expect(find.bySemanticsLabel('Play'), findsNothing);
      // A tap pauses (it does not ask YouTube to play).
      session(t).togglePlay();
      await t.pump();
      expect(h.page.scripts.last, contains('pauseVideo'));
      await h.state(1);
      expect(ring, findsNothing);
      semantics.dispose();
      await closePlayer(t);
    });
  });

  group('looping a short sentence (QA round 8 iPhone L1)', () {
    testWidgets('the cover does not stay up for the whole loop', (t) async {
      PlayerSession.web = true;
      final h = await pumpPlayer(t);
      await h.at(0.5);
      await h.state(1);
      session(t).setLoop(true);
      var down = false;
      // The 4 s first sentence loops for 30 s: every loop is a seek back.
      for (var i = 0; i < 30 && !down; i++) {
        final t0 = (i % 4) + 0.5;
        await h.at(t0 >= 3.5 ? 3.97 : t0);
        await t.pump(const Duration(seconds: 1));
        if (!session(t).youtubeCentreUp) down = true;
      }
      expect(down, isTrue);
      // The learner's own seek still raises it.
      await session(t).seekTo(4);
      await t.pump();
      expect(session(t).youtubeCentreUp, isTrue);
      await closePlayer(t);
    });
  });

  group('ads', () {
    Future<void> startAd(WidgetTester t, PlayerHarness h) async {
      h.page.probe = jsonEncode({'s': 1, 't': 0.5, 'd': 30, 'v': 'adVideo0001'});
      for (var i = 0; i < 8; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await t.pump(const Duration(milliseconds: 500));
      }
    }

    testWidgets('a screen reader is told an ad plays; the band under the video is a live region (QA round 8 iPad L2)', (t) async {
      final semantics = t.ensureSemantics();
      final h = await pumpPlayer(t);
      await h.state(1);
      t.takeAnnouncements();
      await startAd(t, h);
      expect(t.takeAnnouncements().map((a) => a.message), contains(adNotice));
      final band = find.bySemanticsLabel(adNotice);
      expect(band, findsOneWidget);
      expect(t.getSemantics(band).flagsCollection.isLiveRegion, isTrue);
      // Nothing over the picture says it (a node there takes the ad's taps on the web).
      expect(t.getRect(band).top, greaterThanOrEqualTo(video(t).bottom));
      semantics.dispose();
      await closePlayer(t);
    });

    testWidgets('fullscreen with a band above the picture: Exit fullscreen and the label sit in it (QA round 8 iPad L2, L3)', (t) async {
      final semantics = t.ensureSemantics();
      final web = FakeWebFullscreen();
      final h = await pumpPlayer(t, view: const Size(1180, 820), screen: 820, web: web);
      await t.pump();
      await tapOverVideo(t, find.bySemanticsLabel('Fullscreen'));
      await h.at(5);
      await h.state(1);
      await startAd(t, h);
      final v = video(t);
      expect(v.top, greaterThan(adBandMin));
      final exit = find.bySemanticsLabel('Exit fullscreen');
      expect(exit, findsOneWidget);
      expect(find.bySemanticsLabel('Back'), findsNothing, reason: 'it leaves fullscreen, and says so');
      expect(t.getRect(exit).bottom, lessThanOrEqualTo(v.top), reason: 'in the band, off YouTube\'s ad bar');
      final label = find.byKey(const ValueKey('ad-label'));
      expect(label, findsOneWidget);
      expect(t.getRect(label).bottom, lessThanOrEqualTo(v.top));
      await t.tap(exit);
      await t.pump();
      expect(web.exits, 1);
      semantics.dispose();
      await closePlayer(t);
    });

    testWidgets('fullscreen with no band (a wide window): the way out over the picture says Exit fullscreen', (t) async {
      final semantics = t.ensureSemantics();
      final web = FakeWebFullscreen();
      final h = await pumpPlayer(t, view: const Size(1366, 768), screen: 768, web: web);
      await t.pump();
      await tapOverVideo(t, find.bySemanticsLabel('Fullscreen'));
      await h.at(5);
      await h.state(1);
      await startAd(t, h);
      expect(find.bySemanticsLabel('Exit fullscreen'), findsOneWidget);
      expect(find.bySemanticsLabel('Back'), findsNothing);
      semantics.dispose();
      await closePlayer(t);
    });
  });

  testWidgets('a small phone sideways with the transcript open: times instead of a bar with no width (QA round 8 Android L1)', (t) async {
    final h = await pumpPlayer(t, view: const Size(640, 360), screen: 360);
    await t.pump();
    await h.at(5);
    await h.state(2);
    await tapOverVideo(t, find.bySemanticsLabel('Transcript'));
    final times = find.byKey(const ValueKey('scrubber-times'));
    expect(times, findsOneWidget);
    expect(t.getSize(times).width, greaterThan(40));
    expect(t.takeException(), isNull);
    await closePlayer(t);
  });

}
