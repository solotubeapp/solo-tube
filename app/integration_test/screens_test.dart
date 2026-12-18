// Walks through every wave-1 screen on a real device/simulator and takes a
// screenshot of each (UI review); the ios-screens workflow runs it on an iPhone simulator. Run with:
//   flutter drive --driver=test_driver/integration_test.dart \
//     --target=integration_test/screens_test.dart -d <device> \
//     --dart-define=DATA_SOURCE=static --dart-define=STATIC_BASE=https://solotube-preview.web.app/data \
//     --dart-define=SIGNIN_PREVIEW=true
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/features/home/video_card.dart';
import 'package:solo_tube/features/player/subtitle_band.dart';
import 'package:solo_tube/features/translate/word_sheet.dart';
import 'package:solo_tube/main.dart' as app;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('screens', (t) async {
    final failures = <String>[];

    // Video playback never "settles", so wait by pumping frames for a while.
    Future<void> wait(int ms) async {
      final end = DateTime.now().add(Duration(milliseconds: ms));
      while (DateTime.now().isBefore(end)) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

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
      try {
        await body();
      } catch (e) {
        failures.add('$name: $e');
        debugPrint('STEP FAILED $name: $e');
      }
    }

    Future<void> tapText(String text, {bool last = false}) async {
      final f = find.text(text);
      await t.tap(last ? f.last : f.first, warnIfMissed: false);
      await wait(600);
    }

    Future<void> tapLabel(String label) async {
      await t.tap(find.bySemanticsLabel(label).first, warnIfMissed: false);
      await wait(600);
    }

    void push(String location, {Object? extra}) {
      final ctx = t.element(find.byType(Scaffold).last);
      GoRouter.of(ctx).push(location, extra: extra);
    }

    await (await SharedPreferences.getInstance()).clear();
    app.main();
    await wait(4000);

    await step('welcome', () => shot('01-welcome'));
    await step('language', () async {
      await tapText('Get started');
      await shot('02-language');
    });
    await step('level', () async {
      await tapText('Continue');
      await tapText('7');
      await shot('03-level');
    });
    await step('topics', () async {
      await tapText('Continue');
      await shot('04-topics-empty');
      for (final topic in ['Business & Startup', 'Tech & AI', 'Science & Explained', 'History']) {
        await tapText(topic);
      }
      await shot('05-topics-picked');
    });
    await step('home', () async {
      await tapText('Continue');
      await shot('06-home-for-you', waitMs: 5000);
      await tapText('Following');
      await shot('07-home-following', waitMs: 2500);
      await tapText('Trending');
      await shot('08-home-trending', waitMs: 3000);
      await tapText('For You');
    });
    await step('player', () async {
      await t.tap(find.byType(VideoCardTile).first);
      await shot('09-player-ready', waitMs: 6000);
      await tapLabel('Play');
      await shot('10-player-playing', waitMs: 9000);
    });
    await step('word sheet', () async {
      final band = t.getRect(find.byType(BilingualLine).first);
      for (final dx in [-0.2, 0.1, -0.05, 0.25, -0.3]) {
        if (find.byType(WordSheet).evaluate().isNotEmpty) break;
        await t.tapAt(Offset(band.center.dx + band.width * dx, band.top + 14));
        await wait(1500);
      }
      await shot('11-word-sheet', waitMs: 2500);
      await tapText('Save word');
      await shot('12-word-saved');
      await t.tapAt(const Offset(200, 60));
      await wait(1500);
    });
    await step('speed', () async {
      await tapLabel('Playback speed');
      await shot('13-speed-sheet');
      await t.tapAt(const Offset(200, 60));
      await wait(1000);
    });
    await step('transcript', () async {
      await tapText('Transcript');
      await shot('14-transcript', waitMs: 2500);
      await tapText('Hide');
    });
    await step('fullscreen', () async {
      final video = t.getRect(find.byType(BilingualLine).first);
      await t.tapAt(Offset(video.center.dx, video.top - 100)); // show the video controls
      await wait(400);
      await tapLabel('Fullscreen');
      await shot('15-fullscreen', waitMs: 4000);
      await wait(4000); // controls fade out: clean fullscreen with subtitles only
      await shot('16-fullscreen-clean');
      final size = t.view.physicalSize / t.view.devicePixelRatio;
      await t.tapAt(Offset(size.width / 2, size.height / 2));
      await wait(500);
      await tapLabel('Exit fullscreen');
      await wait(2500);
    });
    await step('back home', () async {
      await tapLabel('Back');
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

    if (failures.isNotEmpty) debugPrint('FAILED STEPS:\n${failures.join('\n')}');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
