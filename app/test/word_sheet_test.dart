import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/features/translate/pronouncer.dart';
import 'package:solo_tube/features/translate/word_sheet.dart';
import 'package:solo_tube/models/explain_dictation.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/models/premium.dart';

import 'support/fake_audio.dart';
import 'support/small_targets.dart';
import 'support/touch_area.dart';

class _Repo implements SoloRepository {
  _Repo(this.entry);
  final DictEntry entry;
  final looked = <(String, String)>[];

  @override
  Future<DictEntry> lookup(String word, String lang, {bool audioOnly = false}) async {
    looked.add((word, lang));
    return entry;
  }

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

const _audio = 'https://cdn.example.com/audio/v1/commute';

final _commute = DictEntry.fromJson({
  'lemma': 'commute',
  'ipa_us': '/kəˈmjuːt/',
  'ipa_uk': '/kəˈmjuːt/ (UK)',
  'pos': 'verb',
  'meaning': 'đi lại hằng ngày',
  'definition': 'Đi làm hoặc đi học đều đặn.',
  'tip': 'Nhấn âm 2: com-MUTE; "u" đọc /juː/.',
  'audio_us': '$_audio/us.mp3',
  'audio_uk': '$_audio/uk.mp3',
});

void main() {
  late FakeClips clips;
  late FakeSpeech speech;
  late Pronouncer pronouncer;

  Future<void> pumpSheet(WidgetTester t, DictEntry e, {String word = 'commuting', String sentence = 'I hate commuting.', int? wordIndex}) async {
    SharedPreferences.setMockInitialValues({});
    final local = await LocalStore.open();
    clips = FakeClips();
    speech = FakeSpeech();
    pronouncer = Pronouncer(clips: clips, speech: speech);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWithValue(local),
          repositoryProvider.overrideWithValue(_Repo(e)),
          pronouncerProvider.overrideWithValue(pronouncer),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: WordSheet(word: word, sentence: sentence, wordIndex: wordIndex, videoId: 'v1', at: 12),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('every control has a full-size touch target, Share and Close too (QA round 5)', (t) async {
    final semantics = t.ensureSemantics();
    await pumpSheet(t, _commute);
    expect(smallTargets(t), isEmpty);
    semantics.dispose();
  }, variant: phones);

  testWidgets('pronunciation row: tip with bold stress, preloads US, plays per voice', (t) async {
    await pumpSheet(t, _commute);

    expect(find.text('commute'), findsOneWidget);
    expect(find.text('/kəˈmjuːt/ · verb'), findsOneWidget);

    final tip = t.widget<RichText>(find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == _commute.tip));
    final bold = <String>[];
    tip.text.visitChildren((s) {
      if (s is TextSpan && s.style?.fontWeight == FontWeight.w700) bold.add(s.text!);
      return true;
    });
    expect(bold, ['MUTE']);
    expect(find.byIcon(Icons.lightbulb_outline_rounded), findsOneWidget);
    expect(t.getSize(find.byIcon(Icons.lightbulb_outline_rounded)).width, 14);

    expect(clips.log, ['preload $_audio/us.mp3']);
    for (final label in ['US', 'UK', 'Slow']) {
      expect(t.getSize(find.ancestor(of: find.text(label), matching: find.byType(Container)).first).height, 36);
    }

    await t.tap(find.text('UK'));
    await t.pumpAndSettle();
    await t.tap(find.text('Slow'));
    await t.pumpAndSettle();
    expect(
      [
        for (final l in clips.log)
          if (l.startsWith('play ')) l.substring(5),
      ],
      ['$_audio/uk.mp3', '$_audio/uk-slow.mp3'],
    );
    expect(find.text('/kəˈmjuːt/ (UK) · verb'), findsOneWidget, reason: 'slow keeps the UK accent and its IPA');
    expect(speech.spoken, isEmpty);

    clips.log.clear();
    await t.pumpWidget(const SizedBox());
    expect(clips.log, contains('stop'), reason: 'closing the sheet stops the word');
  });

  testWidgets('US / UK / Slow: 36 px to look at, a full touch area, same spacing (QA round 4 #21)', (t) async {
    await pumpSheet(t, _commute);
    final meaning = t.getRect(find.text('TIẾNG VIỆT')).top;
    for (final label in ['US', 'UK', 'Slow']) {
      final drawn = find.ancestor(of: find.text(label), matching: find.byType(Container)).first;
      expect(t.getSize(drawn).height, 36);
      expectTouchArea(t, drawn, find.bySemanticsLabel('Play $label pronunciation'), reason: label);
      // 14 px down to the meaning card, then its 14 px padding, as before.
      expect(meaning - t.getRect(drawn).bottom, 28, reason: label);
    }
    clips.log.clear();
    await t.tapAt(t.getRect(find.ancestor(of: find.text('UK'), matching: find.byType(Container)).first).bottomCenter + Offset(0, minTouch / 2 - 20));
    await t.pumpAndSettle();
    expect(clips.log.where((l) => l.startsWith('play ')), ['play $_audio/uk.mp3'], reason: 'a touch just under the chip plays it');
  }, variant: phones);

  testWidgets('word without recordings falls back to the device voice', (t) async {
    await pumpSheet(t, DictEntry.fromJson({'lemma': 'commute', 'ipa_us': '/kəˈmjuːt/', 'pos': 'verb', 'meaning': 'đi lại'}));
    expect(clips.log, isEmpty);
    expect(find.byIcon(Icons.lightbulb_outline_rounded), findsNothing);
    await t.tap(find.text('US'));
    await t.pumpAndSettle();
    expect(speech.spoken, ['commute us us']);
  });

  test('splitStress marks capitalised syllables only', () {
    expect(splitStress('Nhấn âm 2: com-MUTE.'), [('Nhấn âm 2: com-', false), ('MUTE', true), ('.', false)]);
    expect(splitStress('A-li và Mỹ'), [('A', true), ('-li và Mỹ', false)]);
    expect(splitStress('không nhấn'), [('không nhấn', false)]);
  });

  group('"In this video" highlights the tapped word', () {
    String? hl(String sentence, String word, [int? index]) {
      final r = tappedWordRange(sentence, word, index);
      return r == null ? null : '${sentence.substring(0, r.start)}[${r.textInside(sentence)}]${sentence.substring(r.end)}';
    }

    test('whole words only, never inside another word', () {
      expect(hl('Singapore is a tiny country.', 'a'), 'Singapore is [a] tiny country.');
      expect(hl('Singapore is a tiny country.', 'A', 2), 'Singapore is [a] tiny country.');
      expect(hl('In Asia, an island.', 'a'), isNull);
      expect(hl('"Island", she said.', 'island'), '"[Island]", she said.');
      expect(hl("It's a dog's life", "dog's", 2), "It's a [dog's] life");
    });

    test('the tapped occurrence when a word repeats', () {
      const s = 'a cat and a dog, a bird';
      expect(hl(s, 'a', 0), '[a] cat and a dog, a bird');
      expect(hl(s, 'a', 3), 'a cat and [a] dog, a bird');
      expect(hl(s, 'a', 5), 'a cat and a dog, [a] bird');
      // An index that doesn't point at the word (stale or from another line): first match.
      expect(hl(s, 'a', 1), '[a] cat and a dog, a bird');
      expect(hl(s, 'a', 99), '[a] cat and a dog, a bird');
    });

    testWidgets('in the sheet', (t) async {
      await pumpSheet(t, _commute, word: 'a', sentence: 'Singapore is a tiny country, a city.', wordIndex: 5);
      final line = t.widget<RichText>(find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == 'Singapore is a tiny country, a city.'));
      final parts = <String>[];
      line.text.visitChildren((s) {
        if (s is TextSpan && s.text != null) parts.add(s.style?.fontWeight == FontWeight.w700 ? '[${s.text}]' : s.text!);
        return true;
      });
      expect(parts.join(), 'Singapore is a tiny country, [a] city.');
    });
  });
}
