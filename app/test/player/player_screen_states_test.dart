import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/app_frame.dart';
import 'package:solo_tube/core/connectivity.dart';
import 'package:solo_tube/data/repository.dart' show NotFoundException;
import 'package:solo_tube/features/player/player_screen.dart';
import 'package:solo_tube/features/player/player_session.dart';
import 'package:solo_tube/features/player/video_unavailable.dart';
import 'package:solo_tube/models/community_models.dart';
import 'package:solo_tube/models/models.dart';

import '../support/fakes.dart';
import '../support/player_harness.dart';

PlayerSession _session(WidgetTester t) => (t.state(find.byType(PlayerScreen)) as dynamic).s as PlayerSession;
ProviderContainer _container(WidgetTester t) => ProviderScope.containerOf(t.element(find.byType(PlayerScreen)));

/// The video is gone from the catalog, or can't be reached for a while.
class _StateRepo extends PlayerRepo {
  Object? videoError;
  bool noSubtitles = false;
  int videoCalls = 0;

  @override
  Future<VideoDetail> video(String id) async {
    videoCalls++;
    final e = videoError;
    if (e != null) throw e;
    return super.video(id);
  }

  @override
  Future<List<Cue>> subtitles(String id, String lang) async {
    if (noSubtitles) throw const NotFoundException();
    return super.subtitles(id, lang);
  }
}

void main() {
  tearDown(() {
    AppFrame.fullWindow.reset();
    AppFrame.modals.reset();
  });

  testWidgets('a video gone from the catalog says it was removed (and reports nothing)', (t) async {
    await pumpPlayer(t, repo: _StateRepo()..videoError = const NotFoundException());
    await t.pump();
    final view = t.widget<VideoUnavailableView>(find.byType(VideoUnavailableView));
    expect(view.reason, UnavailableReason.removed);
    expect(view.report, isFalse);
    await closePlayer(t);
  });

  testWidgets('a video that failed offline loads by itself once the network is back', (t) async {
    final repo = _StateRepo()..videoError = offlineError();
    await pumpPlayer(t, repo: repo);
    await t.pump();
    final s = _session(t);
    expect(s.loadError, isNotNull);
    final net = _container(t).read(networkStatusProvider.notifier);
    net.report(offlineError());
    await t.pump();
    expect(repo.videoCalls, 1);
    repo.videoError = null;
    net.reportOk();
    await t.pump();
    await t.pump();
    expect(repo.videoCalls, 2);
    expect(s.loadError, isNull);
    expect(s.detail, isNotNull);
    await closePlayer(t);
  });

  testWidgets("the system Back leaves the web's own fullscreen before the page", (t) async {
    final h = await pumpPlayer(t, web: FakeWebFullscreen());
    final s = _session(t);
    s.enterFullscreen();
    await t.pump();
    expect(s.pseudoFullscreen, isTrue);
    await t.binding.handlePopRoute();
    await t.pump();
    expect(s.pseudoFullscreen, isFalse);
    expect(h.web!.exits, 1);
    expect(find.byType(PlayerScreen), findsOneWidget, reason: 'still on the player');
    await closePlayer(t);
  });

  testWidgets('a phone held sideways, without subtitles: they are being prepared, said over the picture', (t) async {
    final h = await pumpPlayer(t, view: const Size(844, 390), repo: _StateRepo()..noSubtitles = true);
    final s = _session(t);
    expect(s.subtitlesMissing, isTrue);
    await h.state(1);
    await t.pump();
    expect(find.text('Subtitles for this video are being prepared.'), findsOneWidget);
    await closePlayer(t);
  });
}
