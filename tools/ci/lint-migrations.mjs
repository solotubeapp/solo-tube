#!/usr/bin/env node
// Database migrations (backend/migrations, goose): checks what broke a merge before
// (2026-12-19: two branches both added 00016_*.sql; goose panicked "duplicate version").
//   - every file is NNNNN_name.sql, versions are unique and run 1, 2, 3... without gaps;
//   - every file has a "-- +goose Up" and a "-- +goose Down" section;
//   - with --base <ref>: a migration that already exists on that ref is never edited or
//     removed (a deployed database has run it; change things in a new migration).
// Usage: node tools/ci/lint-migrations.mjs [dir] [--base origin/main]
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const NAME = /^(\d{5})_[a-z0-9_]+\.sql$/;

/** Problems in a list of { name, text } migration files. */
export function lintFiles(files) {
  const problems = [];
  const seen = new Map();
  for (const f of files) {
    const m = NAME.exec(f.name);
    if (!m) {
      problems.push(`${f.name}: name must be NNNNN_lower_snake.sql`);
      continue;
    }
    const v = Number(m[1]);
    if (seen.has(v)) problems.push(`${f.name}: version ${v} is also used by ${seen.get(v)} (renumber the newer one)`);
    else seen.set(v, f.name);
    if (!/^--\s*\+goose Up\b/m.test(f.text)) problems.push(`${f.name}: no "-- +goose Up" section`);
    if (!/^--\s*\+goose Down\b/m.test(f.text)) problems.push(`${f.name}: no "-- +goose Down" section`);
  }
  const versions = [...seen.keys()].sort((a, b) => a - b);
  versions.forEach((v, i) => {
    if (v !== i + 1) problems.push(`version ${i + 1} is missing (found ${v} next): migrations must run 1, 2, 3... without gaps`);
  });
  return [...new Set(problems)];
}

/** Problems from comparing with the base: { name, text } there vs here. */
export function lintChanges(base, here) {
  const now = new Map(here.map((f) => [f.name, f.text]));
  const problems = [];
  for (const f of base) {
    if (!now.has(f.name)) problems.push(`${f.name}: removed or renamed, but it is already on the base branch (deployed databases ran it)`);
    else if (now.get(f.name) !== f.text) problems.push(`${f.name}: edited, but it is already on the base branch (add a new migration instead)`);
  }
  return problems;
}

function readDir(dir) {
  return fs
    .readdirSync(dir)
    .filter((n) => n.endsWith('.sql'))
    .sort()
    .map((name) => ({ name, text: fs.readFileSync(path.join(dir, name), 'utf8') }));
}

function readBase(ref, dir) {
  const git = (...a) => execFileSync('git', a, { encoding: 'utf8', maxBuffer: 64 << 20 });
  let names;
  try {
    names = git('ls-tree', '--name-only', `${ref}:${dir}`).split('\n').filter((n) => n.endsWith('.sql'));
  } catch {
    return [];
  }
  return names.map((name) => ({ name, text: git('show', `${ref}:${dir}/${name}`) }));
}

/* c8 ignore start -- the command line; the checks above are unit tested */
if (import.meta.url === `file://${process.argv[1]}`) {
  const args = process.argv.slice(2);
  const bi = args.indexOf('--base');
  const base = bi >= 0 ? args.splice(bi, 2)[1] : null;
  const dir = args[0] ?? 'backend/migrations';
  const here = readDir(dir);
  const problems = [...lintFiles(here), ...(base ? lintChanges(readBase(base, dir), here) : [])];
  for (const p of problems) console.log(`::error file=${dir}::${p}`);
  console.log(problems.length ? `${problems.length} migration problem(s)` : `${here.length} migrations OK`);
  process.exit(problems.length ? 1 : 0);
}
/* c8 ignore stop */
