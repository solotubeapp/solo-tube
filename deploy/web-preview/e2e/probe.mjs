// Diagnostic only: what the simulator's Web Inspector offers for the YouTube frame.
import { Inspector, findSocket } from './rwi.mjs';
const BASE = process.argv[2], VIDEO = process.argv[3];
const log = (m) => console.log(`PROBE ${m}`);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const insp = new Inspector(await findSocket(), (m) => { if (/setChildNodes|executionContext/.test(m)) log(m.slice(0, 1500)); });
await insp.connect();
await insp.attach(`${BASE}/?v=${VIDEO}`, 90000);
await sleep(25000);
const page = insp.pageTarget();
const t = async (target, method, params = {}) => {
  try { const r = await insp.call(target, method, params, 8000); log(`${target} ${method} OK ${JSON.stringify(r).slice(0, 1500)}`); return r; }
  catch (e) { log(`${target} ${method} ERR ${e.message.slice(0, 200)}`); return null; }
};
log(`targets ${JSON.stringify([...insp.targets].map(([id, v]) => [id, v.type]))}`);
const tree = await t(page, 'Page.getResourceTree');
const fr = []; const walkF = (n) => { fr.push([n.frame.id, n.frame.url.slice(0, 80), n.frame.securityOrigin]); (n.childFrames || []).forEach(walkF); };
if (tree) walkF(tree.frameTree);
log(`frames ${JSON.stringify(fr)}`);
log(`contexts ${JSON.stringify(insp.contextsOf(page))} all ${JSON.stringify([...insp.targets.get(page).contexts])}`);
for (const c of [...insp.targets.get(page).contexts.keys()]) await t(page, 'Runtime.evaluate', { expression: 'location.href + " | ytp " + document.querySelectorAll("[class*=ytp-]").length', contextId: c, returnByValue: true });
const el = await t(page, 'Runtime.evaluate', { expression: `(() => { for (const f of document.querySelectorAll('iframe')) { try { const i = f.contentDocument && f.contentDocument.querySelector('iframe'); if (i) return i; } catch (_) {} } return null; })()` });
if (el && el.result && el.result.objectId) {
  const n = await t(page, 'DOM.requestNode', { objectId: el.result.objectId });
  if (n) { await t(page, 'DOM.requestChildNodes', { nodeId: n.nodeId, depth: 2 }); await sleep(1500); }
}
const doc = await t(page, 'DOM.getDocument', { depth: -1 });
if (doc) {
  const frames = [];
  const walk = (n, d = 0) => { if (n.nodeName === 'IFRAME' || n.frameId || n.contentDocument) frames.push({ id: n.nodeId, name: n.nodeName, frameId: n.frameId, doc: n.contentDocument && { id: n.contentDocument.nodeId, url: n.contentDocument.documentURL } }); (n.children || []).forEach((k) => walk(k, d + 1)); if (n.contentDocument) walk(n.contentDocument, d + 1); };
  walk(doc.root);
  log(`iframes ${JSON.stringify(frames)}`);
  for (const f of frames) if (f.doc) {
    const o = await t(page, 'DOM.resolveNode', { nodeId: f.doc.id });
    if (o && o.object) await t(page, 'Runtime.callFunctionOn', { objectId: o.object.objectId, functionDeclaration: 'function () { return this.location.href + " | " + this.querySelectorAll("[class*=ytp-]").length; }', returnByValue: true });
  }
}
for (const [id, v] of insp.targets) if (v.type === 'frame') {
  for (const m of ['Inspector.enable', 'Page.getResourceTree', 'DOM.getDocument', 'Console.enable', 'Debugger.enable', 'Network.enable', 'Runtime.evaluate']) await t(id, m, m === 'Runtime.evaluate' ? { expression: 'location.href' } : {});
}
insp.close();
process.exit(0);
