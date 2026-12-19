// Known framing problems (qa/known-issues.json): reported in the summary as KNOWN, but
// they do not fail the run. Each entry names the app ("app-web" = the Flutter web build,
// "web" = the Next.js web app), the device (a name from devices.json, or "*"), the step
// and a piece of the problem's text, with why it is there and who owns the fix. Remove
// the entry once it is fixed: a known problem that no longer happens is reported as
// STALE, so the list can't rot.
import fs from 'node:fs';

const FILE = new URL('./known-issues.json', import.meta.url);

export function loadKnown(file = FILE) {
  return JSON.parse(fs.readFileSync(file, 'utf8')).known || [];
}

/**
 * The entry that covers this problem, or null. Entries may also list `oneOf`. For bands an entry should also name the
 * `sides` and the largest size (`maxPx`) it covers: a new band elsewhere, or a bigger
 * one, is a new problem.
 */
export function knownEntry(known, { app, device, step, problem }) {
  const band = /^black band ([\d.]+) px at the (\w+) /.exec(problem);
  return known.find((k) => {
    if (k.app !== app || (k.device !== '*' && k.device !== device) || k.step !== step) return false;
    // problem: a piece of the text, or pieces that must all be there; oneOf: where it may
    // happen (pages, words...), one of which must be in the text. A known problem on one
    // page never covers the same problem on another.
    if (![].concat(k.problem).every((piece) => problem.includes(piece))) return false;
    if (k.oneOf && !k.oneOf.some((piece) => problem.includes(piece))) return false;
    if (band && k.sides && !k.sides.includes(band[2])) return false;
    if (band && k.maxPx !== undefined && Number(band[1]) > k.maxPx) return false;
    return true;
  }) || null;
}
