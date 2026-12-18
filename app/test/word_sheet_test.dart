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

import 'support/fake_audio.dart';

class _Repo implements SoloRepository {
  _Repo(this.entry);
  final DictEntry entry;
  final looked = <(String, String)>[];

  @override
  Future<DictEntry> lookup(String word, String lang) async {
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

  Future<void> pumpSheet(WidgetTester t, DictEntry e) async {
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
        child: const MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: WordSheet(word: 'commuting', sentence: 'I hate commuting.', videoId: 'v1', at: 12),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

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
}
