import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/features/player/chrome_mask.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

bool cover(PlayerState state, {bool started = true, bool ad = false}) =>
    coverWithThumbnail(state: state, started: started, ad: ad);

void main() {
  group('coverWithThumbnail', () {
    test('before the first play the thumbnail covers YouTube\'s cued screen', () {
      for (final st in PlayerState.values) {
        expect(cover(st, started: false), isTrue, reason: '$st');
      }
    });

    test('at the end the thumbnail covers the end screen', () {
      expect(cover(PlayerState.ended), isTrue);
    });

    test('playing, paused and buffering are never covered (YouTube UI is cropped off)', () {
      for (final st in [PlayerState.playing, PlayerState.paused, PlayerState.buffering, PlayerState.unknown]) {
        expect(cover(st), isFalse, reason: '$st');
      }
    });

    test('cued or unstarted after a start (a start that failed): the thumbnail', () {
      for (final st in [PlayerState.cued, PlayerState.unStarted]) {
        expect(cover(st), isTrue, reason: '$st');
      }
    });

    test('a cued player is covered even if an ad is suspected', () {
      expect(cover(PlayerState.cued, ad: true), isTrue);
      expect(cover(PlayerState.unStarted, ad: true, started: false), isTrue);
    });

    test('an ad is never covered while it plays, pauses, buffers or ends', () {
      for (final st in PlayerState.values.where((st) => st != PlayerState.cued && st != PlayerState.unStarted)) {
        expect(cover(st, ad: true), isFalse, reason: '$st');
        expect(cover(st, ad: true, started: false), isFalse, reason: '$st');
      }
    });
  });
}
