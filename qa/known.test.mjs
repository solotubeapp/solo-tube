import { test } from 'node:test';
import assert from 'node:assert/strict';
import { knownEntry, loadKnown } from './known.mjs';
import devices from './devices.json' with { type: 'json' };

const K = [{ app: 'web', device: 'desktop-1280x720', step: 'watch', problem: 'black band', why: 'w' }, { app: 'web', device: '*', step: 'rotate', problem: 'cut off', why: 'x' }];

test('matches app, device (or *), step and a piece of the problem', () => {
  assert.equal(knownEntry(K, { app: 'web', device: 'desktop-1280x720', step: 'watch', problem: 'black band 100 px at the left' }), K[0]);
  assert.equal(knownEntry(K, { app: 'web', device: 'pixel-7', step: 'rotate', problem: 'top edge of the video is cut off by 2 px' }), K[1]);
  assert.equal(knownEntry(K, { app: 'app-web', device: 'desktop-1280x720', step: 'watch', problem: 'black band' }), null);
  assert.equal(knownEntry(K, { app: 'web', device: 'desktop-1440x900', step: 'watch', problem: 'black band' }), null);
  assert.equal(knownEntry(K, { app: 'web', device: 'desktop-1280x720', step: 'fullscreen', problem: 'black band' }), null);
});

test('a band entry covers only its sides and sizes', () => {
  const k = [{ app: 'web', device: 'd', step: 'watch', problem: 'black band', sides: ['left', 'right'], maxPx: 110, why: 'w' }];
  assert.equal(knownEntry(k, { app: 'web', device: 'd', step: 'watch', problem: 'black band 100 px at the left of the video' }), k[0]);
  assert.equal(knownEntry(k, { app: 'web', device: 'd', step: 'watch', problem: 'black band 100 px at the top of the video' }), null);
  assert.equal(knownEntry(k, { app: 'web', device: 'd', step: 'watch', problem: 'black band 140 px at the right of the video' }), null);
});

test('the checked-in list is valid: known apps, devices and steps, with a reason', () => {
  const names = new Set(devices.devices.map((d) => d.name));
  for (const k of loadKnown()) {
    assert.ok(['web', 'app-web', 'data'].includes(k.app), JSON.stringify(k));
    assert.ok(k.device === '*' || names.has(k.device), `unknown device ${k.device}`);
    assert.ok(['watch', 'fullscreen', 'rotate', 'layout', 'keyboard', 'axe-dark', 'axe-light', 'behaviour', 'data-lint'].includes(k.step), JSON.stringify(k));
    assert.ok(k.problem && k.why, JSON.stringify(k));
    if ([].concat(k.problem).join(' ').includes('black band')) assert.ok(k.sides && k.maxPx > 0, `band entries name sides and maxPx: ${JSON.stringify(k)}`);
  }
});

test('device names are unique and every entry has a size or a profile', () => {
  const seen = new Set();
  for (const d of devices.devices) {
    assert.ok(!seen.has(d.name), d.name);
    seen.add(d.name);
    assert.ok(d.profile || (d.width > 0 && d.height > 0), d.name);
    assert.ok(['phone', 'tablet', 'desktop'].includes(d.kind), d.name);
  }
});

test('problem pieces must all match, and oneOf limits where it may happen', () => {
  const k = [{ app: 'web', device: '*', step: 'axe-light', problem: ['color-contrast'], oneOf: ['/settings:', '/words:'], why: 'w' }];
  assert.equal(knownEntry(k, { app: 'web', device: 'd', step: 'axe-light', problem: '/settings: color-contrast (serious)' }), k[0]);
  assert.equal(knownEntry(k, { app: 'web', device: 'd', step: 'axe-light', problem: '/premium: color-contrast (serious)' }), null);
  const two = [{ app: 'web', device: '*', step: 'layout', problem: ['/watch/', 'button.hit'], why: 'w' }];
  assert.ok(knownEntry(two, { app: 'web', device: 'd', step: 'layout', problem: '/watch/x: button.hit "0:01" is 40x22' }));
  assert.equal(knownEntry(two, { app: 'web', device: 'd', step: 'layout', problem: '/clips/x: button.hit "0:01" is 40x22' }), null);
});
