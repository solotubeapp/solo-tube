// @vitest-environment node
import { checkDictation, damerau1, dictationHint, isRight, wordCount, type DictationResult } from './checker';

/** Marks as a compact string: "=" correct, "~" typo, "x" wrong, "-" missing, "+" extra. */
const SYM = { correct: '=', typo: '~', wrong: 'x', missing: '-', extra: '+' } as const;
const marks = (r: DictationResult) => r.tokens.map((t) => SYM[t.mark]).join('');

function expectAllRight(expected: string, typed: string) {
  const r = checkDictation(expected, typed);
  expect(r.right, `"${typed}" vs "${expected}": ${JSON.stringify(r.tokens)}`).toBe(r.total);
  expect(r.tokens.every((t) => t.mark !== 'extra')).toBe(true);
}

describe('exact and case/punctuation', () => {
  it('identical', () => {
    const r = checkDictation('Trains here leave on time, to the second.', 'Trains here leave on time, to the second.');
    expect([r.right, r.total, r.perfect, marks(r)]).toEqual([8, 8, true, '========']);
    expect(r.tokens.every(isRight)).toBe(true);
  });
  it('case, punctuation and spacing ignored', () => expectAllRight('Trains here leave on time, to the second.', '  trains HERE leave on time to the second '));
  it('curly apostrophes and quotes', () => expectAllRight('He said “don’t worry.”', 'he said "don\'t worry"'));
  it('empty answer: everything missing', () => {
    const r = checkDictation('I love this city.', '');
    expect([marks(r), r.right, r.total, r.score]).toEqual(['----', 0, 4, 0]);
    expect(isRight(r.tokens[0]!)).toBe(false);
  });
  it('empty sentence scores 1', () => {
    expect(checkDictation('', '').score).toBe(1);
    expect(checkDictation('...', 'hello').tokens).toEqual([{ mark: 'extra', text: '', typed: 'hello' }]);
  });
  it('display keeps the sentence punctuation', () => {
    const r = checkDictation('Trains here leave on time, to the second.', 'trains here leave on time to the secant');
    expect(r.tokens.map((t) => t.text).join(' ')).toBe('Trains here leave on time, to the second.');
    expect(r.tokens.at(-1)).toMatchObject({ mark: 'wrong', typed: 'secant' });
    expect(r.right).toBe(7);
    expect(r.missedWords).toEqual(['second']);
  });
});

describe('wrong, missing, extra', () => {
  it('one wrong word', () => {
    const r = checkDictation('I really like coffee.', 'I really hate coffee');
    expect(marks(r)).toBe('==x=');
    expect(r.tokens[2]).toMatchObject({ typed: 'hate', text: 'like' });
  });
  it('missing words in the middle', () => {
    const r = checkDictation('Trains here leave on time.', 'Trains here time.');
    expect(marks(r)).toBe('==--=');
    expect(r.right).toBe(3);
    expect(r.missedWords).toEqual(['leave', 'on']);
  });
  it('extra word', () => {
    const r = checkDictation('I like coffee.', 'I like the coffee');
    expect(marks(r)).toBe('==+=');
    expect(r.tokens[2]!.typed).toBe('the');
    expect([r.right, r.perfect]).toEqual([3, false]);
  });
  it('word order swap', () => {
    const r = checkDictation('It is very good.', 'It very is good');
    expect(r.right).toBeLessThan(r.total);
  });
  it('totally different', () => {
    const r = checkDictation('Good morning everyone.', 'banana');
    expect([r.right, r.total]).toEqual([0, 3]);
  });
});

describe('contractions', () => {
  it.each([
    ["I don't know.", 'I do not know'],
    ["I don't know.", 'I dont know'],
    ['I do not know.', "I don't know"],
    ["It's raining.", 'It is raining'],
    ["It's been a while.", 'It has been a while'],
    ["It isn't easy.", "It's not easy"],
    ["It isn't easy.", 'It is not easy'],
    ["We can't stop.", 'We cannot stop'],
    ["We can't stop.", 'We can not stop'],
    ["They won't come.", 'They will not come'],
    ["I'm here.", 'I am here'],
    ["I'm here.", 'Im here'],
    ["You're right.", 'You are right'],
    ["We've done it.", 'We have done it'],
    ["She'll be fine.", 'She will be fine'],
    ["I'd rather stay.", 'I would rather stay'],
    ["Let's go.", 'Let us go'],
    ["That's great.", 'That is great'],
    ["We're gonna win.", 'We are going to win'],
    ["John's car is red.", 'Johns car is red'],
    ["My parents' house.", 'My parents house'],
    ["Ain't it fun?", 'am not it fun'],
    ["We shouldn't go.", 'We should not go'],
    ["O'clock.", 'oclock'],
  ])('"%s" = "%s"', expectAllRight);
  it("its vs it's is a real mistake", () => {
    const r = checkDictation("It's cold.", 'Its cold');
    expect(r.right).toBeLessThan(r.total);
  });
  it('half a contraction wrong marks the word wrong', () => {
    const r = checkDictation("I don't know.", 'I did not know');
    expect(marks(r)).toBe('=x=');
    expect(r.tokens[1]!.typed).toBe('did not');
  });
  it('a word typed inside a contraction belongs to it', () => {
    const r = checkDictation("I don't know.", 'I do really not know');
    expect(marks(r)).toBe('=x=');
    expect(r.tokens[1]!.typed).toBe('do really not');
  });
  it('words typed after the last word are extra', () => {
    expect(marks(checkDictation("I don't know.", 'I do x y not know now'))).toBe('=x=+');
  });
  it('a filler glued to a word is still optional', () => expectAllRight('Um-yes, sure.', 'yes sure'));
  it('a contraction with an unknown ending stays one word', () => {
    expectAllRight("Y'all come.", 'yall come');
  });
});

describe('numbers', () => {
  it.each([
    ['I have 25 cats.', 'I have twenty five cats'],
    ['I have 25 cats.', 'I have twenty-five cats'],
    ['I have twenty-five cats.', 'I have 25 cats'],
    ['It costs 1,000 dollars.', 'It costs 1000 dollars'],
    ['It costs one thousand dollars.', 'It costs 1000 dollars'],
    ['It costs $5.', 'It costs five dollars'],
    ['About 105 people.', 'About one hundred and five people'],
    ['About a hundred people.', 'About 100 people'],
    ['In the 21st century.', 'In the twenty first century'],
    ['My first job.', 'My 1st job'],
    ['Fifty percent of us.', '50% of us'],
    ['Three hundred thousand views.', '300000 views'],
    ['Two million and ten.', '2000010'],
  ])('"%s" = "%s"', expectAllRight);
  it('wrong number is wrong', () => expect(marks(checkDictation('I have 25 cats.', 'I have 35 cats'))).toBe('==x='));
  it('number typos are not forgiven', () => expect(checkDictation('It was 1995.', 'It was 1996').right).toBe(2));
  it('"second" as time is never confused with spelling typos', () => {
    expect(checkDictation('Wait a second.', 'Wait a secant').tokens.at(-1)!.mark).toBe('wrong');
  });
  it('a typed digit is no typo of a word', () => expect(checkDictation('Hello there.', 'Hell0 there').right).toBe(1));
  it('"and", "a" and scale words alone are words', () => {
    expectAllRight('Hundred and one.', 'hundred and one');
    expectAllRight('Rock and a roll.', 'rock and a roll');
    expectAllRight('Five and dime.', 'five and dime');
  });
});

describe('typos', () => {
  it('one letter off in a long word counts', () => {
    const r = checkDictation('The weather is beautiful today.', 'The wheather is beautifull today');
    expect(r.right).toBe(r.total);
    expect(r.tokens[1]).toMatchObject({ mark: 'typo', text: 'weather', typed: 'wheather' });
    expect(r.tokens[3]!.mark).toBe('typo');
  });
  it('swapped neighbours count', () => expect(checkDictation('Probably not.', 'Porbably not').right).toBe(2));
  it('short words must be exact', () => {
    expect(marks(checkDictation('I saw the cat.', 'I saw teh cat'))).toBe('==x=');
    expect(checkDictation('He has a dog.', 'He has a dig').right).toBe(3);
  });
  it('two edits in a long word are wrong', () => expect(checkDictation('Beautiful.', 'Bootiful').right).toBe(0));
  it('one-edit distance', () => {
    expect(damerau1('abc', 'abc')).toBe(true);
    expect(damerau1('abcde', 'abxde')).toBe(true);
    expect(damerau1('abcde', 'abdce')).toBe(true);
    expect(damerau1('abcde', 'abcd')).toBe(true);
    expect(damerau1('abcd', 'abcde')).toBe(true);
    expect(damerau1('abcde', 'abc')).toBe(false);
    expect(damerau1('abcde', 'axcdy')).toBe(false);
    expect(damerau1('abcde', 'abced')).toBe(true);
    expect(damerau1('abcde', 'abcdx')).toBe(true);
    expect(damerau1('abcd', 'dcba')).toBe(false);
  });
});

describe('hyphens, variants, fillers', () => {
  it('hyphenated = spaced', () => expectAllRight('A well-known place.', 'A well known place'));
  it('spaced = hyphenated', () => expectAllRight('It is well known.', 'It is well-known'));
  it('British and American spelling', () => expectAllRight('My favourite colour.', 'My favorite color'));
  it('ok / okay', () => expectAllRight('Okay, let me see.', 'ok let me see'));
  it('fillers are optional', () => {
    const r = checkDictation('So, um, I think so.', 'So I think so');
    expect([r.right, r.total]).toEqual([4, 4]);
    expect(r.tokens.map((t) => t.text)).not.toContain('um,');
  });
  it('typed filler is fine too', () => expectAllRight('So, um, I think so.', 'So um I think so'));
  it('ampersand', () => expectAllRight('Rock & roll.', 'Rock and roll'));
  it('a lone dash is no word', () => expectAllRight('Wait — what?', 'wait what'));
  it('"is" after a pronoun may be written "\'s", "would" as "\'d"', () => {
    expectAllRight('There is a way.', "There's a way");
    expectAllRight('He had gone.', "He'd gone");
  });
});

describe('hint and word count', () => {
  it('hint keeps first letters and punctuation', () => expect(dictationHint("Trains here don't stop.")).toBe("T_____ h___ d__'_ s___."));
  it('hint of empty text', () => expect(dictationHint('  ')).toBe(''));
  it('word count', () => {
    expect(wordCount("I don't know, really.")).toBe(4);
    expect(wordCount('  ')).toBe(0);
  });
});
