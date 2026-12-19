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
  _FeedRepo([this.count = 8]);
  final int count;

  @override
  Future<FeedPage> feed(FeedTab tab, {String? cursor}) async => FeedPage([for (var i = 0; i < count; i++) card('vid0000000$i', title: 'Video $i')], null);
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

  group('a tablet shows the feed in two columns (QA round 5 iPad H2)', () {
    Future<void> pumpHome(WidgetTester tester, Size size, {int count = 7}) async {
      tester.view.physicalSize = size * 2;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final local = LocalStore(await SharedPreferences.getInstance());
      final c = ProviderContainer(
        overrides: [
          localStoreProvider.overrideWithValue(local),
          repositoryProvider.overrideWithValue(_FeedRepo(count)),
          seasonalPreviewProvider.overrideWithValue('none'),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(theme: buildTheme(Brightness.dark), home: const HomeScreen()),
        ),
      );
      await tester.pumpAndSettle();
    }

    test('one column on a phone, two where each card gets 300 px', () {
      expect(feedColumns(390), 1);
      expect(feedColumns(599), 1);
      // Split view on an iPad: 290 px cards cut their titles (QA round 6 iPad L3).
      expect(feedColumns(640), 1);
      expect(feedColumns(647), 1);
      expect(feedColumns(648), 2, reason: 'two 300 px cards');
      expect(feedColumns(694), 2);
      expect(feedColumns(840), 2);
      // Larger text needs wider cards.
      expect(feedColumns(694, scaler: const TextScaler.linear(1.3)), 1);
      expect(feedColumns(840, scaler: const TextScaler.linear(1.3)), 2);
    });

    testWidgets('cards side by side, 16 px apart; an odd last card keeps its width', (tester) async {
      await pumpHome(tester, const Size(820, 1180));
      final first = tester.getRect(find.text('Video 0'));
      final second = tester.getRect(find.text('Video 1'));
      expect(second.top, first.top, reason: 'the same row');
      expect(second.left, greaterThan(410));
      final third = tester.getRect(find.text('Video 2'));
      expect(third.top, greaterThan(first.bottom));
      expect(third.left, first.left);
      await tester.scrollUntilVisible(find.text('Video 6'), 300, scrollable: find.byType(Scrollable).last);
      await tester.pumpAndSettle();
      expect(tester.getRect(find.text('Video 6')).left, first.left);
      expect(tester.takeException(), isNull);
    });

    testWidgets('iPad split view at 640: one card per row, titles whole (QA round 6 iPad L3)', (tester) async {
      await pumpHome(tester, const Size(640, 1024));
      final first = tester.getRect(find.text('Video 0'));
      expect(tester.getRect(find.text('Video 1')).top, greaterThan(first.bottom));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a phone keeps one card per row', (tester) async {
      await pumpHome(tester, const Size(390, 844));
      expect(tester.getRect(find.text('Video 1')).top, greaterThan(tester.getRect(find.text('Video 0')).bottom));
    });
  });
}
