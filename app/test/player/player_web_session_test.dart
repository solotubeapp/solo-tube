// PlayerSession's web paths on the VM: the YouTube player is called and read
// directly in its frame (a fake page here), its input lock and ad state follow the
// ad detector, and the native app's own fullscreen and duration questions.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/app_frame.dart';
import 'package:solo_tube/core/platform/yt_direct.dart';
import 'package:solo_tube/features/player/player_screen.dart';
import 'package:solo_tube/features/player/player_session.dart';
import 'package:solo_tube/models/models.dart';

import '../support/fake_browser.dart';
import '../support/player_harness.dart';

PlayerSession _session(WidgetTester t) => (t.state(find.byType(PlayerScreen)) as dynamic).s as PlayerSession;

/// A video whose length the catalog doesn't know.
class _NoLengthRepo extends PlayerRepo {
  @override
  Future<VideoDetail> video(String id) async {
    final d = await super.video(id);
    return VideoDetail(
      card: VideoCard(
        id: id,
        title: d.card.title,
        thumbnailUrl: '',
        durationSec: 0,
        publishedAt: null,
        level: 5,
        topicIds: const [1],
        channel: d.card.channel,
      ),
      description: '',
      following: false,
    );
  }
}

void main() {
  tearDown(() {
    AppFrame.fullWindow.reset();
    AppFrame.modals.reset();
  });

  group('on the web', () {
    late FakePlayerFrame frame;
    var state = 1;
    var videoId = playerVideoId;
    var duration = 300.0;

    setUp(() {
      state = 1;
      videoId = playerVideoId;
      duration = 300;
      frame = FakePlayerFrame(
        player: {
          'seekTo': (_) => null,
          'unloadModule': (_) => null,
          'getPlayerState': (_) => state,
          'getCurrentTime': (_) => 1.0,
          'getDuration': (_) => duration,
          'getVideoData': (_) => {'video_id': videoId},
        },
      );
      final host = FakeBrowserHost();
      host.frames[ytElementId(playerVideoId)] = [frame];
      useWeb(host: host);
    });

    List<String> called(String method) => [for (final c in frame.calls) if (c.$1 == method) c.$2.join(',')];

    /// Lets the ad detector's wall-clock readings pass.
    Future<void> readings(WidgetTester t, [int n = 8]) async {
      for (var i = 0; i < n; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await t.pump(const Duration(milliseconds: 250));
      }
    }

    testWidgets('playback unloads YouTube\'s captions and keeps its input locked, through the frame', (t) async {
      final h = await pumpPlayer(t, web: FakeWebFullscreen());
      expect(PlayerSession.adProbeInterval, const Duration(milliseconds: 250));
      await h.state(1);
      expect(called('unloadModule'), ['captions', 'cc']);
      expect(frame.pointerEvents.last, (ytElementId(playerVideoId), 'none'));
      expect(h.page.scripts.where((s) => s.contains('unloadModule')), isEmpty, reason: 'not through the bridge');
      await closePlayer(t);
    });

    testWidgets('a seek calls the player directly with both of its arguments', (t) async {
      final h = await pumpPlayer(t, web: FakeWebFullscreen());
      await h.state(1);
      await h.at(5);
      await tapOverVideo(t, find.bySemanticsLabel('Previous sentence'));
      expect(called('seekTo'), isNotEmpty);
      expect(called('seekTo').last, endsWith(',true'));
      await closePlayer(t);
    });

    testWidgets('an ad: input unlocked and the page told, then locked again when our video is back', (t) async {
      final h = await pumpPlayer(t, web: FakeWebFullscreen());
      await h.state(1);
      await h.at(3);
      final s = _session(t);
      videoId = 'adVideo0001';
      duration = 30;
      await readings(t);
      expect(s.adShowing, isTrue);
      expect(frame.pointerEvents.last.$2, 'auto', reason: 'the ad\'s Skip button can be tapped');
      expect(frame.windowCalls.last.$1, 'stSetAd');
      expect(frame.windowCalls.last.$2, [true]);
      // The ad pauses and plays: that is the ad's, not ours.
      state = 2;
      await h.state(2);
      expect(s.playing, isFalse);
      state = 1;
      await h.state(1);
      expect(s.playing, isTrue);
      // Our video again.
      videoId = playerVideoId;
      duration = 300;
      final unloads = called('unloadModule').length;
      await readings(t, 12);
      expect(s.adShowing, isFalse);
      expect(frame.pointerEvents.last.$2, 'none');
      expect(frame.windowCalls.last.$2, [false]);
      expect(called('unloadModule').length, greaterThan(unloads), reason: 'playback of ours started again');
      await closePlayer(t);
    });

    testWidgets('a player not ready yet reads as nothing', (t) async {
      frame.hasPlayer = false;
      final h = await pumpPlayer(t, web: FakeWebFullscreen());
      await h.state(1);
      await readings(t, 3);
      expect(_session(t).adShowing, isFalse);
      await closePlayer(t);
    });
  });

  group('in the app', () {
    testWidgets('fullscreen is the player\'s own', (t) async {
      final h = await pumpPlayer(t);
      expect(h.web, isNull);
      final s = _session(t);
      expect(s.adProbeRunning, isTrue);
      s.enterFullscreen();
      expect(s.controller.value.fullScreenOption.enabled, isTrue);
      s.exitFullscreen();
      expect(s.controller.value.fullScreenOption.enabled, isFalse);
      await closePlayer(t);
    });

    testWidgets('a length the catalog doesn\'t know is asked of the player until it knows', (t) async {
      final h = await pumpPlayer(t, repo: _NoLengthRepo());
      final s = _session(t);
      h.page.duration = 0;
      await h.state(1);
      await h.at(1);
      await t.pump();
      expect(s.duration, 0);
      h.page.duration = 250;
      await h.at(1.5);
      await t.pump();
      expect(s.duration, 250);
      await closePlayer(t);
    });
  });
}
