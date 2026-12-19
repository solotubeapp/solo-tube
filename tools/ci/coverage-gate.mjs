#!/usr/bin/env node
// Unit-test coverage gate (Quoc, 2026-12-19: 100 % coverage, always; no ignore
// comments to dodge it: device-only code goes behind thin interfaces that tests fake).
//
//   node tools/ci/coverage-gate.mjs go <coverprofile> [options]
//        Go: every statement covered (blocks merged across packages, for -coverpkg).
//   node tools/ci/coverage-gate.mjs lcov <lcov.info> --root lib [--skip <regex>] [options]
//        Flutter: every line covered; every .dart file with code under --root is in the
//        report (an untested file would otherwise just be missing); no
//        "coverage:ignore" comments (they hide lines from the report).
// Options:
//   --floor <key>      a part still on its way to 100 % (coverage-floor.json): the total
//                      may not drop below the floor, and may not rise above it by more
//                      than 0.1 without the floor being raised (a ratchet). Without
//                      --floor: exactly 100 %.
//   --changed-since <git ref>
//                      every line this branch added or changed must be covered, whatever
//                      the floor: new code is held to 100 % from day one.
// Prints what is not covered (file:line). Also writes the result to $GITHUB_STEP_SUMMARY.
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';

/** Go coverprofile: "file:l0.c0,l1.c1 numStmts count" (blocks repeat across packages with -coverpkg). */
export function goGaps(text) {
  const blocks = new Map();
  for (const line of text.split('\n')) {
    const m = /^(.+):(\d+)\.\d+,(\d+)\.\d+ (\d+) (\d+)$/.exec(line.trim());
    if (!m) continue;
    const key = line.trim().replace(/ \d+$/, '');
    const b = blocks.get(key) || { file: m[1], from: Number(m[2]), to: Number(m[3]), stmts: Number(m[4]), covered: false };
    if (Number(m[5]) > 0) b.covered = true;
    blocks.set(key, b);
  }
  let total = 0, hit = 0;
  const gaps = [], uncovered = [];
  for (const b of blocks.values()) {
    total += b.stmts;
    if (b.covered) hit += b.stmts;
    else { gaps.push(`${b.file}:${b.from}`); uncovered.push({ file: b.file, from: b.from, to: b.to }); }
  }
  return { total, hit, gaps, uncovered };
}

/** lcov: SF / DA:<line>,<hits> records. */
export function lcovGaps(text) {
  let total = 0, hit = 0, cur = null;
  const gaps = [], files = new Set(), uncovered = [];
  for (const line of text.split('\n')) {
    if (line.startsWith('SF:')) { cur = path.normalize(line.slice(3).trim()); files.add(cur); }
    else if (line.startsWith('DA:')) {
      const [ln, n] = line.slice(3).split(',').map(Number);
      total++;
      if (n > 0) hit++;
      else { gaps.push(`${cur}:${ln}`); uncovered.push({ file: cur, from: ln, to: ln }); }
    }
  }
  return { total, hit, gaps, files, uncovered };
}

/**
 * Dart leaves files without executable lines out of lcov (only exports, or const data).
 * A missing file only counts when it has code: a function or method body, a getter, a
 * constructor initializer list, or a top-level variable set from a call.
 */
export function hasCode(src) {
  const bare = src
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/r?'''[\s\S]*?'''|r?"""[\s\S]*?"""/g, "''")
    .replace(/r?'(?:\\.|[^'\\\n])*'|r?"(?:\\.|[^"\\\n])*"/g, "''")
    .replace(/\/\/.*$/gm, '');
  return /\)\s*(async\s*\*?|sync\s*\*)?\s*(\{|=>)|\bget\s+\w+\s*(\{|=>)|\)\s*:\s*\w|^\s*(final|var|late)\b[^;=]*=[^;]*\(/m.test(bare);
}

/** "coverage:ignore" comments in the Dart files under `root` (file:line). */
export function ignoreComments(root, skip) {
  const out = [];
  for (const f of listDart(root)) {
    if (skip && skip.test(f)) continue;
    fs.readFileSync(f, 'utf8').split('\n').forEach((l, i) => { if (/coverage:ignore/.test(l)) out.push(`${f}:${i + 1}: coverage:ignore comment`); });
  }
  return out;
}

/** Lines added or changed since `ref` (git diff -U0), by repository-relative path. */
export function changedLines(diff) {
  const out = new Map();
  let file = null;
  for (const line of diff.split('\n')) {
    if (line.startsWith('+++ ')) { file = line.startsWith('+++ b/') ? line.slice(6) : null; continue; }
    const m = /^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@/.exec(line);
    if (!m || !file) continue;
    const from = Number(m[1]), n = m[2] === undefined ? 1 : Number(m[2]);
    if (!out.has(file)) out.set(file, new Set());
    for (let l = from; l < from + n; l++) out.get(file).add(l);
  }
  return out;
}

/** The changed lines that are not covered: report paths matched to repo paths by suffix. */
export function changedGaps(uncovered, changed) {
  const out = [];
  const repoPathOf = (file) => {
    const f = file.replace(/\\/g, '/');
    for (const p of changed.keys()) if (p === f || p.endsWith(`/${f}`) || f.endsWith(`/${p}`)) return p;
    return null;
  };
  for (const u of uncovered) {
    const p = repoPathOf(u.file);
    if (!p) continue;
    const lines = changed.get(p);
    for (let l = u.from; l <= u.to; l++) if (lines.has(l)) { out.push(`${p}:${l}: changed by this branch and not covered`); break; }
  }
  return out;
}

/** The gaps not already listed as changed-line misses (the same line under another path form). */
export function otherGaps(gaps, changedMisses) {
  const keys = changedMisses.map((m) => m.split(': ')[0]);
  return gaps.filter((g) => !keys.some((k) => k === g || k.endsWith(`/${g}`) || g.endsWith(`/${k}`)));
}

function listDart(dir) {
  const out = [];
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) out.push(...listDart(p));
    else if (e.name.endsWith('.dart')) out.push(path.normalize(p));
  }
  return out;
}

/** The verdict, from the measured numbers. Pure, for the tests. */
export function verdict({ hit, total, missingFiles = 0, ignores = 0, changedMisses = 0, floor = 100 }) {
  const pct = total ? (100 * hit) / total : 100;
  const pct2 = Math.floor(pct * 100) / 100;
  const full = hit === total && !missingFiles && !ignores;
  const errors = [];
  if (changedMisses) errors.push(`${changedMisses} line(s) this branch added or changed have no test: new code must be covered 100 %`);
  if (missingFiles) errors.push(`${missingFiles} file(s) with code are not loaded by any test`);
  if (floor >= 100) {
    if (!full) errors.push(ignores ? 'coverage must be 100 %, with no coverage:ignore comments' : 'unit test coverage must be 100 %');
  } else {
    if (pct2 < floor) errors.push(`coverage ${pct2} % fell below its floor of ${floor} %: it may only go up`);
    else if (full) errors.push(`coverage is 100 %: set the "floor" in tools/ci/coverage-floor.json to 100 in this change, so it stays there`);
    else if (pct2 > floor + 0.1) errors.push(`coverage rose to ${pct2} %: raise the "floor" in tools/ci/coverage-floor.json to ${pct2} in this change, so it can't slip back`);
  }
  return { pct, full, ok: !errors.length, errors };
}

function main() {
  const [kind, file, ...rest] = process.argv.slice(2);
  const opt = (name) => { const i = rest.indexOf(name); return i >= 0 ? rest[i + 1] : undefined; };
  if (!['go', 'lcov'].includes(kind) || !file) {
    console.error('usage: coverage-gate.mjs go|lcov <file> [--root dir] [--skip regex] [--floor key] [--changed-since ref]');
    process.exit(2);
  }
  const r = kind === 'go' ? goGaps(fs.readFileSync(file, 'utf8')) : lcovGaps(fs.readFileSync(file, 'utf8'));
  const missing = [], ignores = [];
  const skip = opt('--skip') ? new RegExp(opt('--skip')) : null;
  const root = opt('--root');
  if (kind === 'lcov' && root) {
    const base = path.dirname(path.resolve(root)); // lcov paths are relative to the package (lib/...)
    for (const f of listDart(root)) {
      const rel = path.relative(base, path.resolve(f));
      if (skip && skip.test(rel)) continue;
      if ([...r.files].some((s) => s === rel || s.endsWith(`/${rel}`) || path.resolve(base, s) === path.resolve(f))) continue;
      if (hasCode(fs.readFileSync(f, 'utf8'))) missing.push(`${rel}: not loaded by any test (0 %)`);
    }
    ignores.push(...ignoreComments(root, skip));
  }
  let changedMisses = [];
  const since = opt('--changed-since');
  if (since) {
    const diff = execFileSync('git', ['diff', '--no-renames', '-U0', since, '--', '.'], { encoding: 'utf8', maxBuffer: 1 << 28 });
    const changed = changedLines(diff);
    changedMisses = changedGaps(r.uncovered, changed);
    // A coverage:ignore comment the branch adds is a miss too.
    for (const i of ignores) {
      const [f, l] = i.split(':');
      for (const [p, lines] of changed) if ((p === f || p.endsWith(`/${f}`)) && lines.has(Number(l))) changedMisses.push(`${i} (added by this branch)`);
    }
  }
  const floorKey = opt('--floor');
  const floor = floorKey ? JSON.parse(fs.readFileSync(new URL('./coverage-floor.json', import.meta.url), 'utf8'))[floorKey] : 100;
  if (floor === undefined) { console.error(`no floor "${floorKey}" in coverage-floor.json`); process.exit(2); }
  const v = verdict({ hit: r.hit, total: r.total, missingFiles: missing.length, ignores: ignores.length, changedMisses: changedMisses.length, floor });

  const head = `${kind === 'go' ? 'Go statements' : 'Flutter lines'}: ${r.hit}/${r.total} covered (${(Math.floor(v.pct * 100) / 100).toFixed(2)} %)${floor < 100 ? `, floor ${floor} % (target 100 %)` : ''}`;
  console.log(head);
  const list = [...changedMisses, ...missing, ...ignores, ...otherGaps(r.gaps, changedMisses)];
  if (list.length) console.log(`Not covered (${list.length}):\n  ${list.slice(0, 200).join('\n  ')}${list.length > 200 ? `\n  ... ${list.length - 200} more` : ''}`);
  if (process.env.GITHUB_STEP_SUMMARY) {
    fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, `### Coverage\n\n${v.ok ? '✅' : '❌'} ${head}\n\n${v.errors.map((e) => `- ${e}\n`).join('')}\n${list.length ? `<details><summary>${list.length} not covered</summary>\n\n\`\`\`\n${list.slice(0, 500).join('\n')}\n\`\`\`\n</details>\n` : ''}\n`);
  }
  for (const e of v.errors) console.log(`::error::${e}`);
  if (!v.ok) process.exit(1);
  if (!v.full) console.log(`::warning::coverage is ${v.pct.toFixed(2)} %, not yet 100 %`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) main();
