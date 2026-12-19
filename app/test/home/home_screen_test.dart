import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart' show FeedTab;
import 'package:solo_tube/features/home/home_screen.dart';
import 'package:solo_tube/features/home/video_card.dart';
import 'package:solo_tube/features/seasonal/seasonal_controller.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/theme/colors.dart';

import '../discover/fakes.dart' show card;
import '../support/fakes.dart';
import '../support/harness.dart' show loadFonts;
import '../support/touch_area.dart';

class _FeedRepo extends FakeRepo {
  _FeedRepo([this.count = 8]);
  final int count;

  @override
  Future<FeedPage> feed(FeedTab tab, {String? cursor}) async => FeedPage([for (var i = 0; i < count; i++) card('vid0000000$i', title: 'Video $i')], null);
}

/// The longest lines the QA saw cut at a 678-720 px split view (round 7 iPad L1).
class _LongRepo extends FakeRepo {
  @override
  Future<FeedPage> feed(FeedTab tab, {String? cursor}) async {
    int topic(String name) => Topic.all.firstWhere((t) => t.name == name).id;
    VideoCard v(String id, String title, String channel, String topicName, int sec) => VideoCard(
      id: id,
      title: title,
      thumbnailUrl: '',
      durationSec: sec,
      publishedAt: DateTime(2026),
      level: 5,
      topicIds: [topic(topicName)],
      channel: ChannelRef(id: 'UC$id', title: channel, thumbnailUrl: ''),
    );
    return FeedPage([
      v('vidlong0001', "The rise and fall of history's first empire - Soraya Field Fiorio", 'Marques Brownlee', 'Tech & AI', 754),
      v('vidlong0002', 'Why the universe should not exist, explained in twelve minutes', 'Veritasium', 'Science & Explained', 1234),
      v('vidlong0003', 'How I manage my time as a doctor, YouTuber and entrepreneur', 'Ali Abdaal', 'Daily Life & Vlog', 1945),
    ], null);
  }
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

    test('one column on a phone, two where each card gets 350 px', () {
      expect(feedColumns(390), 1);
      expect(feedColumns(599), 1);
      // Split view on an iPad: 290 px cards cut their titles (QA round 6 iPad L3), and
      // 315-336 px ones still cut titles and channel lines (QA round 7 iPad L1).
      expect(feedColumns(640), 1);
      expect(feedColumns(678), 1);
      expect(feedColumns(720), 1);
      expect(feedColumns(747), 1);
      expect(feedColumns(748), 2, reason: 'two 350 px cards');
      expect(feedColumns(768), 2, reason: 'an iPad in portrait');
      expect(feedColumns(840), 2);
      // Larger text needs wider cards.
      expect(feedColumns(840, scaler: const TextScaler.linear(1.3)), 1);
      expect(feedColumns(958, scaler: const TextScaler.linear(1.3)), 2);
    });

    for (final width in [678.0, 720.0, 748.0, 768.0]) {
      testWidgets('split view at ${width.round()}: long titles and channel lines are not cut (QA round 7 iPad L1)', (tester) async {
        tester.view.physicalSize = Size(width, 1024) * 2;
        tester.view.devicePixelRatio = 2;
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({});
        final local = LocalStore(await SharedPreferences.getInstance());
        final c = ProviderContainer(
          overrides: [
            localStoreProvider.overrideWithValue(local),
            repositoryProvider.overrideWithValue(_LongRepo()),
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
        final firstTitle = find.textContaining('first empire');
        final second = find.textContaining('universe');
        expect(tester.getRect(second).top == tester.getRect(firstTitle).top, width >= 748, reason: 'two columns from 748');
        for (final f in [firstTitle, second, find.textContaining('Marques Brownlee'), find.textContaining('Veritasium')]) {
          if (f.evaluate().isEmpty) await tester.scrollUntilVisible(f, 200, scrollable: find.byType(Scrollable).last);
          final para = tester.renderObject<RenderParagraph>(f);
          expect(para.didExceedMaxLines, isFalse, reason: '${para.text.toPlainText()} is cut at ${width.round()}');
        }
        // The duration is never cut: the topic gives way first.
        await tester.scrollUntilVisible(find.textContaining('Ali Abdaal'), 200, scrollable: find.byType(Scrollable).last);
        await tester.pumpAndSettle();
        final ali = find.textContaining('Ali Abdaal');
        expect(tester.widget<Text>(ali).data, endsWith('32:25'));
        expect(tester.renderObject<RenderParagraph>(ali).didExceedMaxLines, isFalse);
        expect(tester.takeException(), isNull);
      });
    }

    group('cardMeta', () {
      const style = TextStyle(fontSize: 13);
      VideoCard v(int? topicId) => VideoCard(
        id: 'vidmeta0001',
        title: 't',
        thumbnailUrl: '',
        durationSec: 754,
        publishedAt: DateTime(2026),
        level: 5,
        topicIds: [?topicId],
        channel: const ChannelRef(id: 'UCm', title: 'Veritasium', thumbnailUrl: ''),
      );
      test('channel · topic · duration when it fits', () {
        expect(cardMeta(v(3), maxWidth: 1000, style: style), 'Veritasium · Science & Explained · 12:34');
        expect(cardMeta(v(3), maxWidth: double.infinity, style: style), 'Veritasium · Science & Explained · 12:34');
      });
      test('the topic gives way when the line is too long', () {
        expect(cardMeta(v(3), maxWidth: 150, style: style), 'Veritasium · 12:34');
        final full = (TextPainter(text: const TextSpan(text: 'Veritasium · Science & Explained · 12:34', style: style), textDirection: TextDirection.ltr)..layout()).width;
        expect(cardMeta(v(3), maxWidth: full, style: style), contains('Science'));
        expect(cardMeta(v(3), maxWidth: full - 1, style: style), 'Veritasium · 12:34');
        expect(cardMeta(v(3), maxWidth: full * 1.2, style: style, scaler: const TextScaler.linear(1.3)), 'Veritasium · 12:34', reason: 'measured at the text size in use');
      });
      test('no topic: nothing to drop', () {
        expect(cardMeta(v(null), maxWidth: 10, style: style), 'Veritasium · 12:34');
      });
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

    testWidgets('the search field is full size to touch (QA round 7 Android L4: 42 tall)', (tester) async {
      await pumpHome(tester, const Size(390, 844));
      final field = tester.getRect(find.byKey(const ValueKey('home-search')));
      expect(field.height, greaterThanOrEqualTo(minTouch));
      final ink = find.ancestor(of: find.byKey(const ValueKey('home-search')), matching: find.byType(InkWell));
      expectTouchArea(tester, find.text('Search videos, channels or words'), ink);
    }, variant: phones);

    testWidgets('a phone keeps one card per row', (tester) async {
      await pumpHome(tester, const Size(390, 844));
      expect(tester.getRect(find.text('Video 1')).top, greaterThan(tester.getRect(find.text('Video 0')).bottom));
    });
  });
}
