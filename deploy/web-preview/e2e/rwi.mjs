// Minimal client for the iOS Simulator's Web Inspector service (the same service
// Safari's Develop menu uses), so the gate can run JavaScript in Mobile Safari's
// page and in the YouTube iframe inside it without safaridriver.
//
// Why not safaridriver: on the CI runner it hung again and again (session start
// "waiting for its RWIApplication", executeScript and screenshots never
// answering, "already paired with another WebDriver session" after a hang). The
// inspector connection has none of that session state: it is a plain unix socket
// that can be dropped and reopened at any time, and every call here has a time
// limit.
//
// Wire format: 4-byte big-endian length + binary plist {__selector, __argument}.
// Page messages are WebKit Inspector protocol JSON, wrapped in
// Target.sendMessageToTarget (one target per page, and one per cross-origin frame
// when WebKit runs that frame in its own process).
import net from 'node:net';
import crypto from 'node:crypto';
import { execFile } from 'node:child_process';
import bplistCreator from 'bplist-creator';
import * as bplistParser from 'bplist-parser';

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

export class TimeoutError extends Error {}

// The socket launchd_sim creates for webinspectord inside the booted simulator.
export function findSocket(timeoutMs = 20000) {
  return new Promise((resolve, reject) => {
    // lsof directly (no shell pipe), so the time limit kills the process that runs.
    execFile('lsof', ['-aUc', 'launchd_sim', '-F', 'n'], { timeout: timeoutMs, killSignal: 'SIGKILL', maxBuffer: 16 << 20 }, (err, out) => {
      const m = /(\/\S*com\.apple\.webinspectord_sim\.socket)/.exec(String(out || ''));
      if (m) resolve(m[1]); else reject(new Error(`webinspectord_sim.socket not found${err ? `: ${err.message}` : ''}`));
    });
  });
}

export class Inspector {
  constructor(socketPath, log = () => {}) {
    this.socketPath = socketPath;
    this.log = log;
    this.connId = crypto.randomUUID().toUpperCase();
    this.senderId = crypto.randomUUID().toUpperCase();
    this.apps = {};       // appId -> app dictionary
    this.listings = {};   // appId -> { pageId -> page }
    this.targets = new Map(); // targetId -> { type, contexts: Map(contextId -> frameId) }
    this.pending = new Map(); // id -> { resolve, reject }
    this.nextId = 1;
    this.page = null;     // { appId, pageId }
    this.waiters = [];
    this.closed = false;
  }

  async connect(timeoutMs = 10000) {
    this.sock = net.connect(this.socketPath);
    let buf = Buffer.alloc(0);
    this.sock.on('data', (chunk) => {
      buf = Buffer.concat([buf, chunk]);
      while (buf.length >= 4) {
        const n = buf.readUInt32BE(0);
        if (buf.length < 4 + n) break;
        const payload = buf.subarray(4, 4 + n);
        buf = buf.subarray(4 + n);
        try { this.onPlist(bplistParser.parseBuffer(payload)[0]); } catch (e) { this.log(`inspector: bad message: ${e.message}`); }
      }
    });
    const dead = (why) => {
      if (this.closed) return;
      this.closed = true;
      for (const p of this.pending.values()) p.reject(new Error(`inspector connection ${why}`));
      this.pending.clear();
    };
    this.sock.on('close', () => dead('closed'));
    this.sock.on('error', (e) => dead(`error: ${e.message}`));
    await this.within(new Promise((res, rej) => { this.sock.once('connect', res); this.sock.once('error', rej); }), timeoutMs, 'connect to webinspectord');
    this.send('_rpc_reportIdentifier:', {});
  }

  close() { this.closed = true; try { this.sock.destroy(); } catch (_) {} }

  within(p, ms, what) {
    let t;
    return Promise.race([p, new Promise((_, rej) => { t = setTimeout(() => rej(new TimeoutError(`${what}: no answer in ${ms} ms`)), ms); })])
      .finally(() => clearTimeout(t));
  }

  send(selector, arg) {
    const plist = bplistCreator({ __selector: selector, __argument: { WIRConnectionIdentifierKey: this.connId, ...arg } });
    const head = Buffer.alloc(4); head.writeUInt32BE(plist.length, 0);
    this.sock.write(Buffer.concat([head, plist]));
  }

  // Resolves when fn() returns truthy, re-checked after every inspector message.
  until(fn, ms, what) {
    const v = fn(); if (v) return Promise.resolve(v);
    const w = { fn, res: null };
    const p = new Promise((res) => { w.res = res; this.waiters.push(w); });
    // Re-check every second too: a quiet inspector sends no message to wake us.
    const tick = setInterval(() => this.poke(), 1000);
    return this.within(p, ms, what).finally(() => { clearInterval(tick); this.waiters = this.waiters.filter((x) => x !== w); });
  }
  poke() {
    this.waiters = this.waiters.filter((w) => { const v = w.fn(); if (v) { w.res(v); return false; } return true; });
  }

  onPlist(m) {
    const a = m.__argument || {};
    switch (m.__selector) {
      case '_rpc_reportConnectedApplicationList:':
        Object.assign(this.apps, a.WIRApplicationDictionaryKey || {});
        for (const id of Object.keys(a.WIRApplicationDictionaryKey || {})) this.send('_rpc_forwardGetListing:', { WIRApplicationIdentifierKey: id });
        break;
      case '_rpc_applicationConnected:':
      case '_rpc_applicationUpdated:':
        this.apps[a.WIRApplicationIdentifierKey] = a;
        this.send('_rpc_forwardGetListing:', { WIRApplicationIdentifierKey: a.WIRApplicationIdentifierKey });
        break;
      case '_rpc_applicationDisconnected:':
        delete this.apps[a.WIRApplicationIdentifierKey]; delete this.listings[a.WIRApplicationIdentifierKey];
        break;
      case '_rpc_applicationSentListing:':
        this.listings[a.WIRApplicationIdentifierKey] = a.WIRListingKey || {};
        break;
      case '_rpc_applicationSentData:': {
        let msg;
        try { msg = JSON.parse(Buffer.from(a.WIRMessageDataKey).toString('utf8')); } catch (_) { break; }
        this.onData(msg);
        break;
      }
      default: break;
    }
    this.poke();
  }

  onData(msg) {
    if (process.env.E2E_DEBUG) {
      let inner = '';
      if (msg.method === 'Target.dispatchMessageFromTarget') { try { const m = JSON.parse(msg.params.message); inner = ` -> ${m.method || `#${m.id}`} ${JSON.stringify(m.params || m.result || m.error || {}).slice(0, 200)}`; } catch (_) {} }
      this.log(`inspector <- ${msg.method || `#${msg.id}`}${inner || ` ${JSON.stringify(msg.params || msg.result || msg.error || {}).slice(0, 200)}`}`);
    }
    if (msg.method === 'Target.targetCreated') {
      const ti = msg.params.targetInfo;
      this.targets.set(ti.targetId, { type: ti.type, provisional: !!ti.isProvisional, contexts: new Map() });
      if (ti.isPaused) this.sendDirect('Target.resume', { targetId: ti.targetId });
      if (!ti.isProvisional) this.enableRuntime(ti.targetId);
    } else if (msg.method === 'Target.didCommitProvisionalTarget') {
      const { oldTargetId, newTargetId } = msg.params;
      if (oldTargetId) this.targets.delete(oldTargetId);
      const t = this.targets.get(newTargetId) || { type: 'page', contexts: new Map() };
      t.provisional = false; this.targets.set(newTargetId, t);
      this.enableRuntime(newTargetId);
    } else if (msg.method === 'Target.targetDestroyed') {
      this.targets.delete(msg.params.targetId);
    } else if (msg.method === 'Target.dispatchMessageFromTarget') {
      let inner; try { inner = JSON.parse(msg.params.message); } catch (_) { return; }
      const t = this.targets.get(msg.params.targetId);
      if (inner.id != null && this.pending.has(inner.id)) {
        const p = this.pending.get(inner.id); this.pending.delete(inner.id);
        if (inner.error) p.reject(new Error(`${inner.error.message || JSON.stringify(inner.error)}`)); else p.resolve(inner.result);
      } else if (t && inner.method === 'Runtime.executionContextCreated') {
        const c = inner.params.context;
        t.contexts.set(c.id, { frameId: c.frameId, type: c.type, name: c.name });
      } else if (t && inner.method === 'Runtime.executionContextDestroyed') {
        t.contexts.delete(inner.params.executionContextId);
      } else if (t && inner.method === 'Runtime.executionContextsCleared') {
        t.contexts.clear();
      }
    } else if (msg.id != null && this.pending.has(msg.id)) {
      const p = this.pending.get(msg.id); this.pending.delete(msg.id);
      if (msg.error) p.reject(new Error(msg.error.message || JSON.stringify(msg.error))); else p.resolve(msg.result);
    }
  }

  socketData(obj) {
    this.send('_rpc_forwardSocketData:', {
      WIRApplicationIdentifierKey: this.page.appId, WIRPageIdentifierKey: this.page.pageId,
      WIRSenderKey: this.senderId, WIRSocketDataKey: Buffer.from(JSON.stringify(obj)),
    });
  }
  sendDirect(method, params) { const id = this.nextId++; this.socketData({ id, method, params }); return id; }
  // WebKit reports a page's execution contexts (one per frame) only while the Page
  // domain is enabled, so enable it first. Frame targets (site isolation) have no
  // domains of their own yet on iOS 26, so only page targets are enabled.
  enableRuntime(targetId) {
    const t = this.targets.get(targetId);
    if (!t || t.type !== 'page') return;
    this.call(targetId, 'Page.enable', {}, 15000).catch((e) => this.log(`inspector: Page.enable on ${targetId} failed: ${e.message}`))
      .then(() => this.call(targetId, 'Runtime.enable', {}, 15000))
      .catch((e) => this.log(`inspector: Runtime.enable on ${targetId} failed: ${e.message}`));
  }

  // One inspector protocol command on a target, with a time limit.
  call(targetId, method, params = {}, ms = 10000) {
    if (this.closed) return Promise.reject(new Error('inspector connection closed'));
    const id = this.nextId++, outer = this.nextId++;
    const p = new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      // The wrapper's own answer only matters when it is an error (e.g. no such target).
      this.pending.set(outer, { resolve: () => {}, reject });
    });
    this.socketData({ id: outer, method: 'Target.sendMessageToTarget', params: { targetId, message: JSON.stringify({ id, method, params }) } });
    return this.within(p, ms, method).finally(() => { this.pending.delete(id); this.pending.delete(outer); });
  }

  // Finds the Safari tab whose URL starts with urlPrefix and attaches to it.
  async attach(urlPrefix, ms = 60000) {
    const page = await this.until(() => {
      for (const [appId, listing] of Object.entries(this.listings)) {
        for (const pg of Object.values(listing)) {
          if (String(pg.WIRURLKey || '').startsWith(urlPrefix)) return { appId, pageId: pg.WIRPageIdentifierKey, url: pg.WIRURLKey };
        }
      }
      // Ask again: Safari only lists a tab once its page has committed.
      if (!this._relist || Date.now() - this._relist > 2000) {
        this._relist = Date.now();
        for (const id of Object.keys(this.apps)) this.send('_rpc_forwardGetListing:', { WIRApplicationIdentifierKey: id });
      }
      return null;
    }, ms, `find the Safari tab at ${urlPrefix}`).catch((e) => {
      throw new Error(`${e.message}; Safari reported: ${JSON.stringify(Object.values(this.listings).flatMap((l) => Object.values(l).map((p) => p.WIRURLKey)))}`);
    });
    this.page = page;
    this.send('_rpc_forwardSocketSetup:', {
      WIRApplicationIdentifierKey: page.appId, WIRPageIdentifierKey: page.pageId, WIRSenderKey: this.senderId,
      WIRAutomaticallyPause: false, WIRMessageDataTypeChunkSupportedKey: 0,
    });
    await this.until(() => this.pageTarget(), 20000, 'page target');
    return page;
  }

  pageTarget() {
    for (const [id, t] of this.targets) if (t.type === 'page' && !t.provisional) return id;
    return null;
  }
  contextsOf(targetId) {
    const t = targetId && this.targets.get(targetId);
    return t ? [...t.contexts.entries()].filter(([, c]) => c.type !== 'internal' && c.type !== 'user').map(([id, c]) => ({ id, ...c })) : [];
  }

  // Runs expression (an expression whose value is JSON-serialisable) and returns its value.
  async evaluate(expression, { targetId = this.pageTarget(), contextId, ms = 10000 } = {}) {
    if (!targetId) throw new Error('no page target');
    const params = { expression: `JSON.stringify((() => { ${expression} })())`, returnByValue: true, doNotPauseOnExceptionsAndMuteConsole: true };
    if (contextId != null) params.contextId = contextId;
    const r = await this.call(targetId, 'Runtime.evaluate', params, ms);
    if (r.wasThrown) throw new Error(`page error: ${r.result && (r.result.description || r.result.value)}`);
    const v = r.result && r.result.value;
    return v === undefined || v === 'undefined' ? undefined : JSON.parse(v);
  }

  // The execution context of the YouTube embed frame: in the page target (same
  // process), or in a frame target of its own (WebKit site isolation).
  async youtubeContext(ms = 8000, videoId = '') {
    const deadline = Date.now() + ms;
    const want = new RegExp(`^https://www\\.youtube(-nocookie)?\\.com/embed/${videoId ? `(${videoId.replace(/[^\w-]/g, '')})?` : ''}`);
    for (;;) {
      for (const [targetId, t] of this.targets) {
        if (t.provisional) continue;
        // Contexts of every frame are reported on the page target (Page + Runtime
        // enabled); frame targets have no Runtime domain on iOS 26. Newest first:
        // an older context may belong to a frame that has since been replaced.
        for (const c of this.contextsOf(targetId).sort((x, y) => y.id - x.id)) {
          if (Date.now() > deadline) break;
          let href = null;
          try { href = await this.evaluate('return location.href', { targetId, contextId: c.id, ms: 4000 }); } catch (_) { continue; }
          if (want.test(href || '')) return { targetId, contextId: c.id, href };
        }
      }
      if (Date.now() > deadline) {
        this.log(`inspector: no YouTube frame; targets ${JSON.stringify([...this.targets].map(([id, t]) => [id, t.type, t.provisional, [...t.contexts].map(([c, v]) => [c, v.type, v.frameId])]))}`);
        return null;
      }
      await sleep(500);
    }
  }
}
