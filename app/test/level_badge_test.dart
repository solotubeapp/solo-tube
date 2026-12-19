import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/theme/colors.dart';
import 'package:solo_tube/widgets/common.dart';

import 'support/contrast.dart';

void main() {
  test('the level badge reads at 4.5:1 or more over any thumbnail, the light placeholder included', () {
    for (final under in [Colors.white, StPalette.light.surface, StPalette.dark.surface, const Color(0xFF808080), Colors.black]) {
      final bg = Color.alphaBlend(LevelBadge.backdrop, under);
      expect(contrastRatio(StColors.green, bg), greaterThanOrEqualTo(4.5), reason: 'over $under');
    }
  });

  testWidgets('the badge uses that backdrop', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: const Center(child: LevelBadge(videoLevel: 6, userLevel: 5)),
      ),
    );
    final box = tester.widget<Container>(find.descendant(of: find.byType(LevelBadge), matching: find.byType(Container)));
    expect((box.decoration! as BoxDecoration).color, LevelBadge.backdrop);
    expect(find.textContaining(' · '), findsOneWidget);
  });
}
