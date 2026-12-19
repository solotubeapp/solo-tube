import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/features/dictation/checker.dart';

/// Marks as a compact string: "=" correct, "~" typo, "x" wrong, "-" missing, "+" extra.
String marks(DictationResult r) => r.tokens
    .map(
      (t) => switch (t.mark) {
        WordMark.correct => '=',
        WordMark.typo => '~',
        WordMark.wrong => 'x',
        WordMark.missing => '-',
        WordMark.extra => '+',
      },
    )
    .join();

void expectAllRight(String expected, String typed) {
  final r = checkDictation(expected, typed);
  expect(r.right, r.total, reason: '"$typed" vs "$expected": ${r.tokens}');
  expect(r.perfect || r.tokens.every((t) => t.mark != WordMark.extra), isTrue, reason: '${r.tokens}');
}

void main() {
  group('exact and case/punctuation', () {
    test('identical', () {
      final r = checkDictation('Trains here leave on time, to the second.', 'Trains here leave on time, to the second.');
      expect(r.right, 8);
      expect(r.total, 8);
      expect(r.perfect, isTrue);
      expect(marks(r), '========');
    });
    test(
      'case, punctuation and spacing ignored',
      () => expectAllRight('Trains here leave on time, to the second.', '  trains HERE leave on time to the second '),
    );
    test('curly apostrophes and quotes', () => expectAllRight('He said “don’t worry.”', "he said \"don't worry\""));
    test('empty answer: everything missing', () {
      final r = checkDictation('I love this city.', '');
      expect(marks(r), '----');
      expect(r.right, 0);
      expect(r.total, 4);
      expect(r.score, 0);
    });
    test('display keeps the sentence punctuation', () {
      final r = checkDictation('Trains here leave on time, to the second.', 'trains here leave on time to the secant');
      expect(r.tokens.map((t) => t.text).join(' '), 'Trains here leave on time, to the second.');
      expect(r.tokens.last.mark, WordMark.wrong);
      expect(r.tokens.last.typed, 'secant');
      expect(r.right, 7);
      expect(r.missedWords, ['second']);
    });
  });

  group('wrong, missing, extra', () {
    test('one wrong word', () {
      final r = checkDictation('I really like coffee.', 'I really hate coffee');
      expect(marks(r), '==x=');
      expect(r.tokens[2].typed, 'hate');
      expect(r.tokens[2].text, 'like');
    });
    test('missing words in the middle', () {
      final r = checkDictation('Trains here leave on time.', 'Trains here time.');
      expect(marks(r), '==--=');
      expect(r.right, 3);
      expect(r.missedWords, ['leave', 'on']);
    });
    test('extra word', () {
      final r = checkDictation('I like coffee.', 'I like the coffee');
      expect(marks(r), '==+=');
      expect(r.tokens[2].typed, 'the');
      expect(r.right, 3);
      expect(r.perfect, isFalse);
    });
    test('word order swap', () {
      final r = checkDictation('It is very good.', 'It very is good');
      expect(r.right, lessThan(r.total));
    });
    test('totally different', () {
      final r = checkDictation('Good morning everyone.', 'banana');
      expect(r.right, 0);
      expect(r.total, 3);
    });
  });

  group('contractions', () {
    for (final (a, b) in [
      ("I don't know.", 'I do not know'),
      ("I don't know.", 'I dont know'),
      ("I do not know.", "I don't know"),
      ("It's raining.", 'It is raining'),
      ("It's been a while.", 'It has been a while'),
      ("It isn't easy.", "It's not easy"),
      ("It isn't easy.", 'It is not easy'),
      ("We can't stop.", 'We cannot stop'),
      ("We can't stop.", 'We can not stop'),
      ("They won't come.", 'They will not come'),
      ("I'm here.", 'I am here'),
      ("I'm here.", 'Im here'),
      ("You're right.", 'You are right'),
      ("We've done it.", 'We have done it'),
      ("She'll be fine.", 'She will be fine'),
      ("I'd rather stay.", 'I would rather stay'),
      ("Let's go.", 'Let us go'),
      ("That's great.", 'That is great'),
      ("We're gonna win.", 'We are going to win'),
      ("John's car is red.", 'Johns car is red'),
      ("My parents' house.", 'My parents house'),
    ]) {
      test('"$a" = "$b"', () => expectAllRight(a, b));
    }
    test("its vs it's is a real mistake", () {
      final r = checkDictation("It's cold.", 'Its cold');
      expect(r.right, lessThan(r.total));
    });
    test('half a contraction wrong marks the word wrong', () {
      final r = checkDictation("I don't know.", 'I did not know');
      expect(marks(r), '=x=');
      expect(r.tokens[1].typed, 'did not');
    });
  });

  group('numbers', () {
    for (final (a, b) in [
      ('I have 25 cats.', 'I have twenty five cats'),
      ('I have 25 cats.', 'I have twenty-five cats'),
      ('I have twenty-five cats.', 'I have 25 cats'),
      ('It costs 1,000 dollars.', 'It costs 1000 dollars'),
      ('It costs one thousand dollars.', 'It costs 1000 dollars'),
      ('It costs \$5.', 'It costs five dollars'),
      ('About 105 people.', 'About one hundred and five people'),
      ('About a hundred people.', 'About 100 people'),
      ('In the 21st century.', 'In the twenty first century'),
      ('My first job.', 'My 1st job'),
      ('Fifty percent of us.', '50% of us'),
      ('Three hundred thousand views.', '300000 views'),
    ]) {
      test('"$a" = "$b"', () => expectAllRight(a, b));
    }
    test('wrong number is wrong', () {
      final r = checkDictation('I have 25 cats.', 'I have 35 cats');
      expect(marks(r), '==x=');
    });
    test('number typos are not forgiven', () {
      expect(checkDictation('It was 1995.', 'It was 1996').right, 2);
    });
    test('"second" as time is never confused with spelling typos', () {
      final r = checkDictation('Wait a second.', 'Wait a secant');
      expect(r.tokens.last.mark, WordMark.wrong);
    });
  });

  group('typos', () {
    test('one letter off in a long word counts', () {
      final r = checkDictation('The weather is beautiful today.', 'The wheather is beautifull today');
      expect(r.right, r.total);
      expect(r.tokens[1].mark, WordMark.typo);
      expect(r.tokens[1].text, 'weather');
      expect(r.tokens[3].mark, WordMark.typo);
    });
    test('swapped neighbours count', () => expect(checkDictation('Probably not.', 'Porbably not').right, 2));
    test('short words must be exact', () {
      final r = checkDictation('I saw the cat.', 'I saw teh cat');
      expect(marks(r), '==x=');
      expect(checkDictation('He has a dog.', 'He has a dig').right, 3);
    });
    test('two edits in a long word are wrong', () {
      expect(checkDictation('Beautiful.', 'Bootiful').right, 0);
    });
  });

  group('hyphens, variants, fillers', () {
    test('hyphenated = spaced', () => expectAllRight('A well-known place.', 'A well known place'));
    test('spaced = hyphenated', () => expectAllRight('It is well known.', 'It is well-known'));
    test('British and American spelling', () => expectAllRight('My favourite colour.', 'My favorite color'));
    test('ok / okay', () => expectAllRight('Okay, let me see.', 'ok let me see'));
    test('fillers are optional', () {
      final r = checkDictation('So, um, I think so.', 'So I think so');
      expect(r.right, r.total);
      expect(r.total, 4);
      expect(r.tokens.map((t) => t.text), isNot(contains('um,')));
    });
    test('typed filler is fine too', () => expectAllRight('So, um, I think so.', 'So um I think so'));
    test('ampersand', () => expectAllRight('Rock & roll.', 'Rock and roll'));
  });

  group('hint and word count', () {
    test('hint keeps first letters and punctuation', () {
      expect(dictationHint("Trains here don't stop."), "T_____ h___ d__'_ s___.");
    });
    test('word count', () {
      expect(wordCount("I don't know, really."), 4);
      expect(wordCount('  '), 0);
    });
  });

  group('other apostrophes', () {
    test("a word with an apostrophe that is no contraction matches without it", () {
      expectAllRight("It is five o'clock.", 'it is five oclock');
      expectAllRight("Yes ma'am.", "yes ma'am");
    });
  });
}
