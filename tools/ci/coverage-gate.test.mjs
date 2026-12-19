import { test } from 'node:test';
import assert from 'node:assert/strict';
import { goGaps, lcovGaps, hasCode, changedLines, changedGaps, verdict, otherGaps } from './coverage-gate.mjs';

test('go: a block counts as covered when any package run covered it (-coverpkg)', () => {
  const r = goGaps('mode: set\na/x.go:1.1,2.2 3 1\na/x.go:3.1,4.2 2 0\na/x.go:3.1,4.2 2 1\na/y.go:5.1,6.2 1 0\n');
  assert.equal(r.total, 6);
  assert.equal(r.hit, 5);
  assert.deepEqual(r.gaps, ['a/y.go:5']);
  assert.deepEqual(r.uncovered, [{ file: 'a/y.go', from: 5, to: 6 }]);
});

test('lcov: lines and files', () => {
  const r = lcovGaps('SF:lib/a.dart\nDA:1,1\nDA:2,0\nend_of_record\nSF:lib/b.dart\nDA:3,4\nend_of_record\n');
  assert.equal(r.total, 3);
  assert.equal(r.hit, 2);
  assert.deepEqual(r.gaps, ['lib/a.dart:2']);
  assert.deepEqual([...r.files], ['lib/a.dart', 'lib/b.dart']);
});

test('lcov: a Dart file with no executable lines may be missing from the report', () => {
  assert.equal(hasCode("// stub\nexport 'a_stub.dart' if (dart.library.js_interop) 'a_web.dart';\n"), false);
  assert.equal(hasCode("const basic = <String>{\n  'about', // (x) {\n  'a => b',\n};\n"), false);
  assert.equal(hasCode("const url = 'https://x.y/z'; // a link\nconst n = 2;\n"), false);
  assert.equal(hasCode('int twice(int x) => x * 2;\n'), true);
  assert.equal(hasCode('class A {\n  void run() {\n  }\n}\n'), true);
  assert.equal(hasCode('class A {\n  int get n => 1;\n}\n'), true);
  assert.equal(hasCode('class A {\n  A(int x) : y = x * 2;\n  final int y;\n}\n'), true);
  assert.equal(hasCode('final table = build(3);\n'), true);
});

test('changed lines from a -U0 diff, and the uncovered ones among them', () => {
  const diff = [
    'diff --git a/backend/internal/x/x.go b/backend/internal/x/x.go',
    '--- a/backend/internal/x/x.go',
    '+++ b/backend/internal/x/x.go',
    '@@ -10,0 +11,3 @@ func A() {',
    '@@ -40 +43 @@',
    'diff --git a/app/lib/gone.dart b/app/lib/gone.dart',
    '--- a/app/lib/gone.dart',
    '+++ /dev/null',
    '@@ -1,3 +0,0 @@',
  ].join('\n');
  const ch = changedLines(diff);
  assert.deepEqual([...ch.keys()], ['backend/internal/x/x.go']);
  assert.deepEqual([...ch.get('backend/internal/x/x.go')], [11, 12, 13, 43]);
  const gaps = changedGaps([
    { file: 'github.com/o/r/backend/internal/x/x.go', from: 12, to: 14 }, // overlaps the change
    { file: 'github.com/o/r/backend/internal/x/x.go', from: 20, to: 25 }, // old code
    { file: 'lib/other.dart', from: 1, to: 1 },
  ], ch);
  assert.deepEqual(gaps, ['backend/internal/x/x.go:12: changed by this branch and not covered']);
  const lc = changedGaps([{ file: 'lib/a.dart', from: 5, to: 5 }], new Map([['app/lib/a.dart', new Set([5])]]));
  assert.deepEqual(lc, ['app/lib/a.dart:5: changed by this branch and not covered']);
});

test('verdict: exact 100 % without a floor', () => {
  assert.equal(verdict({ hit: 10, total: 10 }).ok, true);
  assert.equal(verdict({ hit: 9, total: 10 }).ok, false);
  assert.equal(verdict({ hit: 10, total: 10, ignores: 1 }).ok, false);
  assert.equal(verdict({ hit: 10, total: 10, missingFiles: 1 }).ok, false);
});

test('verdict: a floor may not be undercut, and must be raised when coverage rises', () => {
  assert.equal(verdict({ hit: 9655, total: 10000, floor: 96.55 }).ok, true);
  assert.equal(verdict({ hit: 9664, total: 10000, floor: 96.55 }).ok, true); // within 0.1
  assert.match(verdict({ hit: 9654, total: 10000, floor: 96.55 }).errors[0], /fell below/);
  assert.match(verdict({ hit: 9700, total: 10000, floor: 96.55 }).errors[0], /raise the "floor" .* to 97/);
  assert.equal(verdict({ hit: 9655, total: 10000, floor: 96.55, ignores: 3 }).ok, true); // listed, not fatal below 100
});

test('verdict: new code is held to 100 % whatever the floor', () => {
  const v = verdict({ hit: 9700, total: 10000, floor: 97, changedMisses: 2 });
  assert.equal(v.ok, false);
  assert.match(v.errors[0], /2 line\(s\) this branch added or changed have no test/);
});

test('a changed-line miss is not listed twice under another path form', () => {
  const misses = ['app/lib/a.dart:3: changed by this branch and not covered', 'backend/internal/x.go:9: changed by this branch and not covered'];
  assert.deepEqual(otherGaps(['lib/a.dart:3', 'lib/a.dart:4', 'github.com/o/r/backend/internal/x.go:9'], misses), ['lib/a.dart:4']);
});

test('a floor below 100 must be raised to 100 once coverage gets there', () => {
  const v = verdict({ hit: 10, total: 10, floor: 99.95 });
  assert.equal(v.ok, false);
  assert.match(v.errors.join(' '), /set the "floor" .* to 100/);
});
