import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/features/player/player_screen.dart';

/// QA round 4 #9: the Auto-pause chip was cut to "⏸ –" on an iPhone SE; it is an
/// icon with a tooltip wherever its label can't be read whole.
void main() {
  test('label where it fits, icon only where it would be cut, at 100% and 130% text', () {
    const normal = TextScaler.noScaling;
    final large = const TextScaler.linear(1.3);
    expect(autoPauseIconOnly(120, normal), isFalse, reason: 'iPhone 15: "Auto-pause"');
    expect(autoPauseIconOnly(60, normal), isTrue, reason: 'iPhone SE (320 pt)');
    expect(autoPauseIconOnly(120, large), isTrue, reason: '130% text on a 390 pt phone');
    expect(autoPauseIconOnly(140, large), isFalse);
  });
}
