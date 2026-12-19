import { test } from 'node:test';
import assert from 'node:assert/strict';
import { goGaps, lcovGaps } from './coverage-gate.mjs';

test('go: a block counts as covered when any package run covered it (-coverpkg)', () => {
  const r = goGaps('mode: set\na/x.go:1.1,2.2 3 1\na/x.go:3.1,4.2 2 0\na/x.go:3.1,4.2 2 1\na/y.go:5.1,6.2 1 0\n');
  assert.deepEqual(r, { total: 6, hit: 5, gaps: ['a/y.go:5'] });
});

test('lcov: lines and files', () => {
  const r = lcovGaps('SF:lib/a.dart\nDA:1,1\nDA:2,0\nend_of_record\nSF:lib/b.dart\nDA:3,4\nend_of_record\n');
  assert.equal(r.total, 3);
  assert.equal(r.hit, 2);
  assert.deepEqual(r.gaps, ['lib/a.dart:2']);
  assert.deepEqual([...r.files], ['lib/a.dart', 'lib/b.dart']);
});

test('lcov: a Dart file with no executable lines may be missing from the report', async () => {
  const { hasCode } = await import('./coverage-gate.mjs');
  assert.equal(hasCode("// stub\nexport 'a_stub.dart' if (dart.library.js_interop) 'a_web.dart';\n"), false);
  assert.equal(hasCode("const basic = <String>{\n  'about', // (x) {\n  'a => b',\n};\n"), false);
  assert.equal(hasCode('int twice(int x) => x * 2;\n'), true);
  assert.equal(hasCode('class A {\n  void run() {\n  }\n}\n'), true);
  assert.equal(hasCode('class A {\n  int get n => 1;\n}\n'), true);
});
