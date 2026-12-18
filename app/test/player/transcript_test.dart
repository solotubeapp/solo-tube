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

  Future<void> pumpPanel(WidgetTester t, {Widget Function(Widget panel)? wrap}) async {
    t.view.physicalSize = const Size(390 * 3, 844 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    session = _Session()
      ..cues = _cues(40)
      ..index = 0;
    words = [];
    final panel = TranscriptPanel(session: session, prefs: const PlayerPrefs(), onClose: () {}, onWord: (w, line, cue) => words.add((w, line, cue)));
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
}
