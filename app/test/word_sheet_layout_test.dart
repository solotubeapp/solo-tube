import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/features/translate/pronouncer.dart';
import 'package:solo_tube/features/translate/word_sheet.dart';
import 'package:solo_tube/models/explain_dictation.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/models/premium.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/widgets/sheet_or_panel.dart';
import 'package:solo_tube/widgets/sheets.dart';

import 'support/fake_audio.dart';
import 'support/harness.dart' show loadFonts;

class _Repo implements SoloRepository {
  @override
  Future<DictEntry> lookup(String word, String lang, {bool audioOnly = false}) async => _country;

  @override
  Future<void> sendEvents(String batchId, List<Map<String, Object?>> events) async {}

  @override
  bool get syncsLearnerState => false;

  @override
  Future<ExplainQuota> explainQuota() async => const ExplainQuota(premium: false, freeLimit: 5, freeUsed: 0);

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);

  @override
  Future<TranslateResult> translate(String word, String lang) async => TranslateResult(await lookup(word, lang));
}

// A long entry: two-line tip, meaning and definition.
final _country = DictEntry.fromJson({
  'lemma': 'country',
  'ipa_us': '/ˈkʌntri/',
  'pos': 'noun',
  'meaning': 'đất nước, quốc gia',
  'definition': 'Một vùng đất có chính phủ riêng, ví dụ Việt Nam hoặc Singapore.',
  'tip': 'Nhấn âm 1: COUN-try; "ou" như "ă" /ʌ/, không phải /aʊ/.',
});

/// Opens the word sheet the way the player and Clips do, on a screen of [size]:
/// a bottom sheet, or with [side] a side panel on that edge.
Future<void> openSheet(WidgetTester t, Size size, {PanelSide? side, bool resumes = true}) async {
  await t.runAsync(loadFonts);
  t.view.physicalSize = size * 3;
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  SharedPreferences.setMockInitialValues({});
  final local = await LocalStore.open();
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        localStoreProvider.overrideWithValue(local),
        repositoryProvider.overrideWithValue(_Repo()),
        pronouncerProvider.overrideWithValue(Pronouncer(clips: FakeClips(), speech: FakeSpeech())),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () {
                  Widget sheet(BuildContext _) => WordSheet(
                    word: 'country',
                    sentence: 'Singapore is a tiny country, with no natural resources.',
                    videoId: 'v1',
                    at: 3,
                    onReplay: () {},
                    resumesVideo: resumes,
                  );
                  if (side == null) {
                    showAppSheet<void>(context: context, builder: sheet);
                  } else {
                    showSheetOrPanel<void>(context: context, builder: sheet, panel: (_) => true, side: side);
                  }
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
}

void main() {
  for (final (name, size) in [
    ('iPhone 390x844', const Size(390, 844)),
    ('iPhone Pro Max 430x932', const Size(430, 932)),
    ('iPhone Safari 393x659', const Size(393, 659)),
    ('iPhone SE 375x667', const Size(375, 667)),
    ('small Android 360x640', const Size(360, 640)),
    ('iPhone SE 1st gen 320x568', const Size(320, 568)),
  ]) {
    testWidgets('$name: the whole entry and both buttons are on screen without scrolling, labels whole', (t) async {
      await openSheet(t, size);
      final save = t.getRect(find.byKey(const ValueKey('save-word-button')));
      final ai = t.getRect(find.byKey(const ValueKey('ai-explain-button')));
      for (final r in [save, ai]) {
        expect(r.top, greaterThanOrEqualTo(0));
        expect(r.bottom, lessThanOrEqualTo(size.height - 12), reason: 'fully on screen, above the bottom edge');
      }
      expect(save.top, ai.top, reason: 'side by side');
      expect(ai.width, greaterThan(save.width), reason: 'AI explain gets the wider half, as designed');

      // No ellipsis on either label ("Save" on a 320 pt phone).
      final saveLabel = size.width < 340 ? 'Save' : 'Save word';
      for (final label in [saveLabel, 'AI explain']) {
        final p = t.renderObject<RenderParagraph>(find.descendant(of: find.text(label), matching: find.byType(RichText)));
        expect(p.didExceedMaxLines, isFalse, reason: '"$label" is not cut');
      }
      // "In this video" with its Replay button sits fully above the pinned buttons:
      // nothing needs scrolling.
      expect(t.getRect(find.textContaining('IN THIS VIDEO')).bottom, lessThan(save.top));
      expect(t.getRect(find.byTooltip('Replay this sentence')).bottom, lessThanOrEqualTo(save.top - 8));
      final details = find.ancestor(of: find.text('TIẾNG VIỆT'), matching: find.byType(Scrollable)).first;
      expect(t.state<ScrollableState>(details).position.maxScrollExtent, 0, reason: 'nothing hidden under the buttons');
      // The player's back button row stays uncovered; on a tall phone the sheet
      // leaves the subtitles visible (at most 62% of the screen).
      final sheet = t.getRect(find.byType(WordSheet));
      expect(sheet.top, greaterThanOrEqualTo(56));
      if (size.height >= 800) expect(sheet.height, lessThanOrEqualTo(size.height * 0.62 + 0.5));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('the details scroll under the pinned buttons', (t) async {
    await openSheet(t, const Size(393, 659));
    final saveTop = t.getRect(find.byKey(const ValueKey('save-word-button'))).top;
    final details = find.ancestor(of: find.text('TIẾNG VIỆT'), matching: find.byType(Scrollable));
    await t.drag(details.first, const Offset(0, -300));
    await t.pumpAndSettle();
    expect(t.getRect(find.byKey(const ValueKey('save-word-button'))).top, saveTop, reason: 'buttons stay put');
    expect(find.textContaining('IN THIS VIDEO'), findsOneWidget);
    expect(t.getRect(find.textContaining('IN THIS VIDEO')).bottom, lessThan(saveTop));
  });

  group('as a side panel (QA round 7 Android L6, iPhone L4)', () {
    for (final (name, size) in [('640x360', const Size(640, 360)), ('844x390', const Size(844, 390)), ('667x375', const Size(667, 375))]) {
      for (final side in PanelSide.values) {
        testWidgets('$name, ${side.name}: the whole height, no drag handle, the buttons at the bottom', (t) async {
          await openSheet(t, size, side: side);
          final panel = t.getRect(find.byKey(const ValueKey('side-panel')));
          final body = t.getRect(find.byKey(const ValueKey('word-sheet-body')));
          expect(body.top, 0);
          expect(body.bottom, size.height, reason: 'nothing shows through under it');
          expect(body.width, panel.width);
          expect(side == PanelSide.right ? panel.right : panel.left, side == PanelSide.right ? size.width : 0);
          // No bottom-sheet handle (a 40x5 bar) in a panel.
          expect(find.byWidgetPredicate((w) => w is Container && w.constraints?.maxWidth == 40 && w.constraints?.maxHeight == 5), findsNothing);
          final actions = t.getRect(find.byKey(const ValueKey('word-actions')));
          expect(actions.bottom, size.height, reason: 'pinned to the bottom');
          // The details go on below the buttons: a hairline over them says so.
          final details = find.ancestor(of: find.text('TIẾNG VIỆT'), matching: find.byType(Scrollable)).first;
          final pos = t.state<ScrollableState>(details).position;
          expect(pos.maxScrollExtent, greaterThan(0));
          final bar = t.widget<Container>(find.byKey(const ValueKey('word-actions')));
          expect((bar.decoration! as BoxDecoration).border, isNotNull);
          expect((bar.decoration! as BoxDecoration).color, isNotNull, reason: 'its own background over the list');
          // Scrolled to the end, nothing is left under the buttons: no hairline.
          pos.jumpTo(pos.maxScrollExtent);
          await t.pumpAndSettle();
          final end = t.widget<Container>(find.byKey(const ValueKey('word-actions')));
          expect((end.decoration! as BoxDecoration).border, isNull);
          expect(t.getRect(find.byTooltip('Replay this sentence')).bottom, lessThanOrEqualTo(t.getRect(find.byKey(const ValueKey('word-actions'))).top));
        });
      }
    }

    testWidgets('a bottom sheet with room for everything has no hairline', (t) async {
      await openSheet(t, const Size(430, 932));
      final bar = t.widget<Container>(find.byKey(const ValueKey('word-actions')));
      expect((bar.decoration! as BoxDecoration).border, isNull);
    });
  });

  testWidgets('the close button says whether the video resumes (QA round 7 iPhone L7)', (t) async {
    await openSheet(t, const Size(390, 844), resumes: false);
    expect(find.byTooltip('Close'), findsOneWidget);
    expect(find.byTooltip('Close and resume video'), findsNothing);
  });
}
