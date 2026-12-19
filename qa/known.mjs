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

/** The entry that covers this problem, or null. */
export function knownEntry(known, { app, device, step, problem }) {
  return known.find((k) => k.app === app && (k.device === '*' || k.device === device) && k.step === step && problem.includes(k.problem)) || null;
}
