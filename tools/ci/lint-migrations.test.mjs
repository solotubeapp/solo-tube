import assert from 'node:assert/strict';
import test from 'node:test';
import { lintChanges, lintFiles } from './lint-migrations.mjs';

const ok = (name) => ({ name, text: '-- +goose Up\nSELECT 1;\n-- +goose Down\nSELECT 1;\n' });

test('a clean run 1..n passes', () => {
  assert.deepEqual(lintFiles([ok('00001_init.sql'), ok('00002_more.sql')]), []);
});

test('two files with one version fail (the 2026-12-19 merge)', () => {
  const p = lintFiles([ok('00001_init.sql'), ok('00002_a.sql'), ok('00002_b.sql')]);
  assert.match(p.join('\n'), /00002_b\.sql: version 2 is also used by 00002_a\.sql/);
});

test('gaps, bad names and missing sections fail', () => {
  const p = lintFiles([ok('00001_init.sql'), ok('00003_skip.sql'), ok('4_bad.sql'), { name: '00002_x.sql', text: 'SELECT 1;' }]).join('\n');
  assert.match(p, /4_bad\.sql: name must be/);
  assert.match(p, /00002_x\.sql: no "-- \+goose Up"/);
  assert.match(p, /00002_x\.sql: no "-- \+goose Down"/);
  assert.doesNotMatch(p, /missing/);
  assert.match(lintFiles([ok('00001_a.sql'), ok('00003_c.sql')]).join('\n'), /version 2 is missing/);
});

test('migrations already on the base branch are never edited or removed', () => {
  const base = [ok('00001_init.sql'), ok('00002_more.sql')];
  assert.deepEqual(lintChanges(base, [...base, ok('00003_new.sql')]), []);
  const edited = { name: '00002_more.sql', text: 'changed' };
  assert.match(lintChanges(base, [ok('00001_init.sql'), edited]).join('\n'), /00002_more\.sql: edited/);
  assert.match(lintChanges(base, [ok('00001_init.sql')]).join('\n'), /00002_more\.sql: removed or renamed/);
});
