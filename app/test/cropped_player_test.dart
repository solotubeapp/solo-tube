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
    expect(page, contains('--st-crop: max(128px'));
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

  group('QA round 8', () {
    test('the cropped box is laid out in whole device pixels (no black hairline at its edges)', () {
      final container = RegExp(r'html\.st-crop \.embed-container \{[^}]*\}').firstMatch(page)!.group(0)!;
      expect(container, contains('var(--st-box-w'));
      expect(container, contains('var(--st-box-l'));
      expect(page, contains('function stBoxFor(W, H, dpr)'));
      expect(page, contains('stBox();'));
    });

    // The box arithmetic itself, run in Node where there is one.
    final node = ['/usr/bin/node', '/usr/local/bin/node', '/opt/node22/bin/node'].where((p) => File(p).existsSync()).firstOrNull;
    test('stBoxFor: within a pixel and a half of the frame it takes the frame; else whole device pixels', () {
      final fn = RegExp(r'function stBoxFor\(W, H, dpr\) \{[\s\S]*?\n      \}').firstMatch(page)!.group(0)!;
      final cases = [
        [390, 219, 3], // iPhone: 219.375 tall video in a 219 frame (QA: 389 px box)
        [678, 381, 2], // iPad split view (QA: 677 of 678)
        [1366, 768, 2], // fullscreen (QA: 1365 of 1366)
        [844, 390, 3], // a sideways phone: 693 wide, centred
        [412, 232, 2.625],
      ];
      final script = '$fn\nconsole.log(JSON.stringify(${cases.map((c) => 'stBoxFor(${c.join(',')})').toList()}));';
      final out = Process.runSync(node!, ['-e', script]);
      expect(out.exitCode, 0, reason: '${out.stderr}');
      final boxes = (RegExp(r'\{[^}]*\}').allMatches(out.stdout as String)).map((m) => m.group(0)!).toList();
      Map<String, num> parse(String b) => {
        for (final m in RegExp(r'"(\w)":([\d.]+)').allMatches(b)) m.group(1)!: num.parse(m.group(2)!),
      };
      expect(parse(boxes[0]), {'w': 390, 'h': 219, 'l': 0, 't': 0});
      expect(parse(boxes[1])['w'], 678);
      expect(parse(boxes[2]), {'w': 1366, 'h': 768, 'l': 0, 't': 0});
      final side = parse(boxes[3]);
      expect(side['h'], 390);
      expect((side['w']! * 3) % 1, 0, reason: 'whole device pixels');
      expect(side['w']!, greaterThanOrEqualTo(390 * 16 / 9));
      expect((side['l']! * 3) % 1, 0);
      final android = parse(boxes[4]);
      expect(android['w'], 412);
    }, skip: node == null ? 'no Node here' : false);

    test('natively, a player whose UI classes are gone is cropped instead (Android L4)', () {
      expect(page, contains('function stCheckHidden()'));
      expect(page, contains("if (event.data == 1) stCheckHidden();"));
      final check = RegExp(r'function stCheckHidden\(\) \{[\s\S]*?\n      \}').firstMatch(page)!.group(0)!;
      expect(check, contains('ST_KNOWN'));
      expect(check, contains("classList.add('st-crop')"));
      // Every container it looks for is one the style turns off.
      for (final c in ['.ytPlayerControlsContainerHost', '.ytp-chrome-top', '.ytp-chrome-bottom']) {
        expect(page, contains('html:not(.st-ad) $c'), reason: c);
      }
    });
  });
}
