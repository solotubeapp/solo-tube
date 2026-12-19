import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/core/platform/browser_bar.dart';
import 'package:solo_tube/theme/colors.dart';

/// QA round 5 Android L1 (round 4 #19): the address bar never followed the theme.
void main() {
  const edgeToEdge = SystemUiOverlayStyle(statusBarColor: Color(0x00000000), statusBarIconBrightness: Brightness.dark);

  test('web: the status bar colour (the theme-color meta) is the page colour', () {
    final light = withBrowserBar(edgeToEdge, StColors.lBg, web: true);
    expect(light.statusBarColor, StColors.lBg);
    expect(light.statusBarIconBrightness, Brightness.dark, reason: 'the rest of the style is kept');
    expect(withBrowserBar(edgeToEdge, StColors.bg, web: true).statusBarColor, StColors.bg);
    // The player and Clips used to send none: the engine then removed the meta.
    expect(withBrowserBar(SystemUiOverlayStyle.light, StColors.black, web: true).statusBarColor, StColors.black);
  });

  test('native: the style is unchanged (edge to edge keeps a transparent status bar)', () {
    expect(withBrowserBar(edgeToEdge, StColors.lBg, web: false), same(edgeToEdge));
    expect(withBrowserBar(SystemUiOverlayStyle.light, StColors.black, web: false).statusBarColor, isNull);
  });
}
