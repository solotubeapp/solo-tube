// Walks through every wave-1 screen on a real device/simulator and takes a
// screenshot of each (UI review); the ios-screens workflow runs it on an iPhone
// simulator and on an iPad simulator in portrait and in landscape. Run with:
//   flutter drive --driver=test_driver/integration_test.dart \
//     --target=integration_test/screens_test.dart -d <device> \
//     --dart-define=DATA_SOURCE=static --dart-define=STATIC_BASE=https://solotube-preview.web.app/data \
//     --dart-define=SIGNIN_PREVIEW=true [--dart-define=ORIENTATION=landscape|portrait]
//
// Every step that fails, and every Flutter error (overflow, failed image, ...), is
// listed in the test's failure message at the end; the tour itself never stops.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/features/home/video_card.dart';
import 'package:solo_tube/features/player/subtitle_band.dart';
import 'package:solo_tube/features/player/video_unavailable.dart';
import 'package:solo_tube/features/translate/word_sheet.dart';
import 'package:solo_tube/main.dart' as app;
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

/// '' leaves the device as it is; 'portrait' or 'landscape' turns the app first.
const _orientation = String.fromEnvironment('ORIENTATION');

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('screens', (t) async {
    final failures = <String>[];

    // Flutter errors (overflows, failed images, ...) are collected with their
    // details instead of ending as an anonymous "Multiple exceptions (N)".
    final errors = <String>[];
    final testHandler = FlutterError.onError;
    FlutterError.onError = (d) {
      final where = d.context?.toDescription() ?? '';
      final text = d.exceptionAsString().split('\n').take(6).join(' | ');
      errors.add('${d.library ?? 'flutter'}: $text${where.isEmpty ? '' : ' ($where)'}');
    };

    // Video playback never "settles", so wait by pumping frames for a while.
    Future<void> wait(int ms) async {
      final end = DateTime.now().add(Duration(milliseconds: ms));
      while (DateTime.now().isBefore(end)) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    // Waits up to [ms] for [done]; true if it happened.
    Future<bool> waitFor(bool Function() done, {int ms = 20000}) async {
      final end = DateTime.now().add(Duration(milliseconds: ms));
      while (DateTime.now().isBefore(end)) {
        if (done()) return true;
        await t.pump(const Duration(milliseconds: 200));
      }
      return done();
    }

    Size screen() => t.view.physicalSize / t.view.devicePixelRatio;

    Future<void> shot(String name, {int waitMs = 1200}) async {
      await wait(waitMs);
      try {
        await binding.takeScreenshot(name);
      } catch (e) {
        failures.add('$name: screenshot failed: $e');
      }
    }

    // One failing step must not stop the rest of the tour.
    Future<void> step(String name, Future<void> Function() body) async {
      final before = errors.length;
      try {
        await body();
      } catch (e) {
        failures.add('$name: ${e.toString().split('\n').first}');
        debugPrint('STEP FAILED $name: $e');
        // Where the app was, for the log (the screenshots may not be reachable).
        try {
          final texts = find.byType(Text).hitTestable().evaluate().map((e) => (e.widget as Text).data ?? '').where((x) => x.isNotEmpty).take(20);
          debugPrint('  on screen: ${GoRouter.of(t.element(find.byType(Scaffold).last)).routerDelegate.currentConfiguration.uri} | ${texts.join(' | ')}');
        } catch (_) {}
      }
      for (final e in errors.skip(before)) {
        failures.add('$name: $e');
      }
    }

    Future<void> tapText(String text, {bool last = false}) async {
      final f = find.text(text);
      if (f.evaluate().isEmpty) throw StateError('no "$text" on screen');
      final target = last ? f.last : f.first;
      await t.ensureVisible(target);
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(target, warnIfMissed: false);
      await wait(600);
    }

    // A button by its label, or by its tooltip (an IconButton's 'Back'). One that a
    // tap reaches first: natively the player's overlay may hold a second, covered
    // copy (its Back under YouTube's loading cover).
    Future<void> tapLabel(String label) async {
      var f = find.bySemanticsLabel(label).hitTestable();
      if (f.evaluate().isEmpty) f = find.byTooltip(label).hitTestable();
      if (f.evaluate().isEmpty) f = find.bySemanticsLabel(label);
      if (f.evaluate().isEmpty) f = find.byTooltip(label);
      if (f.evaluate().isEmpty) throw StateError('no "$label" on screen');
      await t.tap(f.first, warnIfMissed: false);
      await wait(600);
    }

    void push(String location, {Object? extra}) {
      final ctx = t.element(find.byType(Scaffold).last);
      GoRouter.of(ctx).push(location, extra: extra);
    }

    String location() {
      final ctx = t.element(find.byType(Scaffold).last);
      return GoRouter.of(ctx).routerDelegate.currentConfiguration.uri.path;
    }

    // The player (and the app's controls over it).
    final playerFinder = find.byType(YoutubePlayer);
    YoutubePlayerController controller() => t.widget<YoutubePlayer>(playerFinder.first).controller;
    // No player on screen (natively a refused video is swapped for its thumbnail): unknown.
    PlayerState state() => playerFinder.evaluate().isEmpty ? PlayerState.unknown : controller().value.playerState;
    Rect playerRect() => t.getRect(playerFinder.first);
    bool playing() => state() == PlayerState.playing || state() == PlayerState.buffering;

    // YouTube refuses playback on some CI runners ("Sign in to confirm you're not
    // a bot"); the app then replaces the player with its "video unavailable" page
    // (VideoUnavailableView), or shows its can't-play line under the video. Steps
    // that need a playing video are reported BLOCKED (skipped), not failed (owner's
    // rule). The steps that need no playback (speed sheet, transcript) run before
    // the video is started, so the refusal can't take them away.
    var blocked = false;
    // Also YouTube's player never loading on the runner (the app's "didn't load"
    // line, after its own reload): nothing can play there either.
    bool pageReplaced() => find.byType(VideoUnavailableView).evaluate().isNotEmpty;
    bool playerStuck() => find.textContaining("The video didn't load").evaluate().isNotEmpty;
    bool cantPlayShown() =>
        pageReplaced() || playerStuck() || find.textContaining("can't play this video").evaluate().isNotEmpty;
    String blockReason() => pageReplaced()
        ? 'YouTube refused the video; the app shows its "video unavailable" page'
        : playerStuck()
        ? 'YouTube\'s player did not load on this runner; the app shows "The video didn\'t load"'
        : 'YouTube refused playback; the app shows "YouTube can\'t play this video right now"';
    Future<void> needsPlayback(String name, Future<void> Function() body) async {
      if (blocked || cantPlayShown()) {
        blocked = true;
        failures.add('BLOCKED $name: skipped, YouTube refused playback on this runner${cantPlayShown() ? ' (${blockReason()})' : ''}');
        return;
      }
      try {
        await body();
      } catch (e) {
        // YouTube refused the video while the step ran (the app swapped the player
        // for its "video unavailable" page): the step could not be tested.
        if (!cantPlayShown()) rethrow;
        blocked = true;
        failures.add('BLOCKED $name: YouTube refused playback on this runner during the step (${blockReason()}): $e');
      }
    }

    // The app's controls hide 4 s after playback starts; a tap on the video shows them.
    Future<void> showControls(String button) async {
      for (var i = 0; i < 3; i++) {
        // Hidden controls may also sit under the layer that takes taps on the video.
        final f = find.bySemanticsLabel(button).hitTestable();
        if (f.evaluate().isNotEmpty) {
          final op = t.widgetList<AnimatedOpacity>(find.ancestor(of: f.first, matching: find.byType(AnimatedOpacity)));
          if (op.isEmpty || op.first.opacity > 0.5) return;
        }
        final r = controller().value.fullScreenOption.enabled ? Offset.zero & screen() : playerRect();
        await t.tapAt(Offset(r.left + r.width * 0.3, r.top + r.height * 0.7));
        await wait(700);
      }
    }

    // Taps words of a subtitle line until the word sheet opens.
    Future<bool> tapWord(Finder line) async {
      for (final fx in [0.3, 0.6, 0.15, 0.8, 0.45]) {
        if (find.byType(WordSheet).evaluate().isNotEmpty) break;
        final lines = line.evaluate();
        if (lines.isEmpty) {
          await wait(1000);
          continue;
        }
        final text = find.descendant(of: line.first, matching: find.byType(RichText)).first;
        final r = t.getRect(text);
        await t.tapAt(Offset(r.left + r.width * fx, r.top + 12));
        await wait(1500);
      }
      return find.byType(WordSheet).evaluate().isNotEmpty;
    }

    // Closes a sheet or dialog by a tap on its barrier.
    Future<void> tapBarrier(Offset at) async {
      await t.tapAt(at);
      await wait(1500);
    }

    // Closes the open word sheet by a tap outside it: beside a side panel, above a
    // bottom sheet (where it sits depends on the screen and on fullscreen). If it
    // stays open that is a failure, and it is closed through its route so the tour
    // goes on.
    Future<void> closeWordSheet(String name) async {
      final sheet = find.byType(WordSheet);
      if (sheet.evaluate().isEmpty) return;
      final r = t.getRect(sheet.first);
      final s = screen();
      final at = r.left > 80
          ? Offset(r.left / 2, s.height / 2)
          : r.top > 80
          ? Offset(s.width / 2, r.top / 2)
          : Offset(s.width - (s.width - r.right) / 2, s.height / 2);
      await tapBarrier(at);
      if (sheet.evaluate().isNotEmpty) {
        failures.add('$name: a tap outside the word sheet (at ${at.dx.round()},${at.dy.round()}; sheet at $r) did not close it');
        Navigator.of(t.element(sheet.first)).pop();
        await wait(1000);
      }
    }

    if (_orientation == 'landscape') {
      await SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    } else if (_orientation == 'portrait') {
      await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    }

    await (await SharedPreferences.getInstance()).clear();
    app.main();
    await wait(4000);

    await step('orientation', () async {
      final size = screen();
      if (_orientation == 'landscape' && size.width <= size.height) {
        await waitFor(() => screen().width > screen().height, ms: 8000);
      }
      final now = screen();
      final landscape = now.width > now.height;
      if ((_orientation == 'landscape' && !landscape) || (_orientation == 'portrait' && landscape)) {
        throw StateError('the screen did not turn $_orientation (logical size $now)');
      }
    });

    // The first run opens the native language picker; Welcome and the steps after
    // it are in the language picked (Vietnamese).
    await step('language', () async {
      await shot('01-language');
      await tapText('Tiếng Việt');
    });
    await step('welcome', () async {
      await tapText('Tiếp tục');
      await shot('02-welcome');
    });
    await step('level', () async {
      await tapText('Bắt đầu');
      await tapText('7');
      await shot('03-level');
    });
    await step('topics', () async {
      await tapText('Tiếp tục');
      await shot('04-topics-empty');
      // Tile names join a word's syllables with no-break spaces.
      for (final topic in ['Kinh\u00A0doanh & Khởi\u00A0nghiệp', 'Công\u00A0nghệ & AI', 'Khoa\u00A0học dễ\u00A0hiểu', 'Lịch\u00A0sử']) {
        await tapText(topic);
      }
      await shot('05-topics-picked');
    });
    await step('home', () async {
      await tapText('Tiếp tục');
      await shot('06-home-for-you', waitMs: 5000);
      await tapText('Following');
      await shot('07-home-following', waitMs: 2500);
      await tapText('Trending');
      await shot('08-home-trending', waitMs: 3000);
      await tapText('For You');
    });
    await step('player', () async {
      await t.tap(find.byType(VideoCardTile).first);
      await wait(1500);
      // The thumbnail YouTube shows until the video is cued covers the app's
      // controls (and swallows taps), so wait for the player first.
      if (!await waitFor(
        () =>
            cantPlayShown() ||
            (playerFinder.evaluate().isNotEmpty && state() != PlayerState.unknown && state() != PlayerState.unStarted),
        // Natively the app reloads a player not ready in 30 s once, then says so.
        ms: 75000,
      )) {
        failures.add('player: the video was not ready after 75 s (YouTube state ${state()})');
      }
      await shot('09-player-ready', waitMs: 1500);
      if (cantPlayShown()) {
        blocked = true;
        for (var i = 0; i < failures.length; i++) {
          if (failures[i].startsWith('player:')) failures[i] = 'BLOCKED ${failures[i]}';
        }
        throw StateError('BLOCKED: ${blockReason()}, before it played');
      }
    });
    // No playback needed: the app's own sheets, on the player page before the video
    // starts.
    Future<void> beforePlay(String name, Future<void> Function() body) async {
      if (pageReplaced()) {
        failures.add('BLOCKED $name: skipped, ${blockReason()}');
        return;
      }
      await body();
    }
    await step(
      'speed',
      () => beforePlay('speed', () async {
        await tapLabel('Playback speed');
        await shot('13-speed-sheet');
        if (find.text('0.75x').evaluate().isEmpty) throw StateError('the speed sheet did not open');
        await tapBarrier(const Offset(200, 60));
        // A sheet kept under the subtitle line (a tablet) may not close on that tap.
        if (find.text('0.75x').evaluate().isNotEmpty) {
          Navigator.of(t.element(find.text('0.75x').first)).pop();
          await wait(1000);
        }
      }),
    );
    await step(
      'transcript',
      () => beforePlay('transcript', () async {
        await tapText('Transcript');
        await shot('14-transcript', waitMs: 2500);
        if (find.text('Tap a word or a line').evaluate().isEmpty) throw StateError('the transcript did not open');
        await tapText('Hide');
      }),
    );
    await step('play', () async {
      if (blocked || cantPlayShown()) {
        blocked = true;
        throw StateError('BLOCKED: ${blockReason()}, before it played');
      }
      await showControls('Play');
      await tapLabel('Play');
      // A refusal (the app swaps the player for its "video unavailable" page or its
      // can't-play line) ends the wait as soon as it shows.
      Future<Never> refused() async {
        blocked = true;
        await shot('10-player-blocked');
        // The earlier notes about this player were caused by the refusal too.
        for (var i = 0; i < failures.length; i++) {
          if (failures[i].startsWith('player:') || failures[i].startsWith('play:')) failures[i] = 'BLOCKED ${failures[i]}';
        }
        throw StateError('BLOCKED: the video did not play (YouTube state ${state()}): ${blockReason()}');
      }

      await waitFor(() => playing() || cantPlayShown(), ms: 20000);
      if (!playing()) {
        if (cantPlayShown()) await refused();
        failures.add(
          "play: a tap on the app's Play button did not start playback (YouTube state ${state()}); started it through the controller",
        );
        if (playerFinder.evaluate().isNotEmpty) controller().playVideo();
        await waitFor(() => playing() || cantPlayShown(), ms: 20000);
        if (cantPlayShown()) await refused();
        if (!playing()) throw StateError('the video did not play (YouTube state ${state()})');
      }
      // A subtitle line under the video.
      await waitFor(
        () => find.byWidgetPredicate((w) => w is BilingualLine && !w.overlay).evaluate().isNotEmpty,
        ms: 20000,
      );
      await shot('10-player-playing', waitMs: 5000);
    });
    await step(
      'word sheet',
      () => needsPlayback('word sheet', () async {
        if (!await tapWord(find.byWidgetPredicate((w) => w is BilingualLine && !w.overlay))) {
          throw StateError('a tap on a subtitle word did not open the word sheet');
        }
        await shot('11-word-sheet', waitMs: 2500);
        await tapText('Save word');
        await shot('12-word-saved');
        await closeWordSheet('word sheet');
      }),
    );
    await step(
      'fullscreen',
      () => needsPlayback('fullscreen', () async {
        if (!playing()) controller().playVideo(); // the word sheet pauses the video
        await waitFor(playing, ms: 10000);
        await showControls('Fullscreen');
        await tapLabel('Fullscreen');
        await shot('15-fullscreen', waitMs: 4000);
        await wait(4000); // controls fade out: clean fullscreen with subtitles only
        await shot('16-fullscreen-clean');
        // The word sheet in fullscreen: a side panel over the paused video.
        final overlayLine = find.byWidgetPredicate((w) => w is BilingualLine && w.overlay);
        await waitFor(() => overlayLine.evaluate().isNotEmpty, ms: 15000);
        if (await tapWord(overlayLine)) {
          await shot('16b-fullscreen-word-sheet', waitMs: 2000);
          await closeWordSheet('fullscreen');
        } else {
          failures.add('fullscreen: a tap on a subtitle word did not open the word panel');
        }
        await showControls('Exit fullscreen');
        await tapLabel('Exit fullscreen');
        await wait(2500);
        if (controller().value.fullScreenOption.enabled) throw StateError('Exit fullscreen did not leave fullscreen');
      }),
    );
    await step('back home', () async {
      if (playing()) controller().pauseVideo();
      if (playerFinder.evaluate().isNotEmpty && controller().value.fullScreenOption.enabled) {
        failures.add('back home: still in fullscreen after the fullscreen step; left it through the controller');
        controller().exitFullScreen();
        await wait(2500);
      }
      bool onPlayer() => playerFinder.evaluate().isNotEmpty || pageReplaced() || location().startsWith('/watch');
      if (playerFinder.evaluate().isNotEmpty && (state() == PlayerState.unknown || state() == PlayerState.unStarted)) {
        // Natively YouTube's loading cover (the plugin's, drawn above the screen)
        // hides the player's controls and their Back while the video isn't cued
        // (here: YouTube's player never loaded): the way back is the system Back.
        await t.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/navigation',
          const JSONMethodCodec().encodeMethodCall(const MethodCall('popRoute')),
          (_) {},
        );
        await wait(2000);
        if (onPlayer()) throw StateError("the system Back did not leave the player while YouTube's player was loading");
      } else {
        await tapLabel('Back');
        await wait(2000);
        if (onPlayer()) {
          failures.add("back home: a tap on the player's Back button did not leave the player; went back through the router");
          GoRouter.of(t.element(playerFinder.evaluate().isNotEmpty ? playerFinder.first : find.byType(Scaffold).last)).pop();
          await wait(2000);
        }
      }
      await shot('17-home-continue-bar', waitMs: 2500);
    });
    await step('tabs', () async {
      await tapText('Words', last: true);
      await shot('18-words');
      await tapText('Clips', last: true);
      await shot('19-clips');
      await tapText('Profile', last: true);
      await shot('20-profile');
      await t.drag(find.byType(Scrollable).first, const Offset(0, -600));
      await shot('21-profile-bottom');
    });
    await step('sign in', () async {
      push('/signin');
      await shot('22-sign-in', waitMs: 2000);
      push('/signin/code', extra: 'you@example.com');
      await shot('23-email-code', waitMs: 2000);
    });
    await step('topics settings', () async {
      push('/settings/topics');
      await shot('24-edit-topics', waitMs: 2000);
    });

    await SystemChrome.setPreferredOrientations([]);
    FlutterError.onError = testHandler;
    t.takeException(); // collected above, with details
    final size = screen();
    for (final f in failures.where((f) => f.startsWith('BLOCKED'))) {
      debugPrint('SKIPPED (YouTube bot check): $f');
    }
    final real = failures.where((f) => !f.startsWith('BLOCKED') && !f.contains(': BLOCKED')).toList();
    expect(real, isEmpty, reason: 'screen ${size.width.round()}x${size.height.round()}:\n${real.join('\n')}');
  }, timeout: const Timeout(Duration(minutes: 15)));
}
