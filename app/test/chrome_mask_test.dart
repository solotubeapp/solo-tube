import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/features/player/chrome_mask.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

ChromeMask mask(
  PlayerState state, {
  bool started = true,
  bool seeked = false,
  bool firstTop = false,
  bool ad = false,
}) => chromeMaskFor(state: state, started: started, recentlySeeked: seeked, firstStartTop: firstTop, ad: ad);

const both = ChromeMask(top: true, bottom: true);
const thumb = ChromeMask(thumbnail: true);

void main() {
  group('chromeMaskFor', () {
    test('before the first play the thumbnail covers YouTube\'s cued screen', () {
      for (final st in PlayerState.values) {
        expect(mask(st, started: false), thumb, reason: '$st');
      }
    });

    test('at the end the thumbnail covers the end screen', () {
      expect(mask(PlayerState.ended), thumb);
      expect(mask(PlayerState.ended, seeked: true, firstTop: true), thumb);
    });

    test('clean playback draws nothing', () {
      expect(mask(PlayerState.playing), ChromeMask.none);
      expect(mask(PlayerState.playing).isNone, isTrue);
    });

    test('just after a start, resume or seek: both bands, no dim', () {
      expect(mask(PlayerState.playing, seeked: true), both);
      expect(mask(PlayerState.playing, seeked: true, firstTop: true), both);
    });

    test('first seconds of the first play: top band only (paid-promotion label)', () {
      expect(mask(PlayerState.playing, firstTop: true), const ChromeMask(top: true));
    });

    test('paused: both bands and the dimmed frame', () {
      expect(mask(PlayerState.paused), const ChromeMask(top: true, bottom: true, dim: true));
      expect(mask(PlayerState.paused, seeked: true), const ChromeMask(top: true, bottom: true, dim: true));
    });

    test('buffering and an unknown state after a start: both bands', () {
      for (final st in [PlayerState.buffering, PlayerState.unknown]) {
        expect(mask(st), both, reason: '$st');
      }
    });

    test('cued or unstarted after a start (a start that failed): the thumbnail', () {
      // Real Mobile Safari: a tap started playback for a moment, YouTube fell back to
      // its cued screen and its big play button showed between the two bands.
      for (final st in [PlayerState.cued, PlayerState.unStarted]) {
        expect(mask(st), const ChromeMask(thumbnail: true), reason: '$st');
        expect(mask(st, seeked: true), const ChromeMask(thumbnail: true), reason: '$st');
      }
    });

    test('a cued player is covered even if an ad is suspected', () {
      expect(mask(PlayerState.cued, ad: true), const ChromeMask(thumbnail: true));
      expect(mask(PlayerState.unStarted, ad: true, started: false), const ChromeMask(thumbnail: true));
    });

    test('an ad lifts everything while it plays', () {
      for (final st in PlayerState.values.where((st) => st != PlayerState.cued && st != PlayerState.unStarted)) {
        expect(mask(st, ad: true), ChromeMask.none, reason: '$st');
        expect(mask(st, ad: true, started: false, seeked: true, firstTop: true), ChromeMask.none, reason: '$st');
      }
    });

    test('YouTube UI is covered in every non-ad state that can show it', () {
      // Paused, buffering and seeks show both rows: both bands, whatever else holds.
      for (final st in [PlayerState.paused, PlayerState.buffering]) {
        for (final seeked in [false, true]) {
          for (final firstTop in [false, true]) {
            final m = mask(st, seeked: seeked, firstTop: firstTop);
            expect(m.top && m.bottom, isTrue, reason: '$st seeked=$seeked firstTop=$firstTop');
          }
        }
      }
    });
  });

  group('ChromeBands', () {
    test('portrait boxes: the measured UI plus the margin, in points', () {
      // 430 pt wide phone (IMG_7128): 242 pt box.
      expect(ChromeBands.top(242), closeTo(52 + ChromeBands.margin, 0.01));
      expect(ChromeBands.bottom(242), closeTo(60 + ChromeBands.margin, 0.01));
      // 402 pt wide phone (WebKit gate): 226 pt box, the UI keeps its size.
      expect(ChromeBands.top(226), closeTo(52 + ChromeBands.margin, 0.01));
      expect(ChromeBands.bottom(226), closeTo(60 + ChromeBands.margin, 0.01));
      // Narrow phone: still the full UI height.
      expect(ChromeBands.top(180), greaterThanOrEqualTo(52));
      expect(ChromeBands.bottom(180), greaterThanOrEqualTo(60));
    });

    test('bands always cover the measured UI, also if YouTube scales it with the box', () {
      for (var h = 150.0; h <= 1200; h += 10) {
        final scale = h > 242 ? h / 242 : 1.0;
        expect(ChromeBands.top(h), greaterThanOrEqualTo(52 * scale), reason: 'h=$h');
        expect(ChromeBands.bottom(h), greaterThanOrEqualTo(60 * scale), reason: 'h=$h');
        expect(ChromeBands.top(h) + ChromeBands.bottom(h), lessThanOrEqualTo(h), reason: 'h=$h');
      }
    });

    test('smaller than the old 24 % / 28 % bands in portrait', () {
      expect(ChromeBands.top(242) / 242, lessThan(0.24));
      expect(ChromeBands.bottom(242) / 242, lessThan(0.28));
    });

    test('empty box', () {
      expect(ChromeBands.top(0), 0);
      expect(ChromeBands.bottom(0), 0);
    });
  });
}
