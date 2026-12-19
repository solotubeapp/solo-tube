// Android lane (.github/workflows/android.yml), run on an emulator with:
//   flutter drive --driver=test_driver/integration_test.dart \
//     --target=integration_test/android_test.dart -d emulator-5554 \
//     --dart-define=DATA_SOURCE=static --dart-define=STATIC_BASE=https://solotube-preview.web.app/data \
//     --dart-define=SIGNIN_PREVIEW=true
// with deploy/web-preview/e2e/android/native-host.mjs listening on the host.
//
// 1. The screen walkthrough, screens_test.dart, runs unchanged. Its screenshots are
//    taken by the host (adb screencap: the real screen, WebView included) instead of
//    integration_test's own capture, which on Android needs the Flutter surface
//    converted to an image first and does not show the WebView as the user sees it.
//    On screens with a player the host also runs the YouTube-UI check.
// 2. Player states, driven through the app's own controls, with the YouTube-UI
//    check at each step: before start, start, playing, a tap on the video, paused,
//    seek while paused and while playing, next/previous sentence, loop, fullscreen.
//    A tap on the app's Play button must start playback.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';
import 'package:solo_tube/features/player/video_unavailable.dart';
import 'package:solo_tube/main.dart' as app;

import 'screens_test.dart' as walkthrough;

const _host = String.fromEnvironment('E2E_HOST', defaultValue: '10.0.2.2:8765');
const _videos = String.fromEnvironment('E2E_VIDEOS', defaultValue: 'm4sSThxGQL4,FbSNfj2S6Pw');

Future<String> _hostGet(String path, Map<String, String> q) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await client.getUrl(Uri.http(_host, '/$path', q));
    final res = await req.close().timeout(const Duration(seconds: 150));
    final body = await res.transform(utf8.decoder).join();
    return res.statusCode == 200 ? body : 'ERR ${res.statusCode} $body';
  } catch (e) {
    return 'ERR $e';
  } finally {
    client.close(force: true);
  }
}

/// youtube_player_iframe turns WebView debugging off for every new player; the host
/// needs it on to inspect YouTube's frame.
Future<void> _inspectable() async {
  try {
    await AndroidWebViewController.enableDebugging(true);
  } catch (_) {}
}

/// Screenshots go to the host (see the file comment).
class _HostScreenshotBinding extends IntegrationTestWidgetsFlutterBinding {
  @override
  Future<List<int>> takeScreenshot(String screenshotName, [Map<String, Object?>? args]) async {
    await _inspectable();
    final r = await _hostGet('shot', {'name': screenshotName});
    if (r.startsWith('ERR')) throw StateError('host screenshot failed: $r');
    return const <int>[];
  }
}

void main() {
  _HostScreenshotBinding();
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  assert(binding is _HostScreenshotBinding);

  walkthrough.main();

  testWidgets('player states', (t) async {
    final failures = <String>[];

    // Waits by pumping frames (playback never settles); host calls pump meanwhile so
    // the screen keeps updating while the host inspects it.
    Future<void> wait(int ms) async {
      final end = DateTime.now().add(Duration(milliseconds: ms));
      while (DateTime.now().isBefore(end)) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    Future<String> host(String path, Map<String, String> q) async {
      var done = false;
      String? out;
      _hostGet(path, q).then((r) {
        out = r;
        done = true;
      });
      final end = DateTime.now().add(const Duration(seconds: 160));
      while (!done && DateTime.now().isBefore(end)) {
        await t.pump(const Duration(milliseconds: 100));
      }
      return out ?? 'ERR no answer from the host';
    }

    void fail(String msg) {
      failures.add(msg);
      debugPrint('PLAYER STEP FAILED: $msg');
      _hostGet('fail', {'msg': msg});
    }

    // YouTube refusing playback (its bot check on CI runners): the frame says so at
    // some checkpoint (the app may replace the player a moment later), or the app
    // shows its "video unavailable" page instead of the player, or its "can't play"
    // line under the video.
    final botCheck = RegExp(r"not a bot|Sign in to confirm|content isn.t available|Video unavailable");
    var sawBotCheck = false;
    bool appShowsRefusal() =>
        find.byType(VideoUnavailableView).evaluate().isNotEmpty ||
        find.textContaining("can't play this video right now").evaluate().isNotEmpty;

    // With the player gone (the app's "video unavailable" page) the black box where it was.
    Rect playerRect() {
      final f = find.byType(YoutubePlayer);
      if (f.evaluate().isNotEmpty) return t.getRect(f.first);
      final w = t.view.physicalSize.width / t.view.devicePixelRatio;
      return Rect.fromLTWH(0, t.view.padding.top / t.view.devicePixelRatio, w, w * 9 / 16);
    }

    // One YouTube-UI checkpoint. Returns the host's answer (state, time, leaks).
    var videoId = '';
    Future<Map<String, dynamic>> check(String name) async {
      final r = playerRect();
      final dpr = t.view.devicePixelRatio;
      final body = await host('check', {
        'name': name,
        'id': videoId,
        'l': '${r.left}',
        't': '${r.top}',
        'w': '${r.width}',
        'h': '${r.height}',
        'dpr': '$dpr',
      });
      if (body.startsWith('ERR')) {
        fail('$name: host check failed: $body');
        return const {};
      }
      final m = jsonDecode(body) as Map<String, dynamic>;
      if (botCheck.hasMatch('${m['err'] ?? ''}')) sawBotCheck = true;
      final leaks = (m['leaks'] as List?) ?? const [];
      if (leaks.isNotEmpty) failures.add('$name: YouTube UI visible: ${leaks.join('; ')}');
      return m;
    }

    // Checkpoints at several times after an action (ms since the action).
    Future<Map<String, dynamic>> at(String label, List<int> delays) async {
      final t0 = DateTime.now();
      var last = <String, dynamic>{};
      for (final d in delays) {
        final left = d - DateTime.now().difference(t0).inMilliseconds;
        if (left > 0) await wait(left);
        last = await check('$label-${d}ms');
      }
      return last;
    }

    Future<double?> time() async {
      final m = await check('probe');
      return (m['t'] as num?)?.toDouble();
    }

    // A button by its label, or by its tooltip (an IconButton's 'Back'); one that a
    // tap reaches first (a covered copy may also be in the tree).
    Future<void> tapLabel(String label) async {
      var f = find.bySemanticsLabel(label).hitTestable();
      if (f.evaluate().isEmpty) f = find.byTooltip(label).hitTestable();
      if (f.evaluate().isEmpty) f = find.bySemanticsLabel(label);
      if (f.evaluate().isEmpty) f = find.byTooltip(label);
      if (f.evaluate().isEmpty) throw StateError('no "$label" on screen');
      await t.tap(f.first, warnIfMissed: false);
    }

    // Shows the app's controls over the video (a tap toggles them; they hide 4 s
    // after playback starts), so the next button tap lands.
    Future<void> showControls(String button) async {
      final r = playerRect();
      for (var i = 0; i < 3; i++) {
        // Hidden controls may also sit under the layer that takes taps on the video.
        final f = find.bySemanticsLabel(button).hitTestable();
        if (f.evaluate().isNotEmpty) {
          final op = t.widgetList<AnimatedOpacity>(find.ancestor(of: f.first, matching: find.byType(AnimatedOpacity)));
          if (op.isEmpty || op.first.opacity > 0.5) return;
        }
        await t.tapAt(Offset(r.left + r.width * 0.35, r.top + r.height * 0.6));
        await wait(700);
      }
    }

    Future<void> doubleTap(double fx) async {
      final r = playerRect();
      final p = Offset(r.left + r.width * fx, r.top + r.height * 0.55);
      await t.tapAt(p);
      await t.pump(const Duration(milliseconds: 90));
      await t.tapAt(p);
      await wait(400);
    }

    // [blocked]: YouTube refused playback; the app then shows its own "can't play"
    // line instead of subtitles and drops the video controls. A failure in that state
    // is marked as following from the bot check (never as passed).
    Future<void> step(String name, Future<void> Function() body, {bool blocked = false}) async {
      try {
        await body();
      } catch (e) {
        fail(
          blocked && appShowsRefusal()
              ? 'BLOCKED (follows from YouTube\'s bot check: the app shows "YouTube can\'t play this video right now" instead of subtitles and controls): $name: $e'
              : '$name: $e',
        );
      }
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    await prefs.setBool('onboarded', true);
    await prefs.setString('native_lang', 'vi');
    await prefs.setStringList('topics', ['1', '2', '3']);
    app.main();
    await wait(5000);

    for (final id in _videos.split(',')) {
      videoId = id;
      var blocked = false; // YouTube's bot check on this machine: nothing can play
      sawBotCheck = false;
      await step('$id open', () async {
        final ctx = t.element(find.byType(Scaffold).last);
        GoRouter.of(ctx).push('/watch/$id');
        await wait(2500);
        await _inspectable();
        await wait(5000);
        await check('$id-01-before-play');
      });
      await step('$id start', () async {
        await tapLabel('Play'); // the app's play button, a real tap
        var m = await at('$id-02-start', [300, 1500, 4000]);
        for (var i = 0; i < 8 && m['state'] != 1; i++) {
          await wait(1000);
          m = await check('$id-02-start-wait${i + 1}');
        }
        if (m['state'] != 1) {
          // The app replaces a refused video with its "video unavailable" page, so
          // YouTube's own message may be gone by the last checkpoint: any checkpoint
          // that saw it counts, and so does the app's own page or line.
          blocked = sawBotCheck || appShowsRefusal();
          fail(
            blocked
                ? 'BLOCKED: $id: YouTube refused playback on this runner ("Sign in to confirm you\'re not a bot"); play, pause, seek, next/previous sentence and loop could not be tested'
                : '$id: a tap on the app\'s Play button did not start playback (YouTube state ${m['state']}, t=${m['t']}, YouTube error "${m['err'] ?? ''}")',
          );
        }
      });
      // The YouTube-UI check still runs in the state YouTube is in; the steps that
      // need playback are skipped when nothing can play.
      await step('$id tap on video (blocked)', () async {
        if (!blocked) return;
        final r = playerRect();
        await t.tapAt(Offset(r.left + r.width * 0.2, r.top + r.height * 0.5));
        await at('$id-04-tap-video', [400, 1200, 3000]);
      });
      if (!blocked) {
        await step('$id playing', () async {
          await at('$id-03-playing', [6000]);
        });
        await step('$id tap on video', () async {
          final r = playerRect();
          await t.tapAt(Offset(r.left + r.width * 0.2, r.top + r.height * 0.5));
          await at('$id-04-tap-video', [400, 1200, 3000]);
          await t.tapAt(Offset(r.left + r.width * 0.8, r.top + r.height * 0.3));
          await at('$id-05-tap2-video', [400, 2000]);
        });
        await step('$id pause', () async {
          await showControls('Pause');
          await tapLabel('Pause');
          final m = await at('$id-06-paused', [500, 2000, 6000]);
          if (m['state'] != 2) fail('$id: the app\'s Pause button did not pause (YouTube state ${m['state']})');
        });
        await step('$id seek while paused', () async {
          final before = await time();
          await doubleTap(0.8);
          final m = await at('$id-07-seek-paused', [300, 1500, 3000]);
          final after = (m['t'] as num?)?.toDouble();
          if (before != null && after != null && after < before + 3) {
            fail('$id: double tap right did not seek forward ($before -> $after)');
          }
        });
        await step('$id resume', () async {
          await showControls('Play');
          await tapLabel('Play');
          final m = await at('$id-08-resume', [300, 1500, 4000]);
          if (m['state'] != 1) fail('$id: Play after pause did not resume (YouTube state ${m['state']})');
        });
        await step('$id seek while playing', () async {
          final before = await time();
          await doubleTap(0.8);
          final m = await at('$id-09-seek-playing', [300, 1000, 2500]);
          final after = (m['t'] as num?)?.toDouble();
          if (before != null && after != null && after < before + 3) {
            fail('$id: double tap right while playing did not seek forward ($before -> $after)');
          }
          await doubleTap(0.2);
          await at('$id-10-seek-back', [300, 1500]);
        });
        await step('$id next and previous sentence', () async {
          await tapLabel('Next sentence');
          await at('$id-11-next-sentence', [300, 1500]);
          await tapLabel('Previous sentence');
          await at('$id-12-previous-sentence', [300, 1500]);
        });
        await step('$id loop', () async {
          await tapLabel('Loop this sentence');
          await at('$id-13-loop', [1000, 6000]);
          await tapLabel('Loop this sentence');
          await wait(500);
        });
      }
      await step('$id fullscreen${blocked ? ' (while YouTube refused playback)' : ''}', () async {
        if (blocked && find.byType(VideoUnavailableView).evaluate().isNotEmpty) {
          fail('BLOCKED: $id: fullscreen skipped, the app shows its "video unavailable" page (YouTube refused playback)');
          return;
        }
        await showControls('Fullscreen');
        await tapLabel('Fullscreen');
        await at('$id-14-fullscreen', [1500, 4000, 8000]);
        final size = t.view.physicalSize / t.view.devicePixelRatio;
        await t.tapAt(Offset(size.width * 0.3, size.height / 2));
        await at('$id-15-fullscreen-tap', [400, 2000]);
        await showControls('Exit fullscreen');
        await tapLabel('Exit fullscreen');
        await wait(3000);
        await check('$id-16-after-fullscreen');
      }, blocked: blocked);
      await step('$id back', () async {
        final f = find.byType(YoutubePlayer);
        final st = f.evaluate().isEmpty ? null : t.widget<YoutubePlayer>(f.first).controller.value.playerState;
        if (st == PlayerState.unknown || st == PlayerState.unStarted) {
          // YouTube's loading cover (the plugin's, drawn above the screen) hides the
          // player's controls and their Back while the video isn't cued: the way back
          // is the system Back.
          await t.binding.defaultBinaryMessenger.handlePlatformMessage(
            'flutter/navigation',
            const JSONMethodCodec().encodeMethodCall(const MethodCall('popRoute')),
            (_) {},
          );
        } else {
          await tapLabel('Back');
        }
        await wait(2500);
        if (find.byType(YoutubePlayer).evaluate().isNotEmpty || find.byType(VideoUnavailableView).evaluate().isNotEmpty) {
          throw StateError('Back did not leave the player');
        }
      });
    }

    final summary = await _hostGet('log', {'msg': 'player states done, ${failures.length} failures'});
    debugPrint('host: $summary');
    // Owner's rule: what YouTube's bot check on the runner prevents is skipped, not failed.
    final real = failures.where((f) => !f.contains('BLOCKED')).toList();
    expect(real, isEmpty, reason: real.join('\n'));
  }, timeout: const Timeout(Duration(minutes: 25)));
}
