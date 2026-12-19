// Unit tests of the framing measurer (node --test qa/). Synthetic screenshots: the test
// card drawn into a page at a given place, then cut, covered, dimmed or padded.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { analyzeFrame, COLORS, STRIPE, CARD_HTML } from './testcard.mjs';

/** A W x H page of `bg`, with the card's picture at x,y (w x h), drawn at `dpr`. */
function page({ W = 400, H = 300, bg = [232, 232, 232], dpr = 1 } = {}) {
  const img = { width: W * dpr, height: H * dpr, data: new Uint8Array(W * H * dpr * dpr * 4) };
  const fill = (x, y, w, h, c, alpha = 1) => {
    for (let yy = Math.max(0, Math.round(y * dpr)); yy < Math.min(img.height, Math.round((y + h) * dpr)); yy++) {
      for (let xx = Math.max(0, Math.round(x * dpr)); xx < Math.min(img.width, Math.round((x + w) * dpr)); xx++) {
        const i = (yy * img.width + xx) * 4;
        for (let k = 0; k < 3; k++) img.data[i + k] = Math.round(img.data[i + k] * (1 - alpha) + c[k] * alpha);
        img.data[i + 3] = 255;
      }
    }
  };
  fill(0, 0, W, H, bg);
  const card = (x, y, w, h) => {
    fill(x, y, w, h, COLORS.fill);
    fill(x, y, w, STRIPE, COLORS.top);
    fill(x, y + h - STRIPE, w, STRIPE, COLORS.bottom);
    fill(x, y, STRIPE, h, COLORS.left);
    fill(x + w - STRIPE, y, STRIPE, h, COLORS.right);
  };
  return { img, fill, card, dpr };
}

test('a whole 16:9 picture that fills its box passes', () => {
  const p = page();
  p.card(40, 20, 320, 180);
  const a = analyzeFrame(p.img);
  assert.deepEqual(a.problems, []);
  assert.deepEqual(a.rect, { x: 40, y: 20, w: 320, h: 180 });
  assert.equal(a.aspect, 1.778);
  assert.deepEqual(a.bands, { top: 0, right: 0, bottom: 0, left: 0 });
});

test('works at a device pixel ratio of 2', () => {
  const p = page({ dpr: 2 });
  p.card(40, 20, 320, 180);
  const a = analyzeFrame(p.img, { dpr: 2 });
  assert.deepEqual(a.problems, []);
  assert.deepEqual(a.rect, { x: 40, y: 20, w: 320, h: 180 });
  assert.equal(a.thickness.top, STRIPE);
});

test('a picture cut at the top by the page fails, naming the edge', () => {
  const p = page();
  p.card(40, -30, 320, 180); // 30 px above the screen
  const a = analyzeFrame(p.img);
  assert.ok(a.problems.some((m) => /^top edge .* cut off or covered/.test(m)), a.problems.join('; '));
  assert.ok(a.problems.some((m) => /not 16:9/.test(m)));
});

test('a crop of a few px is caught by the thinner stripe', () => {
  const p = page();
  p.card(40, 20, 320, 180);
  p.fill(0, 0, 400, 23, [232, 232, 232]); // the top 3 px of the picture hidden
  const a = analyzeFrame(p.img);
  assert.ok(a.problems.some((m) => /top edge of the video is cut off by 3\.0 px/.test(m)), a.problems.join('; '));
});

test('side cuts (zoomed picture) fail on both sides', () => {
  const p = page();
  p.card(-20, 20, 440, 248);
  const a = analyzeFrame(p.img);
  assert.ok(a.problems.some((m) => /^left edge/.test(m)));
  assert.ok(a.problems.some((m) => /^right edge/.test(m)));
});

test('the app\'s own buttons and subtitles over the picture are fine', () => {
  const p = page();
  p.card(40, 20, 320, 180);
  p.fill(44, 24, 40, 40, [20, 30, 60]); // back button over the top-left corner
  p.fill(120, 150, 160, 36, [10, 20, 40]); // subtitle box just above the bottom edge
  p.fill(300, 180, 50, 20, [10, 20, 40]); // a small control over the bottom edge
  p.fill(40, 170, 320, 3, [200, 200, 200]); // a progress bar across the picture
  const a = analyzeFrame(p.img);
  assert.deepEqual(a.problems, []);
});

test('a bar of the app\'s over most of an edge fails (a header over the video)', () => {
  const p = page();
  p.card(40, 20, 320, 180);
  p.fill(100, 20, 200, 40, [240, 240, 240]); // 62 % of the top edge, opaque
  const a = analyzeFrame(p.img);
  assert.ok(a.problems.some((m) => /^top edge .* cut off or covered/.test(m)), a.problems.join('; '));
});

test('a very dark scrim still shows where the picture is', () => {
  const p = page();
  p.card(40, 20, 320, 180);
  p.fill(40, 20, 320, 180, [0, 0, 0], 0.75);
  const a = analyzeFrame(p.img);
  assert.equal(a.found, true);
  assert.deepEqual(a.rect, { x: 40, y: 20, w: 320, h: 180 });
});

test('a dimming scrim over the picture (controls showing) is still measured', () => {
  const p = page();
  p.card(40, 20, 320, 180);
  p.fill(40, 20, 320, 180, [0, 0, 0], 0.35);
  const a = analyzeFrame(p.img);
  assert.deepEqual(a.problems, []);
  assert.deepEqual(a.rect, { x: 40, y: 20, w: 320, h: 180 });
});

test('black bands around the picture are measured and fail above maxBand', () => {
  const p = page();
  p.fill(10, 0, 380, 260, [0, 0, 0]); // the player box, wider and taller than the video
  p.card(40, 30, 320, 180);
  const a = analyzeFrame(p.img, { maxBand: 4 });
  assert.deepEqual(a.bands, { top: 30, right: 30, bottom: 50, left: 30 });
  assert.equal(a.problems.filter((m) => /black band/.test(m)).length, 4);
  const b = analyzeFrame(p.img, { maxBand: Infinity });
  assert.deepEqual(b.problems, []);
  const c = analyzeFrame(p.img, { maxBand: 4, ignoreBands: ['bottom', 'left', 'right', 'top'] });
  assert.deepEqual(c.problems, []);
});

test('a stretched picture is not 16:9', () => {
  const p = page();
  p.card(40, 20, 320, 220);
  const a = analyzeFrame(p.img);
  assert.ok(a.problems.some((m) => /not 16:9/.test(m)));
});

test('no picture at all', () => {
  const a = analyzeFrame(page().img);
  assert.equal(a.found, false);
  assert.deepEqual(a.problems, ['the video picture is not on screen']);
});

test('a small blue thing elsewhere on the page is not taken for the picture', () => {
  const p = page();
  p.card(40, 20, 320, 180);
  p.fill(10, 260, 30, 20, COLORS.fill); // a blue chip below
  p.fill(300, 270, 12, 12, COLORS.right); // a green dot
  const a = analyzeFrame(p.img);
  assert.deepEqual(a.problems, []);
  assert.deepEqual(a.rect, { x: 40, y: 20, w: 320, h: 180 });
});

test('the card page fits a 16:9 picture inside the frame', () => {
  assert.match(CARD_HTML, /aspect-ratio:16\/9/);
  assert.match(CARD_HTML, /width:min\(100vw,calc\(100vh\*16\/9\)\)/);
});

test('a blended row of fill colour just past a stripe is not taken as picture', () => {
  // 2026-12-19, fold 653x280: the row where the page meets the picture's top edge blended
  // to a blue that counted as fill, and bridging to it swallowed the top stripe.
  const p = page();
  p.card(40, 20, 320, 180);
  p.fill(40, 19, 320, 1, COLORS.fill);
  p.fill(40, 200, 320, 1, COLORS.fill);
  const a = analyzeFrame(p.img);
  assert.deepEqual(a.problems, []);
  assert.deepEqual(a.rect, { x: 40, y: 20, w: 320, h: 180 });
});
