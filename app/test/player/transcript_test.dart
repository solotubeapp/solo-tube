import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/features/player/transcript.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';

/// A transcript with no player behind it.
class _Session extends ChangeNotifier implements TranscriptSource {
  @override
  List<Cue> cues = const [];
  @override
  int index = -1;
  final replays = <int>[];

  @override
  Future<void> replaySentence(int i) async {
    replays.add(i);
    index = i;
    notifyListeners();
  }
}

List<Cue> _cues(int n) => [
  for (var i = 0; i < n; i++) Cue(index: i + 1, start: i * 4.0, end: i * 4.0 + 3.5, en: 'Line $i says Singapore is tiny.', tr: 'Dòng $i.'),
];

void main() {
  late _Session session;
  late List<(String, String, int)> words;

  Future<void> pumpPanel(WidgetTester t, {Widget Function(Widget panel)? wrap, int lines = 40, PlayerPrefs prefs = const PlayerPrefs(), List<Cue>? cues}) async {
    t.view.physicalSize = const Size(390 * 3, 844 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    session = _Session()
      ..cues = cues ?? _cues(lines)
      ..index = 0;
    words = [];
    final panel = TranscriptPanel(session: session, prefs: prefs, onClose: () {}, onWord: (w, line, cue) => words.add((w, line, cue)));
    await t.pumpWidget(MaterialApp(theme: buildTheme(Brightness.dark), home: Scaffold(body: wrap == null ? panel : wrap(panel))));
    await t.pumpAndSettle();
  }

  testWidgets('a word in a line opens the word sheet for that word and that line', (t) async {
    await pumpPanel(t);
    await t.tapOnText(find.textRange.ofSubstring('Singapore').first);
    await t.pump();
    expect(words, [('Singapore', 'Line 0 says Singapore is tiny.', 0)]);
    expect(session.replays, isEmpty, reason: 'a word tap does not jump');

    await t.tapOnText(find.textRange.ofSubstring('tiny').at(2));
    await t.pump();
    expect(words.last, ('tiny', 'Line 2 says Singapore is tiny.', 2));
  });

  group('which lines show (QA round 5 Android L3: EN and VI off left bare timestamps)', () {
    testWidgets('both on: English and Vietnamese', (t) async {
      await pumpPanel(t, lines: 3);
      expect(find.text('Line 1 says Singapore is tiny.', findRichText: true), findsOneWidget);
      expect(find.text('Dòng 1.'), findsOneWidget);
    });

    testWidgets('English off: Vietnamese only', (t) async {
      await pumpPanel(t, lines: 3, prefs: const PlayerPrefs(showEn: false));
      expect(find.text('Line 1 says Singapore is tiny.', findRichText: true), findsNothing);
      expect(find.text('Dòng 1.'), findsOneWidget);
    });

    testWidgets('Vietnamese off: English only', (t) async {
      await pumpPanel(t, lines: 3, prefs: const PlayerPrefs(showNative: false));
      expect(find.text('Line 1 says Singapore is tiny.', findRichText: true), findsOneWidget);
      expect(find.text('Dòng 1.'), findsNothing);
    });

    testWidgets('both off: the English still reads, and its words can be tapped', (t) async {
      await pumpPanel(t, lines: 3, prefs: const PlayerPrefs(showEn: false, showNative: false));
      expect(find.text('Line 1 says Singapore is tiny.', findRichText: true), findsOneWidget);
      expect(find.text('Dòng 1.'), findsNothing);
      await t.tapOnText(find.textRange.ofSubstring('Singapore').first);
      await t.pump();
      expect(words, [('Singapore', 'Line 0 says Singapore is tiny.', 0)]);
    });

    testWidgets('English off and no Vietnamese for a line: that line shows the English', (t) async {
      await pumpPanel(t, prefs: const PlayerPrefs(showEn: false), cues: [const Cue(index: 1, start: 0, end: 3, en: 'Only English here.', tr: ''), ..._cues(2)]);
      expect(find.text('Only English here.', findRichText: true), findsOneWidget);
      expect(find.text('Line 1 says Singapore is tiny.', findRichText: true), findsNothing);
    });
  });

  testWidgets('130% text on a 360 dp phone: the title stays on one line (round 4 #11)', (t) async {
    t.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpPanel(t);
    t.view.physicalSize = const Size(360 * 3, 640 * 3);
    await t.pumpAndSettle();
    final title = find.text('Transcript');
    // One line high: the title never breaks mid-word ("Transcri / pt").
    expect(t.getSize(title).height, lessThan(15 * 1.3 * 1.6));
    expect(t.takeException(), isNull);
  });

  testWidgets('a tap beside the words still jumps to the line', (t) async {
    await pumpPanel(t);
    await t.tap(find.text('0:08'));
    await t.pump();
    expect(session.replays, [2]);
    expect(words, isEmpty);
  });

  testWidgets('following the playing line scrolls the transcript only, not the page around it', (t) async {
    final outer = ScrollController();
    addTearDown(outer.dispose);
    await pumpPanel(
      t,
      wrap: (panel) => CustomScrollView(
        controller: outer,
        slivers: [
          const SliverToBoxAdapter(child: SizedBox(height: 300, child: Text('title and controls'))),
          SliverFillRemaining(hasScrollBody: true, child: panel),
        ],
      ),
    );
    expect(outer.offset, 0);
    session
      ..index = 30
      ..notifyListeners();
    await t.pumpAndSettle();
    expect(outer.offset, 0, reason: 'the title and controls stay where they are');
    expect(t.getRect(find.text('2:00')).top, greaterThan(300), reason: 'the playing line is brought into view inside the transcript');
    expect(t.getRect(find.text('2:00')).bottom, lessThan(844));
  });

  testWidgets("while the learner scrolls, and for 3 s after, the playing line doesn't pull the list back", (t) async {
    await pumpPanel(t, lines: 200);
    final list = find.byType(ListView);
    ScrollPosition pos() => t.widget<ListView>(list).controller!.position;
    final g = await t.startGesture(t.getCenter(list));
    await g.moveBy(const Offset(0, -300));
    await g.moveBy(const Offset(0, -300));
    await t.pump();
    final reading = pos().pixels;
    expect(reading, greaterThan(0));
    session
      ..index = 150
      ..notifyListeners();
    await t.pump();
    expect(pos().pixels, reading, reason: 'not while the finger is on the list');
    await g.up();
    await t.pumpAndSettle();
    final after = pos().pixels;
    session
      ..index = 151
      ..notifyListeners();
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    expect(pos().pixels, after, reason: 'not right after letting go (it followed again at once)');
    await t.pump(const Duration(seconds: 3));
    session
      ..index = 152
      ..notifyListeners();
    await t.pumpAndSettle();
    expect(pos().pixels, greaterThan(after + 1000), reason: 'following again: line 152 in view');
  });

  group('long transcripts (review #5)', () {
    testWidgets('only the lines near the viewport are built', (t) async {
      await pumpPanel(t, lines: 2000);
      final built = find.textContaining('says Singapore', findRichText: true).evaluate().length;
      expect(built, greaterThan(5));
      expect(built, lessThan(60), reason: 'a 2,000-line transcript must not build every line');
    });

    testWidgets('following a line far down brings it into view, and its words still open the sheet', (t) async {
      await pumpPanel(t, lines: 2000);
      session
        ..index = 1500
        ..notifyListeners();
      await t.pumpAndSettle();
      final line = find.text('1:40:00'); // 1500 * 4 s
      expect(line, findsOneWidget);
      final r = t.getRect(line);
      expect(r.top, greaterThanOrEqualTo(0));
      expect(r.bottom, lessThan(844));
      expect(find.textContaining('Line 0 says', findRichText: true), findsNothing, reason: 'the first lines are no longer built');

      await t.tapOnText(find.textRange.ofSubstring('tiny').at(_visibleIndexOf(t, 'Line 1500 says')));
      await t.pump();
      expect(words.last, ('tiny', 'Line 1500 says Singapore is tiny.', 1500));
    });

    testWidgets('following back to the start from far away works too', (t) async {
      await pumpPanel(t, lines: 2000);
      session
        ..index = 1999
        ..notifyListeners();
      await t.pumpAndSettle();
      expect(find.text('2:13:16'), findsOneWidget);
      session
        ..index = 3
        ..notifyListeners();
      await t.pumpAndSettle();
      expect(find.text('0:12'), findsOneWidget);
      expect(t.getRect(find.text('0:12')).bottom, lessThan(844));
    });
  });
}

/// The position of the rich text starting with [prefix] among the built lines.
int _visibleIndexOf(WidgetTester t, String prefix) {
  final texts = find.textContaining('says Singapore', findRichText: true).evaluate().map((e) => (e.widget as RichText).text.toPlainText()).toList();
  return texts.indexWhere((s) => s.startsWith(prefix));
}
