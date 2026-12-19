import 'dart:convert';
import 'dart:ui' show Tristate;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/app_frame.dart';
import 'package:solo_tube/features/player/hidden_controls.dart';
import 'package:solo_tube/features/player/player_screen.dart';
import 'package:solo_tube/features/player/subtitle_band.dart';
import 'package:solo_tube/features/player/transcript.dart';
import 'package:solo_tube/features/translate/word_sheet.dart';
import 'package:solo_tube/widgets/speed_choices.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../support/player_harness.dart';
import '../support/touch_area.dart';

/// QA round 7: the player before YouTube is ready, during an ad, under a side
/// panel, under another page, and its sheets on a tablet.
void main() {
  tearDown(() {
    AppFrame.fullWindow.reset();
    AppFrame.modals.reset();
  });

  const sideways = Size(844, 390);
  final pending = find.byType(PlayerPending);
  final loading = find.byKey(const ValueKey('player-loading'));
  final retry = find.byKey(const ValueKey('player-retry'));
  final overlaySubs = find.byKey(const ValueKey('overlay-subtitles'));

  /// The info line's time under the video ("0:13 / 5:00").
  String shownTime(WidgetTester t) => t.widgetList<Text>(find.textContaining(' / 5:00')).first.data!;

  /// YouTube gives up on a player that is not ready in 30 s; the session loads the
  /// page again once natively, then says so.
  Future<void> waitUntilStuck(WidgetTester t) async {
    for (var i = 0; i < 70; i++) {
      await t.pump(const Duration(seconds: 1));
    }
  }

  group('before YouTube is ready (QA round 7 iPhone M1)', () {
    testWidgets('upright: a loading sign over the cover; the covered controls are not offered to a screen reader', (t) async {
      final handle = t.ensureSemantics();
      final h = await pumpPlayer(t, cued: false);
      expect(loading, findsOneWidget);
      expect(t.getCenter(loading), t.getCenter(find.byType(YoutubePlayer)));
      expect(find.bySemanticsLabel('Loading the video'), findsOneWidget);
      expect(find.bySemanticsLabel('Play'), findsNothing, reason: 'under YouTube\'s cover');
      expect(find.bySemanticsLabel('Fullscreen'), findsNothing);
      expect(find.bySemanticsLabel('Back'), findsOneWidget, reason: 'the way out stays');
      // Cued: the cover goes, and so does the loading sign.
      h.page.send(h.playerId, {'StateChange': 5});
      await t.pump();
      await t.pump();
      expect(pending, findsNothing);
      expect(find.bySemanticsLabel('Play'), findsOneWidget);
      expect(find.bySemanticsLabel('Fullscreen'), findsOneWidget);
      handle.dispose();
      await closePlayer(t);
    });

    testWidgets('sideways: Back over the cover, and it leaves the video', (t) async {
      await pumpPlayer(t, view: sideways, cued: false);
      await t.pump();
      expect(loading, findsOneWidget);
      final back = find.descendant(of: pending, matching: find.bySemanticsLabel('Back'));
      expect(back, findsOneWidget);
      expect(sideways.contains(t.getCenter(back)), isTrue);
      await t.tap(back);
      await t.pumpAndSettle();
      expect(find.text('route:home'), findsOneWidget);
      await closePlayer(t);
    });

    testWidgets('sideways, never ready: "Tap to try again" shows over the picture, and works', (t) async {
      final handle = t.ensureSemantics();
      final h = await pumpPlayer(t, view: sideways, ready: false);
      await waitUntilStuck(t);
      expect(find.descendant(of: pending, matching: retry), findsOneWidget);
      expect(find.text("The video didn't load. Tap to try again."), findsOneWidget);
      expect(loading, findsNothing);
      // The hidden controls under the cover are not announced (QA round 7 iPad L4).
      expect(find.bySemanticsLabel('Play'), findsNothing);
      expect(find.byType(HiddenPlayerControls), findsNothing);
      final cues = h.page.scripts.where((s) => s.contains('cueVideoById')).length;
      // (Tapped through its handler: natively the plugin's own cover is drawn in an
      // overlay above the screen; a phone held sideways is a browser's.)
      t.widget<TextButton>(retry).onPressed!();
      await t.pump();
      expect(retry, findsNothing, reason: 'trying again');
      expect(loading, findsOneWidget);
      // The page answers this time.
      h.page.send(h.playerId, {'Ready': true});
      for (var i = 0; i < 20 && h.page.scripts.where((s) => s.contains('cueVideoById')).length == cues; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await t.pump();
      }
      expect(h.page.scripts.where((s) => s.contains('cueVideoById')).length, greaterThan(cues));
      handle.dispose();
      await closePlayer(t);
    });

    testWidgets('upright, never ready: the band under the video says so', (t) async {
      await pumpPlayer(t, ready: false);
      await waitUntilStuck(t);
      expect(retry, findsOneWidget);
      expect(find.descendant(of: pending, matching: retry), findsNothing, reason: 'the band says it, once');
      await closePlayer(t);
      await t.pump(const Duration(seconds: 30)); // the plugin's own wait on close
    });

    testWidgets('sideways: a video YouTube can\'t play says so over the picture', (t) async {
      final h = await pumpPlayer(t, view: sideways);
      await t.pump();
      h.page.send(h.playerId, {'PlayerError': 5});
      await t.pump();
      await t.pump();
      expect(find.descendant(of: pending, matching: find.text("YouTube can't play this video right now. Try another one.")), findsOneWidget);
      expect(find.descendant(of: pending, matching: find.bySemanticsLabel('Back')), findsOneWidget);
      await closePlayer(t);
    });
  });

  group('ads', () {
    Future<void> startAd(WidgetTester t, PlayerHarness h) async {
      h.page.probe = jsonEncode({'s': 1, 't': 0.5, 'd': 30, 'v': 'adVideo0001'});
      // The detector times its readings by the wall clock: let it pass too.
      for (var i = 0; i < 8; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await t.pump(const Duration(milliseconds: 500));
      }
    }

    testWidgets('sideways: the ad label says the video continues after it (no band to say it)', (t) async {
      final h = await pumpPlayer(t, view: sideways);
      await t.pump();
      await h.state(1);
      await startAd(t, h);
      expect(find.text('Ad · Your video continues after it.'), findsOneWidget);
      await closePlayer(t);
    });

    // QA round 7 iPad L5: with a screen reader on, the web gives every empty leaf
    // node an element that takes pointer events. The Slider's value-indicator
    // overlay (always shown, page-size) was one, over YouTube's frame: Skip could
    // not be tapped.
    testWidgets('no page-size empty node over the picture during an ad (a screen reader can reach Skip)', (t) async {
      final semantics = t.ensureSemantics();
      final h = await pumpPlayer(t);
      await h.state(1);
      List<String> blockers() {
        final out = <String>[];
        final video = t.getRect(find.byType(YoutubePlayer));
        void walk(SemanticsNode n, Matrix4 m) {
          final tr = n.transform == null ? m : (m.clone()..multiply(n.transform!));
          final r = MatrixUtils.transformRect(tr, n.rect);
          final d = n.getSemanticsData();
          final empty = d.label.isEmpty && d.value.isEmpty && d.actions == 0 && !d.flagsCollection.isButton;
          // Page-size, over the picture (the native player's own portal node, the
          // size of the video, is not on the web).
          if (n.childrenCount == 0 && empty && r.contains(video.center) && r.height > video.height * 2 && !n.isInvisible) out.add('$r');
          n.visitChildren((c) {
            walk(c, tr);
            return true;
          });
        }

        void owners(PipelineOwner o) {
          final root = o.semanticsOwner?.rootSemanticsNode;
          if (root != null) walk(root, Matrix4.identity());
          o.visitChildren(owners);
        }

        owners(t.binding.rootPipelineOwner);
        return out;
      }

      expect(blockers(), isNotEmpty, reason: 'the Slider\'s overlay node, while the video plays (Flutter takes those taps)');
      await startAd(t, h);
      expect(find.text('Ad. Your video continues after it.'), findsOneWidget);
      expect(find.byType(Slider), findsNothing);
      expect(find.byKey(const ValueKey('progress-ad')), findsOneWidget, reason: 'the bar still shows where the video is');
      expect(blockers(), isEmpty);
      semantics.dispose();
      await closePlayer(t);
    });

    testWidgets('upright: the band says it, the label stays short', (t) async {
      final h = await pumpPlayer(t);
      await h.state(1);
      await startAd(t, h);
      expect(find.text('Ad. Your video continues after it.'), findsOneWidget);
      expect(find.text('Ad'), findsOneWidget);
      await closePlayer(t);
    });

    testWidgets('a mid-roll ad starting at 0:00 leaves our time on screen (QA round 7 iPhone L1)', (t) async {
      final h = await pumpPlayer(t);
      await t.pump(const Duration(seconds: 3)); // long after the video was cued
      await h.state(1);
      await h.at(13);
      expect(shownTime(t), startsWith('0:13'));
      // The ad's clock reaches the app before the detector has seen the ad.
      await h.at(0);
      await h.at(0.2);
      expect(shownTime(t), startsWith('0:13'));
      expect(find.text('People built the first cities'), findsNothing, reason: 'no subtitle jump either');
      // A jump that lasts with no ad seen is real.
      await t.pump(const Duration(seconds: 2));
      await h.at(0.2);
      expect(shownTime(t), startsWith('0:00'));
      await closePlayer(t);
    });

    testWidgets('our own seeks back are never held', (t) async {
      final h = await pumpPlayer(t);
      await h.state(1);
      await h.at(13);
      await tapOverVideo(t, find.bySemanticsLabel('Previous sentence'));
      await h.at(4);
      expect(shownTime(t), startsWith('0:04'));
      await closePlayer(t);
    });
  });

  group('the ad probe (QA round 7 Android L8)', () {
    testWidgets('reads the player while it plays, not while it rests', (t) async {
      final h = await pumpPlayer(t);
      await h.state(2); // paused
      final before = h.page.probes;
      await t.pump(const Duration(seconds: 3));
      expect(h.page.probes, before, reason: 'paused: no readings');
      await h.state(1);
      await t.pump(const Duration(seconds: 2));
      expect(h.page.probes, greaterThan(before + 2), reason: 'playing: twice a second');
      await closePlayer(t);
    });

    testWidgets('stops in the background and starts again when the app is back', (t) async {
      final h = await pumpPlayer(t);
      await h.state(1);
      final binding = t.binding;
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        binding.handleAppLifecycleStateChanged(s);
      }
      await t.pump(const Duration(seconds: 1));
      final before = h.page.probes;
      await t.pump(const Duration(seconds: 3));
      expect(h.page.probes, before);
      for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        binding.handleAppLifecycleStateChanged(s);
      }
      await t.pump(const Duration(seconds: 2));
      expect(h.page.probes, greaterThan(before + 2));
      await closePlayer(t);
    });
  });

  group('sheets on a tablet stay under the subtitle line (QA round 7 iPad M1)', () {
    for (final size in const [Size(1024, 768), Size(1180, 820)]) {
      testWidgets('the speed sheet at ${size.width.toInt()}x${size.height.toInt()}', (t) async {
        final h = await pumpPlayer(t, view: size, screen: size.height);
        await h.at(5);
        await h.state(1);
        final band = find.byWidgetPredicate((w) => w is BilingualLine && w.key == null && !w.overlay);
        final lineBottom = t.getRect(band).bottom;
        await tapOverVideo(t, find.bySemanticsLabel('Playback speed'));
        await t.pump();
        final sheet = find.ancestor(of: find.text('Playback speed').last, matching: find.byType(Material)).first;
        expect(t.getRect(sheet).top, greaterThanOrEqualTo(lineBottom), reason: 'the subtitles stay in view');
        // Every speed in view, as chips, without scrolling.
        expect(find.byKey(const ValueKey('speed-chips')), findsOneWidget);
        for (final r in playbackRates) {
          final chip = find.descendant(of: find.byKey(const ValueKey('speed-chips')), matching: find.text('${formatRate(r)}x'));
          expect(t.getRect(chip).bottom, lessThanOrEqualTo(size.height), reason: '$r');
        }
        await t.tap(find.descendant(of: find.byKey(const ValueKey('speed-chips')), matching: find.text('1.25x')));
        await t.pumpAndSettle();
        expect(h.page.scripts.any((s) => s.contains('setPlaybackRate') && s.contains('1.25')), isTrue);
        await closePlayer(t);
      });
    }

    testWidgets('a phone keeps the full list', (t) async {
      final h = await pumpPlayer(t);
      await h.at(5);
      await tapOverVideo(t, find.bySemanticsLabel('Playback speed'));
      expect(find.text('Normal (1x)'), findsOneWidget);
      await closePlayer(t);
    });
  });

  group('sideways transcript panel', () {
    testWidgets('the line and the scrubber move left of it (QA round 7 iPhone L2)', (t) async {
      final h = await pumpPlayer(t, view: sideways);
      await t.pump();
      await h.at(5);
      await h.state(2);
      await tapOverVideo(t, find.bySemanticsLabel('Transcript'));
      final panel = t.getRect(find.byKey(const ValueKey('side-panel')));
      expect(t.getRect(overlaySubs).right, lessThanOrEqualTo(panel.left));
      // Narrow left of the panel: the times alone (QA round 8 Android L1).
      final scrubber = find.byKey(const ValueKey('scrubber-times'));
      expect(t.getRect(scrubber).right, lessThanOrEqualTo(panel.left));
      expect(t.takeException(), isNull);
      await closePlayer(t);
    });

    testWidgets('open or closed, it stays so across a turn upright and back (QA round 7 Android L3)', (t) async {
      final h = await pumpPlayer(t, view: sideways);
      await t.pump();
      await h.at(5);
      await tapOverVideo(t, find.bySemanticsLabel('Transcript'));
      expect(find.byKey(const ValueKey('transcript-panel')), findsOneWidget);
      t.view.physicalSize = const Size(390, 844);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('transcript-panel')), findsNothing);
      expect(find.byType(TranscriptPanel), findsOneWidget, reason: 'the page\'s transcript');
      t.view.physicalSize = sideways;
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('transcript-panel')), findsOneWidget, reason: 'open again beside the picture');
      // Closed by the learner: closed upright too.
      await t.tap(find.descendant(of: find.byKey(const ValueKey('transcript-panel')), matching: find.text('Hide')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('transcript-panel')), findsNothing);
      t.view.physicalSize = const Size(390, 844);
      await t.pumpAndSettle();
      expect(find.byType(TranscriptPanel), findsNothing);
      t.view.physicalSize = sideways;
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('transcript-panel')), findsNothing);
      await closePlayer(t);
    });
  });

  group('another page over the player (QA round 7 iPhone L6)', () {
    int count(PlayerHarness h, String call) => h.page.scripts.where((s) => s.contains(call)).length;

    testWidgets('a playing video pauses, and plays again when the page is closed', (t) async {
      final h = await pumpPlayer(t);
      await h.state(1);
      final pauses = count(h, 'pauseVideo'), plays = count(h, 'playVideo');
      h.router.push('/notifications/permission');
      await t.pumpAndSettle();
      expect(find.text('route:notifications'), findsOneWidget);
      expect(count(h, 'pauseVideo'), pauses + 1);
      await h.state(2);
      h.router.pop();
      await t.pumpAndSettle();
      expect(count(h, 'playVideo'), plays + 1);
      await closePlayer(t);
    });

    testWidgets('a paused video stays paused', (t) async {
      final h = await pumpPlayer(t);
      await h.state(2);
      final plays = count(h, 'playVideo');
      h.router.push('/notifications/permission');
      await t.pumpAndSettle();
      h.router.pop();
      await t.pumpAndSettle();
      expect(count(h, 'playVideo'), plays);
      await closePlayer(t);
    });

    testWidgets('a sheet over the player is not a page: the speed sheet lets the video play', (t) async {
      final h = await pumpPlayer(t);
      await h.state(1);
      final pauses = count(h, 'pauseVideo');
      await tapOverVideo(t, find.bySemanticsLabel('Playback speed'));
      expect(count(h, 'pauseVideo'), pauses);
      await closePlayer(t);
    });
  });

  group('the word sheet\'s close button (QA round 7 iPhone L7)', () {
    Future<void> openWord(WidgetTester t, PlayerHarness h) async {
      final band = find.byWidgetPredicate((w) => w is BilingualLine && w.key == null && !w.overlay);
      final text = find.descendant(of: band, matching: find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().contains('monumental')));
      final p = t.renderObject<RenderParagraph>(text.first);
      final start = p.text.toPlainText().indexOf('monumental');
      final boxes = p.getBoxesForSelection(TextSelection(baseOffset: start, extentOffset: start + 10));
      await t.tapAt(p.localToGlobal(boxes.first.toRect().center));
      await t.pumpAndSettle();
      expect(find.byType(WordSheet), findsOneWidget);
    }

    testWidgets('paused: "Close"', (t) async {
      final h = await pumpPlayer(t);
      await h.at(5);
      await h.state(2);
      await openWord(t, h);
      expect(find.byTooltip('Close'), findsOneWidget);
      expect(find.byTooltip('Close and resume video'), findsNothing);
      await closePlayer(t);
    });

    testWidgets('playing: "Close and resume video"', (t) async {
      final h = await pumpPlayer(t);
      await h.at(5);
      await h.state(1);
      await openWord(t, h);
      expect(find.byTooltip('Close and resume video'), findsOneWidget);
      await closePlayer(t);
    });
  });

  group('touch targets (QA round 7 Android L4)', () {
    testWidgets('sideways: Back, previous and next are full size to touch, drawn as before', (t) async {
      final h = await pumpPlayer(t, view: sideways);
      await t.pump();
      await h.at(5);
      for (final label in ['Back', 'Previous sentence', 'Next sentence']) {
        final area = t.getRect(find.bySemanticsLabel(label));
        expect(area.width, greaterThanOrEqualTo(minTouch), reason: label);
        expect(area.height, greaterThanOrEqualTo(minTouch), reason: label);
        final disc = find.descendant(of: find.bySemanticsLabel(label), matching: find.byType(Material));
        expect(t.getSize(disc.first).width, 44, reason: '$label is drawn 44 wide');
        expectTouchArea(t, disc.first, find.descendant(of: find.bySemanticsLabel(label), matching: find.byType(GestureDetector)).first, wide: true, reason: label);
      }
      await closePlayer(t);
    }, variant: phones);

    testWidgets('the channel row is full size to touch', (t) async {
      final h = await pumpPlayer(t);
      await h.at(5);
      expect(t.getSize(find.byKey(const ValueKey('player-channel'))).height, greaterThanOrEqualTo(minTouch));
      await closePlayer(t);
    }, variant: phones);
  });

  group('portrait web fullscreen: the sentence tools (QA round 7 iPad L2)', () {
    test('they join the top row where each fits at full size', () {
      expect(compactFullscreenTools(820 - 16, 44), isTrue, reason: 'iPad');
      expect(compactFullscreenTools(390 - 16, 44), isTrue, reason: 'iPhone 15');
      expect(compactFullscreenTools(412 - 16, 48), isTrue, reason: 'Pixel 7');
      expect(compactFullscreenTools(320 - 16, 44), isFalse, reason: 'iPhone SE (1st gen)');
      expect(compactFullscreenTools(360 - 16, 48), isFalse, reason: 'a 360 dp Android');
    });

    for (final (width, tools) in const [(390.0, true), (820.0, true), (320.0, false)]) {
      testWidgets('${width.toInt()} wide: ${tools ? 'speed, loop and auto-pause' : 'only the subtitle switches'}', (t) async {
        final web = FakeWebFullscreen();
        final h = await pumpPlayer(t, view: Size(width, width * 2), screen: width, web: web);
        await h.at(5);
        await tapOverVideo(t, find.bySemanticsLabel('Fullscreen'));
        for (final label in ['Playback speed', 'Loop this sentence', 'Auto-pause after each sentence']) {
          final inBox = find.descendant(of: find.byType(PlayerOverlay), matching: find.bySemanticsLabel(label));
          expect(inBox, tools ? findsOneWidget : findsNothing, reason: label);
          if (tools) expect(t.getSize(inBox).height, greaterThanOrEqualTo(44), reason: label);
        }
        expect(find.bySemanticsLabel('Exit fullscreen'), findsOneWidget);
        expect(t.takeException(), isNull);
        if (tools) {
          final loop = find.descendant(of: find.byType(PlayerOverlay), matching: find.bySemanticsLabel('Loop this sentence'));
          await tapOverVideo(t, loop);
          expect(t.getSemantics(loop).flagsCollection.isToggled, Tristate.isTrue);
        }
        await closePlayer(t);
      });
    }
  });
}
