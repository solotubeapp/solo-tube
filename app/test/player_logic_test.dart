import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/features/player/player_session.dart';
import 'package:solo_tube/features/player/subtitle_band.dart';
import 'package:solo_tube/models/level.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/data/static_repository.dart';

List<Cue> cues() => const [
  Cue(index: 1, start: 1.0, end: 3.0, en: 'Hello there.', tr: 'Xin chào.'),
  Cue(index: 2, start: 3.0, end: 6.0, en: 'How are you today?', tr: 'Hôm nay bạn thế nào?'),
  Cue(index: 3, start: 7.0, end: 9.0, en: "I'm fine.", tr: 'Tôi khỏe.'),
];

void main() {
  group('cueIndexAt', () {
    test('before first cue', () => expect(cueIndexAt(cues(), 0.5), -1));
    test('inside cues', () {
      expect(cueIndexAt(cues(), 1.0), 0);
      expect(cueIndexAt(cues(), 2.99), 0);
      expect(cueIndexAt(cues(), 3.0), 1);
      expect(cueIndexAt(cues(), 8.0), 2);
    });
    test('gap keeps previous cue', () => expect(cueIndexAt(cues(), 6.5), 1));
    test('after last', () => expect(cueIndexAt(cues(), 100), 2));
    test('empty', () => expect(cueIndexAt(const [], 5), -1));
  });

  group('SentenceRules', () {
    test('no rules: never acts', () {
      final r = SentenceRules();
      for (var t = 0.0; t < 10; t += 0.1) {
        expect(r.onPosition(cues(), t, playing: true).isNone, isTrue);
      }
    });

    test('loop jumps back to the sentence start at its end', () {
      final r = SentenceRules()..loop = true;
      r.onPosition(cues(), 3.5, playing: true); // inside cue 2
      final a = r.onPosition(cues(), 5.97, playing: true);
      expect(a.seeks, isTrue);
      expect(a.to, 3.0);
    });

    test('loop catches a jump into the next cue', () {
      final r = SentenceRules()..loop = true;
      r.onPosition(cues(), 1.5, playing: true);
      final a = r.onPosition(cues(), 3.2, playing: true);
      expect(a.seeks, isTrue);
      expect(a.to, 1.0);
    });

    test('auto-pause pauses once at the end of each sentence', () {
      final r = SentenceRules()..autoPause = true;
      expect(r.onPosition(cues(), 2.0, playing: true).isNone, isTrue);
      expect(r.onPosition(cues(), 2.95, playing: true).pauses, isTrue);
      // User presses play again: no second pause for the same sentence.
      expect(r.onPosition(cues(), 2.97, playing: true).isNone, isTrue);
      expect(r.onPosition(cues(), 3.5, playing: true).isNone, isTrue);
      expect(r.onPosition(cues(), 5.95, playing: true).pauses, isTrue);
    });

    test('loop and auto-pause together: loop jumps back without pausing', () {
      final r = SentenceRules()
        ..loop = true
        ..autoPause = true;
      r.onPosition(cues(), 3.5, playing: true); // inside cue 2 (3.0-6.0)
      for (final t in [5.90, 5.93, 5.94]) {
        expect(r.onPosition(cues(), t, playing: true).pauses, isFalse, reason: 't=$t');
      }
      final a = r.onPosition(cues(), 5.96, playing: true);
      expect(a.pauses, isFalse);
      expect(a.seeks, isTrue);
      expect(a.to, 3.0);
      // A long cue gap that skips past the end: still a jump back, no pause.
      r.resetAfterSeek();
      r.onPosition(cues(), 3.5, playing: true);
      final b = r.onPosition(cues(), 7.2, playing: true);
      expect(b.pauses, isFalse);
      expect(b.to, 3.0);
    });

    test('auto-pause alone still pauses after loop is turned off', () {
      final r = SentenceRules()
        ..loop = true
        ..autoPause = true;
      r.onPosition(cues(), 1.5, playing: true);
      r.loop = false;
      expect(r.onPosition(cues(), 2.95, playing: true).pauses, isTrue);
    });

    test('paused player is left alone', () {
      final r = SentenceRules()
        ..autoPause = true
        ..loop = true;
      expect(r.onPosition(cues(), 2.99, playing: false).isNone, isTrue);
    });
  });

  group('tokenize', () {
    test('keeps punctuation with the word and finds the word', () {
      final t = tokenize("Well, it's the U.S. economy!");
      expect(t.map((e) => e.text).toList(), ['Well,', "it's", 'the', 'U.S.', 'economy!']);
      expect(t.map((e) => e.word).toList(), ['Well', "it's", 'the', 'U', 'economy']);
    });
    test('pure punctuation has no word', () => expect(tokenize('— hi').first.word, ''));
    test('numbers are not tappable', () {
      expect(tokenize('5 120, 2026').map((t) => t.word), ['', '', '']);
      expect(tokenize('COVID-19 3D').map((t) => t.word), ['COVID-19', '3D']);
    });
  });

  test('normalizeWord matches the server rules', () {
    expect(normalizeWord('Singapore’s'), 'singapore');
    expect(normalizeWord('"Hello,"'), 'hello');
    expect(normalizeWord("isn't"), "isn't");
  });

  group('level', () {
    test('CEFR mapping follows the onboarding table', () {
      expect(cefrOf(1), 'A1');
      expect(cefrOf(4.4), 'A2');
      expect(cefrOf(6.6), 'B2');
      expect(cefrOf(9), 'C1');
      expect(cefrOf(10), 'C2');
    });
    test('fit label', () {
      expect(fitLabel(5.3, 5), 'Just right');
      expect(fitLabel(7.2, 5), 'A bit hard');
      expect(fitLabel(8.5, 5), 'Hard');
      expect(fitLabel(3, 5), 'Easy');
    });
  });
}
