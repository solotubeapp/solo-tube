import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/features/player/cropped_player.dart';

void main() {
  final page = File(playerPageAsset).readAsStringSync();

  test('the page has every placeholder youtube_player_iframe fills', () {
    for (final name in ['playerId', 'pointerEvents', 'playerVars', 'platform', 'host', 'videoStateUpdateInterval']) {
      expect(page, contains('<<$name>>'), reason: name);
    }
  });

  test('fillPlayerPage fills known placeholders and leaves unknown ones', () {
    expect(fillPlayerPage('a <<x>> b <<y>>', {'x': '1'}), 'a 1 b <<y>>');
    final filled = fillPlayerPage(page, {
      'playerId': 'youtube_abc',
      'pointerEvents': 'none',
      'playerVars': '{}',
      'platform': 'web',
      'host': 'https://www.youtube.com',
      'videoStateUpdateInterval': '100',
    });
    expect(filled, isNot(contains('<<playerId>>')));
    expect(filled, contains('new YT.Player("youtube_abc"'));
  });

  test('in reach, YouTube\'s UI is turned off inside the player frame', () {
    expect(page, contains("html:not(.st-ad) .ytPlayerControlsContainerHost"));
    expect(page, contains('function stHideChrome()'));
    expect(page, contains("stFrame.addEventListener('load', stHideChrome)"));
    // Out of reach (cross-origin frame), it crops instead.
    expect(page, contains("document.documentElement.classList.add('st-crop')"));
  });

  test('out of reach, the player is taller than the visible video and clipped to it', () {
    expect(page, contains('overflow: hidden'));
    expect(page, contains('--st-crop: max(100px'));
    expect(page, contains('top: calc(var(--st-crop) * -1)'));
    expect(page, contains('height: calc(100% + var(--st-crop) * 2) !important'));
    // No transform on the clipping box (WebKit lets video escape such clips).
    final container = RegExp(r'html\.st-crop \.embed-container \{[^}]*\}').firstMatch(page)!.group(0)!;
    expect(container, isNot(contains('transform')));
  });

  test('ads lift both through stSetAd', () {
    expect(page, contains('function stSetAd(on)'));
    expect(page, contains('html.st-crop.st-uncrop .embed-container'));
    expect(page, contains(".ad-showing, .ad-interrupting"));
    expect(adScript(true), 'try{stSetAd(true);}catch(e){}');
    expect(adScript(false), 'try{stSetAd(false);}catch(e){}');
  });
}
