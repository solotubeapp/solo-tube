import 'dart:ui' show Tristate;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/app_frame.dart';
import 'package:solo_tube/features/player/hidden_controls.dart';
import 'package:solo_tube/features/player/player_screen.dart';
import 'package:solo_tube/features/player/player_session.dart' show WebFullscreen;
import 'package:solo_tube/features/player/subtitle_band.dart';
import 'package:solo_tube/features/player/transcript.dart';
import 'package:solo_tube/features/translate/word_sheet.dart';
import 'package:solo_tube/widgets/sheets.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../support/player_harness.dart';

/// The subtitles drawn over the picture (landscape layouts).
final _overlaySubs = find.byKey(const ValueKey('overlay-subtitles'));

/// The subtitle band under the video (portrait layout).
final _band = find.byWidgetPredicate((w) => w is BilingualLine && w.key == null && !w.overlay);

/// Where [word] is drawn in the English line of [line].
Offset _wordAt(WidgetTester t, Finder line, String word) {
  final text = find.descendant(of: line, matching: find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().contains(word)));
  final p = t.renderObject<RenderParagraph>(text.first);
  final start = p.text.toPlainText().indexOf(word);
  final boxes = p.getBoxesForSelection(TextSelection(baseOffset: start, extentOffset: start + word.length));
  return p.localToGlobal(boxes.first.toRect().center);
}

Rect _video(WidgetTester t) => t.getRect(find.byType(YoutubePlayer));

void main() {
  tearDown(() {
    AppFrame.fullWindow.reset();
    AppFrame.modals.reset();
  });

  group('phone, portrait', () {
    testWidgets('the video is full width, the subtitles and the page are under it', (t) async {
      final h = await pumpPlayer(t);
      await h.at(5);
      expect(_video(t).size, const Size(390, 390 * 9 / 16));
      expect(_band, findsOneWidget);
      expect(_overlaySubs, findsNothing);
      expect(t.getRect(_band).top, greaterThanOrEqualTo(_video(t).bottom));
      expect(find.text('Transcript'), findsOneWidget);
      expect(find.bySemanticsLabel('Exit fullscreen'), findsNothing);
      await closePlayer(t);
    });

    testWidgets('a word from the band opens the sheet with no room limit (it may cover the video)', (t) async {
      final h = await pumpPlayer(t);
      await h.at(5);
      await h.state(2);
      await t.tapAt(_wordAt(t, _band, 'monumental'));
      await t.pumpAndSettle();
      expect(find.byType(WordSheet), findsOneWidget);
      expect(t.widget<SheetRoom>(find.byType(SheetRoom)).maxHeight, isNull);
      await closePlayer(t);
    });
  });

  group('phone held sideways (QA round 5 iPhone H1, Android M1)', () {
    const sideways = Size(844, 390);

    testWidgets('takes the whole screen: subtitles over the picture, every control in reach', (t) async {
      final h = await pumpPlayer(t, view: sideways);
      await t.pump(); // the frame hands over the whole window
      await h.at(5);
      expect(AppFrame.fullWindow.mode, FullWindow.phoneLandscape);
      // 16:9 in the whole height, centered.
      expect(_video(t).size.height, 390);
      expect(_video(t).size.width, closeTo(390 * 16 / 9, 0.01));
      expect(_video(t).center.dx, closeTo(422, 0.01));
      expect(_overlaySubs, findsOneWidget);
      expect(_band, findsNothing);
      expect(find.text('Transcript'), findsNothing);
      for (final label in [
        'Back',
        'Playback speed',
        'Loop this sentence',
        'Auto-pause after each sentence',
        RegExp('^EN subtitles'),
        RegExp('^VI subtitles'),
        'Previous sentence',
        'Next sentence',
        'Play',
      ]) {
        expect(find.bySemanticsLabel(label), findsOneWidget, reason: '$label');
        expect(sideways.contains(t.getCenter(find.bySemanticsLabel(label))), isTrue, reason: '$label on screen');
      }
      expect(find.bySemanticsLabel('Exit fullscreen'), findsNothing, reason: 'not in fullscreen: Back leaves the video');
      // A short screen: previous / play / next sit in the bottom bar, the middle stays clear.
      expect(t.getCenter(find.bySemanticsLabel('Play')).dy, greaterThan(390 * 0.75));
      expect(t.getRect(_overlaySubs).bottom, lessThan(t.getRect(find.bySemanticsLabel('Play')).top));
      await closePlayer(t);
    });

    testWidgets('a word can be tapped while paused, with the controls shown (QA round 5 iPhone M1)', (t) async {
      final h = await pumpPlayer(t, view: sideways);
      await t.pump();
      await h.at(5);
      await h.state(2); // paused: the controls stay up
      expect(find.byType(HiddenPlayerControls), findsNothing, reason: 'the controls are shown');
      await tapOverVideo(t, _wordAt(t, _overlaySubs, 'monumental'));
      expect(find.byType(WordSheet), findsOneWidget);
      // The sheet slides in from the right; the line moves clear of it.
      final sheet = t.getRect(find.byType(WordSheet));
      expect(sheet.width, wordPanelWidth(844));
      expect(t.getRect(_overlaySubs).right, lessThanOrEqualTo(sheet.left));
      await closePlayer(t);
    });

    testWidgets('a word can be tapped while playing, with the controls hidden', (t) async {
      final h = await pumpPlayer(t, view: sideways);
      await t.pump();
      await h.at(5);
      await h.state(1);
      await t.pump(const Duration(seconds: 4));
      expect(find.byType(HiddenPlayerControls), findsOneWidget);
      await tapOverVideo(t, _wordAt(t, _overlaySubs, 'architecture'));
      expect(find.byType(WordSheet), findsOneWidget);
      await closePlayer(t);
    });

    testWidgets('a word sheet open while the phone is turned becomes the side panel, and back (QA round 6 iPhone M1)', (t) async {
      final h = await pumpPlayer(t);
      await h.at(5);
      await h.state(2);
      await t.tapAt(_wordAt(t, _band, 'monumental'));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('bottom-sheet')), findsOneWidget);
      final sheet = t.state(find.byType(WordSheet));
      t.view.physicalSize = sideways;
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('side-panel')), findsOneWidget);
      expect(t.state(find.byType(WordSheet)), same(sheet));
      final panel = t.getRect(find.byKey(const ValueKey('side-panel')));
      expect(panel.width, wordPanelWidth(844));
      expect(panel.right, 844);
      expect(t.getRect(_overlaySubs).right, lessThanOrEqualTo(panel.left), reason: 'the line moves clear of the panel');
      t.view.physicalSize = const Size(390, 844);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('bottom-sheet')), findsOneWidget);
      expect(find.byKey(const ValueKey('side-panel')), findsNothing);
      expect(t.state(find.byType(WordSheet)), same(sheet));
      await closePlayer(t);
    });

    testWidgets('a tap on the empty picture still shows and hides the controls', (t) async {
      final h = await pumpPlayer(t, view: sideways);
      await t.pump();
      await h.state(1);
      await t.pump(const Duration(seconds: 4));
      expect(find.byType(HiddenPlayerControls), findsOneWidget);
      await tapOverVideo(t, const Offset(422, 150));
      expect(find.byType(HiddenPlayerControls), findsNothing);
      await closePlayer(t);
    });

    testWidgets('with a screen reader on, a tap never hides the controls (QA round 6 iPhone)', (t) async {
      t.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final handle = t.ensureSemantics();
      final h = await pumpPlayer(t, view: sideways);
      await t.pump();
      await h.state(1);
      await t.pump(const Duration(seconds: 5));
      await tapOverVideo(t, const Offset(422, 150));
      await t.pump(const Duration(seconds: 5));
      expect(find.byType(HiddenPlayerControls), findsNothing);
      for (final label in ['Previous sentence', 'Next sentence', 'Playback speed', 'Loop this sentence', 'Auto-pause after each sentence']) {
        expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
      }
      expect(find.bySemanticsLabel(RegExp('^EN subtitles')), findsOneWidget);
      handle.dispose();
      await closePlayer(t);
    });

    testWidgets('Back leaves the video', (t) async {
      await pumpPlayer(t, view: sideways);
      await t.pump();
      await tapOverVideo(t, find.bySemanticsLabel('Back'));
      expect(find.text('route:home'), findsOneWidget);
      await t.pump(); // the request is released with the page
      expect(AppFrame.fullWindow.mode, FullWindow.never);
      await closePlayer(t);
    });

    testWidgets('speed, loop and auto-pause work from the picture', (t) async {
      await pumpPlayer(t, view: sideways);
      await t.pump();
      await tapOverVideo(t, find.bySemanticsLabel('Loop this sentence'));
      expect(t.getSemantics(find.bySemanticsLabel('Loop this sentence')).flagsCollection.isToggled, Tristate.isTrue);
      await tapOverVideo(t, find.bySemanticsLabel('Auto-pause after each sentence'));
      expect(t.getSemantics(find.bySemanticsLabel('Auto-pause after each sentence')).flagsCollection.isToggled, Tristate.isTrue);
      await tapOverVideo(t, find.bySemanticsLabel('Playback speed'));
      expect(find.text('Playback speed'), findsOneWidget);
      // Every speed in view at once, as chips (QA round 6 iPhone L1: "2x" was below the edge).
      expect(find.byKey(const ValueKey('speed-chips')), findsOneWidget);
      for (final r in ['0.5x', '0.75x', '1x', '1.25x', '1.5x', '2x']) {
        final rect = t.getRect(find.descendant(of: find.byType(ChoiceChip), matching: find.text(r)));
        expect(rect.bottom, lessThanOrEqualTo(sideways.height), reason: '$r is cut');
        expect(rect.top, greaterThanOrEqualTo(0));
      }
      expect(t.getRect(find.byType(ChoiceChip).last).height, greaterThanOrEqualTo(48), reason: 'tap target');
      await t.tap(find.text('1.5x'));
      await t.pumpAndSettle();
      expect(find.text('1.5x'), findsOneWidget, reason: 'the chip shows the new speed');
      await closePlayer(t);
    });

    testWidgets('EN and VI turn on and off from the picture', (t) async {
      final h = await pumpPlayer(t, view: sideways);
      await t.pump();
      await h.at(5);
      expect(find.descendant(of: _overlaySubs, matching: find.textContaining('kiến trúc', findRichText: true)), findsOneWidget);
      await tapOverVideo(t, find.bySemanticsLabel(RegExp('^VI subtitles')));
      expect(find.descendant(of: _overlaySubs, matching: find.textContaining('kiến trúc', findRichText: true)), findsNothing);
      expect(t.getSemantics(find.bySemanticsLabel(RegExp('^VI subtitles'))).flagsCollection.isToggled, Tristate.isFalse);
      await tapOverVideo(t, find.bySemanticsLabel(RegExp('^EN subtitles')));
      expect(t.getSemantics(find.bySemanticsLabel(RegExp('^EN subtitles'))).flagsCollection.isToggled, Tristate.isFalse);
      await closePlayer(t);
    });

    testWidgets('a browser with a real fullscreen (Android) gets a Fullscreen button that hides its bars', (t) async {
      final web = FakeWebFullscreen(supported: true);
      await pumpPlayer(t, view: sideways, web: web);
      await t.pump();
      expect(sideways.contains(t.getCenter(find.bySemanticsLabel('Fullscreen'))), isTrue);
      await tapOverVideo(t, find.bySemanticsLabel('Fullscreen'));
      expect(web.requests, 1);
      expect(AppFrame.fullWindow.mode, FullWindow.always);
      expect(find.bySemanticsLabel('Exit fullscreen'), findsOneWidget);
      await closePlayer(t);
    });

    testWidgets('a browser without one (iPhone) shows no Fullscreen button', (t) async {
      await pumpPlayer(t, view: sideways, web: FakeWebFullscreen());
      await t.pump();
      expect(find.bySemanticsLabel('Fullscreen'), findsNothing);
      await closePlayer(t);
    });

    testWidgets('the transcript opens beside the picture; turned upright it is the page\'s own (QA round 6 Android L1)', (t) async {
      final h = await pumpPlayer(t, view: sideways);
      await t.pump();
      await h.at(5);
      await tapOverVideo(t, find.bySemanticsLabel('Transcript'));
      await t.pumpAndSettle();
      final panel = find.byKey(const ValueKey('side-panel'));
      expect(panel, findsOneWidget);
      expect(find.descendant(of: panel, matching: find.byType(TranscriptPanel)), findsOneWidget);
      expect(t.getRect(panel).right, sideways.width);
      expect(t.getRect(panel).width, wordPanelWidth(sideways.width));
      // The playing line is in it, and its words open the word sheet.
      final line = find.descendant(of: panel, matching: find.textContaining('monumental', findRichText: true));
      expect(line, findsWidgets);
      await t.tapAt(_wordAt(t, panel, 'monumental'));
      await t.pumpAndSettle();
      expect(find.byType(WordSheet), findsOneWidget);
      await t.tapAt(const Offset(40, 40)); // the barrier closes the word sheet
      await t.pumpAndSettle();
      expect(find.byType(WordSheet), findsNothing);
      expect(panel, findsOneWidget);
      await t.tap(find.text('Hide'));
      await t.pumpAndSettle();
      expect(panel, findsNothing);

      await tapOverVideo(t, find.bySemanticsLabel('Transcript'));
      await t.pumpAndSettle();
      expect(panel, findsOneWidget);
      final player = t.element(find.byType(YoutubePlayer));
      t.view.physicalSize = const Size(390, 844);
      await t.pump();
      await t.pumpAndSettle();
      expect(panel, findsNothing, reason: 'the panel closed');
      expect(find.byType(TranscriptPanel), findsOneWidget, reason: 'the page shows the transcript');
      expect(find.text('Hide'), findsOneWidget);
      expect(t.element(find.byType(YoutubePlayer)), same(player));
      await closePlayer(t);
    });

    testWidgets('upright, the picture has no transcript button (the page has the transcript)', (t) async {
      await pumpPlayer(t);
      await t.pump();
      expect(find.bySemanticsLabel('Transcript'), findsNothing);
      await closePlayer(t);
    });

    testWidgets('turning the phone keeps the same player (no reload) and shows the controls', (t) async {
      final h = await pumpPlayer(t);
      await h.at(5);
      await h.state(1);
      await t.pump(const Duration(seconds: 4));
      expect(find.byType(HiddenPlayerControls), findsOneWidget);
      final player = t.element(find.byType(YoutubePlayer));
      t.view.physicalSize = sideways;
      await t.pump();
      await t.pump();
      expect(_overlaySubs, findsOneWidget);
      expect(find.byType(HiddenPlayerControls), findsNothing, reason: 'the new layout starts with its controls');
      expect(t.element(find.byType(YoutubePlayer)), same(player));
      expect(h.platform.controllers, hasLength(1));
      t.view.physicalSize = const Size(390, 844);
      await t.pump();
      await t.pump();
      expect(_band, findsOneWidget);
      expect(t.element(find.byType(YoutubePlayer)), same(player));
      await closePlayer(t);
    });
  });

  testWidgets('a word in the transcript opens its sheet', (t) async {
    await pumpPlayer(t);
    await t.tap(find.text('Transcript'));
    await t.pumpAndSettle();
    final panel = find.byType(TranscriptPanel);
    expect(panel, findsOneWidget);
    await t.tapAt(_wordAt(t, panel, 'monumental'));
    await t.pumpAndSettle();
    expect(find.byType(WordSheet), findsOneWidget);
    await closePlayer(t);
  });

  group('web fullscreen', () {
    testWidgets('portrait phone: subtitles right under the video, the hint says phone', (t) async {
      final web = FakeWebFullscreen();
      final h = await pumpPlayer(t, web: web);
      await h.at(5);
      await tapOverVideo(t, find.bySemanticsLabel('Fullscreen'));
      expect(web.requests, 1);
      expect(AppFrame.fullWindow.mode, FullWindow.always);
      expect(find.text('Turn your phone sideways for a bigger picture'), findsOneWidget);
      final video = _video(t);
      expect(video.center.dy, closeTo(844 / 2, 0.5));
      final subs = t.getRect(find.byWidgetPredicate((w) => w is BilingualLine && !w.overlay));
      expect(subs.top, closeTo(video.bottom + 20, 0.5), reason: 'under the video, not at the bottom of the screen');
      await closePlayer(t);
    });

    testWidgets('portrait phone: a word under the video opens its sheet', (t) async {
      final web = FakeWebFullscreen();
      final h = await pumpPlayer(t, web: web);
      await h.at(5);
      await tapOverVideo(t, find.bySemanticsLabel('Fullscreen'));
      final subs = find.byWidgetPredicate((w) => w is BilingualLine && !w.overlay);
      await tapOverVideo(t, _wordAt(t, subs, 'monumental'));
      expect(find.byType(WordSheet), findsOneWidget);
      await closePlayer(t);
    });

    testWidgets('the browser leaving fullscreen by itself brings the normal page back (QA round 5 Android M3)', (t) async {
      final web = FakeWebFullscreen();
      final h = await pumpPlayer(t, web: web);
      await tapOverVideo(t, find.bySemanticsLabel('Fullscreen'));
      expect(web.listeners, 1);
      expect(find.bySemanticsLabel('Exit fullscreen'), findsOneWidget);
      web.browserExits();
      await t.pump();
      await t.pump();
      expect(find.bySemanticsLabel('Exit fullscreen'), findsNothing);
      expect(find.text('Transcript'), findsOneWidget);
      expect(web.exits, 0, reason: 'the browser already left fullscreen');
      expect(web.listeners, 0);
      expect(AppFrame.fullWindow.mode, FullWindow.phoneLandscape);
      // A second fullscreen listens again.
      await tapOverVideo(t, find.bySemanticsLabel('Fullscreen'));
      expect(web.listeners, 1);
      expect(h.web!.requests, 2);
      await closePlayer(t);
    });

    testWidgets('Exit fullscreen leaves the browser fullscreen and stops listening', (t) async {
      final web = FakeWebFullscreen();
      await pumpPlayer(t, web: web);
      await tapOverVideo(t, find.bySemanticsLabel('Fullscreen'));
      await tapOverVideo(t, find.bySemanticsLabel('Exit fullscreen'));
      expect(web.exits, 1);
      expect(web.listeners, 0);
      web.browserExits(); // a late event changes nothing
      await t.pump();
      expect(find.text('Transcript'), findsOneWidget);
      await closePlayer(t);
    });

    testWidgets('closing the player in fullscreen leaves the browser fullscreen', (t) async {
      final web = FakeWebFullscreen();
      await pumpPlayer(t, web: web);
      await tapOverVideo(t, find.bySemanticsLabel('Fullscreen'));
      await closePlayer(t);
      expect(web.exits, 1);
      expect(web.listeners, 0);
    });

    testWidgets('a tablet uses the whole screen, and its hint says tablet (QA round 5 iPad H1, M3)', (t) async {
      final web = FakeWebFullscreen();
      await pumpPlayer(t, view: const Size(1024, 1366), screen: 1024, web: web);
      await t.pump();
      expect(_video(t).width, AppFrame.tabletMaxWidth, reason: 'the app column');
      await tapOverVideo(t, find.bySemanticsLabel('Fullscreen'));
      expect(_video(t).width, 1024);
      expect(find.text('Turn your tablet sideways for a bigger picture'), findsOneWidget);
      await closePlayer(t);
    });

    testWidgets('landscape tablet fullscreen: the full set of controls, play in the middle', (t) async {
      final web = FakeWebFullscreen();
      final h = await pumpPlayer(t, view: const Size(1180, 820), screen: 820, web: web);
      await t.pump();
      await tapOverVideo(t, find.bySemanticsLabel('Fullscreen'));
      await h.at(5);
      expect(_video(t).width, 1180);
      expect(_video(t).center.dy, closeTo(410, 0.01));
      expect(find.bySemanticsLabel('Exit fullscreen'), findsOneWidget);
      expect(find.bySemanticsLabel('Back'), findsNothing);
      expect(find.bySemanticsLabel('Fullscreen'), findsNothing);
      expect(t.getCenter(find.bySemanticsLabel('Play')), _video(t).center);
      expect(_overlaySubs, findsOneWidget);
      await closePlayer(t);
    });
  });

  group('tablet (QA round 5 iPad H2, H3)', () {
    testWidgets('landscape: the video takes the column\'s full width, no black bars beside it (Quoc 2026-12-19)', (t) async {
      final h = await pumpPlayer(t, view: const Size(1180, 820), screen: 820);
      await t.pump();
      await h.at(5);
      final video = _video(t);
      expect(video.width, AppFrame.tabletMaxWidth);
      expect(video.height, closeTo(AppFrame.tabletMaxWidth * 9 / 16, 0.01));
      expect(video.center.dx, 590);
      expect(_band, findsOneWidget);
      expect(find.text('Transcript'), findsOneWidget);
      await closePlayer(t);
    });

    testWidgets('landscape with the transcript open: the video shrinks so more lines show (QA round 6 iPad L1)', (t) async {
      final h = await pumpPlayer(t, view: const Size(1180, 820), screen: 820);
      await t.pump();
      await h.at(5);
      final player = t.element(find.byType(YoutubePlayer));
      await t.tap(find.text('Transcript'));
      await t.pumpAndSettle();
      expect(_video(t).height, closeTo(820 * transcriptVideoShare, 0.01));
      final list = t.getRect(find.byType(TranscriptPanel));
      expect(list.height, greaterThan(820 * (maxVideoShare - transcriptVideoShare) + 200), reason: 'the video\'s room went to the transcript');
      expect(t.element(find.byType(YoutubePlayer)), same(player), reason: 'the same player, not reloaded');
      await t.tap(find.text('Hide'));
      await t.pumpAndSettle();
      expect(_video(t).height, closeTo(AppFrame.tabletMaxWidth * 9 / 16, 0.01));
      await closePlayer(t);
    });

    testWidgets('sideways, the word sheet is a panel at the right and the tapped line moves clear of it (Quoc 2026-12-19)', (t) async {
      final h = await pumpPlayer(t, view: const Size(1024, 768), screen: 768);
      await t.pump();
      await h.at(5);
      await h.state(2);
      await t.tapAt(_wordAt(t, _band, 'monumental'));
      await t.pumpAndSettle();
      expect(find.byType(WordSheet), findsOneWidget);
      final panel = t.getRect(find.byKey(const ValueKey('side-panel')));
      expect(panel.right, (1024 + AppFrame.tabletMaxWidth) / 2, reason: 'at the right of the app column');
      expect(panel.width, wordPanelWidth(AppFrame.tabletMaxWidth));
      expect(t.getRect(_band).right, lessThanOrEqualTo(panel.left), reason: 'the tapped line is not covered');
      await closePlayer(t);
    });

    testWidgets('a wide computer window (taller column than wide) still opens the panel, and a short one keeps the full width', (t) async {
      final h = await pumpPlayer(t, view: const Size(1440, 900), screen: 900);
      await t.pump();
      await h.at(5);
      await h.state(2);
      await t.tapAt(_wordAt(t, _band, 'monumental'));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('side-panel')), findsOneWidget, reason: 'the window is landscape even if the 840 px column is not');
      expect(t.getRect(_band).right, lessThanOrEqualTo(t.getRect(find.byKey(const ValueKey('side-panel'))).left));
      await closePlayer(t);
    });

    testWidgets('a word sheet follows a rotation: under the line upright, the side panel sideways (QA round 6 iPad M1, M2)', (t) async {
      final h = await pumpPlayer(t, view: const Size(820, 1180), screen: 820);
      await t.pump();
      await h.at(5);
      await h.state(2);
      await t.tapAt(_wordAt(t, _band, 'monumental'));
      await t.pumpAndSettle();
      final sheet = t.state(find.byType(WordSheet));
      expect(find.byKey(const ValueKey('bottom-sheet')), findsOneWidget);
      expect(t.getRect(find.byType(WordSheet)).top, greaterThanOrEqualTo(t.getRect(_band).bottom));
      // Tall portrait sheet: the designed order (voice chips before the meaning).
      expect(t.getRect(find.byKey(const ValueKey('word-meaning'))).top, greaterThan(t.getRect(find.text('Slow')).top));

      t.view.physicalSize = const Size(1180, 820);
      await t.pumpAndSettle();
      expect(t.state(find.byType(WordSheet)), same(sheet), reason: 'the same sheet, now the panel');
      final panel = t.getRect(find.byKey(const ValueKey('side-panel')));
      expect(panel.right, (1180 + AppFrame.tabletMaxWidth) / 2);
      expect(t.getRect(_band).right, lessThanOrEqualTo(panel.left), reason: 'the tapped line is not covered after the rotation');
      expect(_video(t).width, AppFrame.tabletMaxWidth, reason: 'the video keeps the full width');

      t.view.physicalSize = const Size(820, 1180);
      await t.pumpAndSettle();
      expect(t.state(find.byType(WordSheet)), same(sheet));
      expect(find.byKey(const ValueKey('bottom-sheet')), findsOneWidget);
      expect(t.getRect(find.byType(WordSheet)).top, greaterThanOrEqualTo(t.getRect(_band).bottom));
      await closePlayer(t);
    });

    testWidgets('a short window keeps the tablet column (no jump to the full width, QA round 5 iPad M2)', (t) async {
      final h = await pumpPlayer(t, view: const Size(1180, 540), screen: 820);
      await t.pump();
      await h.at(5);
      expect(_video(t).center.dx, 590);
      expect(t.getSize(find.byType(PlayerScreen)).width, AppFrame.tabletMaxWidth);
      expect(_band, findsOneWidget, reason: 'not the sideways-phone layout');
      await closePlayer(t);
    });
  });

  test('videoHeightFor: 16:9, capped to a share of the page outside fullscreen', () {
    expect(videoHeightFor(390, 800, immersive: false), 390 * 9 / 16);
    expect(videoHeightFor(840, 800, immersive: false), 800 - belowVideoRoom, reason: 'a wide window: as big as the room under it allows');
    expect(videoHeightFor(837, 840, immersive: false), 837 * 9 / 16, reason: 'a laptop window: full width, no side bars (Quoc 2026-12-19)');
    expect(videoHeightFor(840, 600, immersive: false), 600 * maxVideoShare, reason: 'a short window keeps the floor share');
    expect(videoHeightFor(840, 700, immersive: false, below: belowVideoRoomBeside), 840 * 9 / 16, reason: 'word panel beside: full width');
    expect(videoHeightFor(840, 600, immersive: false, below: belowVideoRoomBeside), 840 * 9 / 16, reason: 'a 1280x600 window: full width too');
    expect(videoHeightFor(1180, 820, immersive: false, share: transcriptVideoShare), 820 * transcriptVideoShare);
    expect(videoHeightFor(844, 390, immersive: true), 390);
    expect(videoHeightFor(390, 844, immersive: true), 390 * 9 / 16);
  });

  test('outside a browser, WebFullscreen has no browser to ask', () {
    const web = WebFullscreen();
    expect(web.supported, isFalse);
    web.request();
    web.exit();
    var exits = 0;
    web.listenForExit(() => exits++)();
    expect(exits, 0);
  });

  test('wordPanelWidth: half the screen, within reason', () {
    expect(wordPanelWidth(500), 320);
    expect(wordPanelWidth(700), 350);
    expect(wordPanelWidth(1366), 440);
  });
}
