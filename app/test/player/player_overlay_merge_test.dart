import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/app_frame.dart';
import 'package:solo_tube/features/player/hidden_controls.dart';
import 'package:solo_tube/features/player/player_screen.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../support/player_harness.dart';

/// Behaviour taken from the wave-1 player into the shared overlay.
void main() {
  tearDown(() {
    AppFrame.fullWindow.reset();
    AppFrame.modals.reset();
  });

  testWidgets('buffering (a loop or sentence seek) never brings the controls up', (t) async {
    final h = await pumpPlayer(t, view: const Size(844, 390));
    await t.pump();
    await h.at(5);
    await h.state(1);
    await t.pump(const Duration(seconds: 5));
    expect(find.byType(HiddenPlayerControls), findsOneWidget);
    await h.state(3); // buffering
    expect(find.byType(HiddenPlayerControls), findsOneWidget, reason: 'buffering is not a pause');
    await h.state(2); // a real pause shows them
    expect(find.byType(HiddenPlayerControls), findsNothing);
    await closePlayer(t);
  });

  testWidgets('controls hide 4 s after playback starts; a press on them keeps them up', (t) async {
    final h = await pumpPlayer(t, view: const Size(844, 390));
    await t.pump();
    await h.at(5);
    await h.state(1);
    await t.pump(const Duration(seconds: 3));
    expect(find.byType(HiddenPlayerControls), findsNothing, reason: 'still up after 3 s');
    // A press on a control (the speed chip, its sheet closed again) restarts the wait.
    final gesture = await t.startGesture(t.getCenter(find.bySemanticsLabel('Loop this sentence')));
    await gesture.up();
    await t.pump(const Duration(seconds: 3));
    expect(find.byType(HiddenPlayerControls), findsNothing, reason: '3 s after the press');
    await t.pump(const Duration(seconds: 2));
    expect(find.byType(HiddenPlayerControls), findsOneWidget);
    await closePlayer(t);
  });

  testWidgets('native player: Back is drawn in the overlay, above the video', (t) async {
    await pumpPlayer(t);
    final back = find.bySemanticsLabel('Back');
    expect(back, findsOneWidget);
    expect(find.descendant(of: find.byType(PlayerOverlay), matching: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Back')), findsOneWidget);
    await tapOverVideo(t, back);
    expect(find.text('route:home'), findsOneWidget);
    await closePlayer(t);
  });

  testWidgets('paused: a bigger play button, so YouTube\'s own never shows around it', (t) async {
    final h = await pumpPlayer(t);
    await h.at(5);
    await h.state(1);
    final playing = t.getSize(find.bySemanticsLabel('Pause'));
    await h.state(2);
    final paused = t.getSize(find.bySemanticsLabel('Play'));
    expect(playing.width, 56);
    expect(paused.width, 72);
    expect(find.byType(YoutubePlayer), findsOneWidget);
    await closePlayer(t);
  });
}
