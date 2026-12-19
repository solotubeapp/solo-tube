#!/usr/bin/env node
// Unit-test coverage gate (Quoc, 2026-12-19: 100 % coverage, always; no ignore
// comments to dodge it: device-only code goes behind thin interfaces that tests fake).
//
//   node tools/ci/coverage-gate.mjs go <coverprofile>     Go: every statement covered
//   node tools/ci/coverage-gate.mjs lcov <lcov.info> [--root app/lib] [--skip <regex>]
//                                                          Flutter: every line covered, and
//                                                          every .dart file under --root is
//                                                          in the report (an untested file
//                                                          would otherwise just be missing)
//   --floor <key>   a part still on its way to 100 % (tools/ci/coverage-floor.json): fails
//                   below the floor, warns below 100 %. Without it: exactly 100 %.
// Prints what is not covered (file:line). Also writes the result to $GITHUB_STEP_SUMMARY.
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

/** Go coverprofile: "file:l0.c0,l1.c1 numStmts count" (blocks may repeat across packages with -coverpkg). */
export function goGaps(text) {
  const blocks = new Map(); // key -> {stmts, covered}
  for (const line of text.split('\n')) {
    const m = /^(.+):(\d+)\.\d+,(\d+)\.\d+ (\d+) (\d+)$/.exec(line.trim());
    if (!m) continue;
    const key = line.trim().replace(/ \d+$/, '');
    const b = blocks.get(key) || { file: m[1], line: Number(m[2]), stmts: Number(m[4]), covered: false };
    if (Number(m[5]) > 0) b.covered = true;
    blocks.set(key, b);
  }
  let total = 0, hit = 0; const gaps = [];
  for (const b of blocks.values()) {
    total += b.stmts;
    if (b.covered) hit += b.stmts; else gaps.push(`${b.file}:${b.line}`);
  }
  return { total, hit, gaps };
}

/** lcov: SF / DA:<line>,<hits> records. */
export function lcovGaps(text) {
  let total = 0, hit = 0, cur = null; const gaps = [], files = new Set();
  for (const line of text.split('\n')) {
    if (line.startsWith('SF:')) { cur = line.slice(3).trim(); files.add(path.normalize(cur)); }
    else if (line.startsWith('DA:')) {
      const [ln, n] = line.slice(3).split(',').map(Number);
      total++;
      if (n > 0) hit++; else gaps.push(`${cur}:${ln}`);
    }
  }
  return { total, hit, gaps, files };
}

/**
 * Dart leaves files without executable lines out of lcov (only exports, or const data).
 * A missing file only counts when it has code: a function or method body.
 */
export function hasCode(src) {
  const bare = src
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/\/\/.*$/gm, '')
    .replace(/r?'''[\s\S]*?'''|r?"""[\s\S]*?"""/g, "''")
    .replace(/r?'(?:\\.|[^'\\\n])*'|r?"(?:\\.|[^"\\\n])*"/g, "''");
  return /\)\s*(async\s*\*?|sync\s*\*)?\s*(\{|=>)|\bget\s+\w+\s*(\{|=>)/.test(bare);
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

function main() {
const [kind, file, ...rest] = process.argv.slice(2);
const opt = (name) => { const i = rest.indexOf(name); return i >= 0 ? rest[i + 1] : undefined; };
if (!kind || !file) {
  console.error('usage: coverage-gate.mjs go|lcov <file> [--root dir] [--skip regex]');
  process.exit(2);
}

const text = fs.readFileSync(file, 'utf8');
let r;
const extra = [];
if (kind === 'go') r = goGaps(text);
else if (kind === 'lcov') {
  r = lcovGaps(text);
  const root = opt('--root');
  const skip = opt('--skip') ? new RegExp(opt('--skip')) : null;
  if (root) {
    const base = path.dirname(path.resolve(root)); // lcov paths are relative to the package (lib/...)
    for (const f of listDart(root)) {
      const rel = path.relative(base, path.resolve(f));
      if (skip && skip.test(rel)) continue;
      if ([...r.files].some((s) => s === rel || s.endsWith(`/${rel}`) || path.resolve(base, s) === path.resolve(f))) continue;
      if (hasCode(fs.readFileSync(f, 'utf8'))) extra.push(`${rel}: not loaded by any test (0 %)`);
    }
  }
} else {
  console.error(`unknown kind ${kind}`);
  process.exit(2);
}

const pct = r.total ? (100 * r.hit) / r.total : 100;
const full = r.hit === r.total && !extra.length;
// While a part is still on its way to 100 %, its floor (coverage-floor.json) is what it
// has reached: coverage may only go up. At 100 % the floor is 100 and the gate is exact.
const floorKey = opt('--floor');
const floor = floorKey ? JSON.parse(fs.readFileSync(new URL('./coverage-floor.json', import.meta.url), 'utf8'))[floorKey] : 100;
if (floor === undefined) { console.error(`no floor "${floorKey}" in coverage-floor.json`); process.exit(2); }
const ok = full || (floor < 100 && !extra.length && Math.floor(pct * 100) / 100 >= floor);
const head = `${kind === 'go' ? 'Go statements' : 'Flutter lines'}: ${r.hit}/${r.total} covered (${pct.toFixed(2)} %)${floor < 100 ? `, floor ${floor} % (target 100 %)` : ''}`;
console.log(head);
const list = [...extra, ...r.gaps];
if (list.length) console.log(`Not covered (${list.length}):\n  ${list.slice(0, 200).join('\n  ')}${list.length > 200 ? `\n  ... ${list.length - 200} more` : ''}`);
if (process.env.GITHUB_STEP_SUMMARY) {
  fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, `### Coverage\n\n${ok ? '✅' : '❌'} ${head}\n\n${list.length ? `<details><summary>${list.length} not covered</summary>\n\n\`\`\`\n${list.slice(0, 500).join('\n')}\n\`\`\`\n</details>\n` : ''}\n`);
}
if (!ok) {
  console.log(floor < 100
    ? `::error::coverage fell below its floor of ${floor} % (tools/ci/coverage-floor.json); it may only go up, to 100 %`
    : '::error::unit test coverage must be 100 % (see the list above)');
  process.exit(1);
}
if (!full) console.log(`::warning::coverage is ${pct.toFixed(2)} %, not yet 100 %: raise the floor in tools/ci/coverage-floor.json as it goes up`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) main();
