import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart' show FeedTab;
import 'package:solo_tube/features/home/home_screen.dart';
import 'package:solo_tube/features/seasonal/seasonal_controller.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/theme/colors.dart';

import '../discover/fakes.dart' show card;
import '../support/fakes.dart';
import '../support/harness.dart' show loadFonts;

class _FeedRepo extends FakeRepo {
  @override
  Future<FeedPage> feed(FeedTab tab, {String? cursor}) async => FeedPage([for (var i = 0; i < 8; i++) card('vid0000000$i', title: 'Video $i')], null);
}

void main() {
  setUpAll(loadFonts);

  for (final light in [false, true]) {
    testWidgets('scrolled cards pass under a hairline below the chips, never between them (${light ? 'light' : 'dark'})', (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final local = LocalStore(await SharedPreferences.getInstance());
      final c = ProviderContainer(
        overrides: [
          localStoreProvider.overrideWithValue(local),
          repositoryProvider.overrideWithValue(_FeedRepo()),
          seasonalPreviewProvider.overrideWithValue('none'),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(theme: buildTheme(light ? Brightness.light : Brightness.dark), home: const HomeScreen()),
        ),
      );
      await tester.pumpAndSettle();
      final p = light ? StPalette.light : StPalette.dark;
      Color line() =>
          ((tester.widget<AnimatedContainer>(find.byKey(const ValueKey('home-chips'))).decoration! as BoxDecoration).border! as Border).bottom.color;
      final chips = tester.getRect(find.byKey(const ValueKey('home-chips')));
      final list = find.byType(Scrollable).last;
      expect(tester.getTopLeft(find.text('Video 0')).dy, greaterThan(chips.bottom));
      expect(line().a, 0, reason: 'no line at the top of the list');

      await tester.drag(list, const Offset(0, -150));
      await tester.pumpAndSettle();
      expect(line(), p.border, reason: 'a hairline marks where the cards pass under');
      // The list is clipped at its own top, below the chips.
      final viewport = tester.getRect(find.descendant(of: list, matching: find.byType(Viewport)).first);
      expect(viewport.top, greaterThanOrEqualTo(chips.bottom));

      await tester.drag(list, const Offset(0, 400));
      await tester.pumpAndSettle();
      expect(line().a, 0);
    });
  }
}
