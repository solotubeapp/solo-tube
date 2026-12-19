// Video framing check (Quoc, 2026-12-19: "the video must show full 16:9, nothing cut,
// no YouTube UI, no black bands", after crops and side bars slipped through on desktop
// windows and fullscreen).
//
// In the test runs the YouTube embed is replaced by a TEST CARD: the page YouTube would
// show, with a 16:9 picture fitted inside the frame exactly as YouTube fits a 16:9 video
// (contain, centred, black around it). The picture has a coloured stripe on each edge:
//   top RED, right GREEN, bottom YELLOW, left MAGENTA, filled BLUE.
// A screenshot of the app is then measured (analyzeFrame):
//   - every stripe must be there at its full thickness: a missing or thinner stripe means
//     that edge of the video is cut off (cropped, or covered by something opaque);
//   - the visible picture must be 16:9 (not squeezed, stretched or cut);
//   - black bands around the picture (letterbox or side bars inside the player box,
//     where YouTube's own UI would also show) are measured, and fail above `maxBand`.
// The app's own controls and subtitles over the picture are fine: a side needs its stripe
// on most of its length (60 %), with no hidden stretch longer than 35 % of the edge; a
// header or toolbar over the video fails.
//
// Used by the Flutter web matrix (deploy/web-preview/e2e/framing.mjs) and the web app's
// Playwright matrix (web/e2e/framing.spec.ts).

export const STRIPE = 8; // CSS px
export const COLORS = {
  top: [255, 0, 64],
  right: [0, 224, 96],
  bottom: [255, 208, 0],
  left: [224, 0, 224],
  fill: [30, 80, 200],
};

/** The test card page: what the YouTube embed shows in the test runs. */
export const CARD_HTML = `<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"><style>
html,body{margin:0;width:100%;height:100%;background:#000;overflow:hidden}
#c{position:absolute;left:50%;top:50%;transform:translate(-50%,-50%);width:min(100vw,calc(100vh*16/9));aspect-ratio:16/9;background:rgb(${COLORS.fill})}
#c i{position:absolute;display:block}
#t{left:0;right:0;top:0;height:${STRIPE}px;background:rgb(${COLORS.top})}
#r{top:0;bottom:0;right:0;width:${STRIPE}px;background:rgb(${COLORS.right})}
#b{left:0;right:0;bottom:0;height:${STRIPE}px;background:rgb(${COLORS.bottom})}
#l{top:0;bottom:0;left:0;width:${STRIPE}px;background:rgb(${COLORS.left})}
</style></head><body><div id="c"><i id="t"></i><i id="b"></i><i id="l"></i><i id="r"></i></div></body></html>`;

// Classified by hue, not exact colour, so the picture is still found under the app's
// dimming scrim (controls showing) or a translucent overlay. 0 other, 1 fill, 2..5 the
// stripes top/right/bottom/left.
function classify(d, i) {
  const r = d[i], g = d[i + 1], b = d[i + 2];
  const m = Math.max(r, g, b);
  if (m < 30) return 0;
  const rn = r / m, gn = g / m, bn = b / m;
  if (bn === 1 && rn < 0.3 && gn < 0.55) return 1; // fill (30,80,200)
  if (rn === 1 && gn < 0.2 && bn < 0.45) return 2; // top (255,0,64)
  if (gn === 1 && rn < 0.2 && bn < 0.6) return 3; // right (0,224,96)
  if (rn === 1 && gn > 0.65 && gn < 0.95 && bn < 0.2) return 4; // bottom (255,208,0)
  if (rn > 0.8 && bn > 0.8 && gn < 0.2) return 5; // left (224,0,224)
  return 0;
}
const dark = (d, i, lim) => d[i] <= lim && d[i + 1] <= lim && d[i + 2] <= lim;

/**
 * Measures the test card in a screenshot. `img` = {width, height, data (RGBA)}, as
 * pngjs decodes it; `dpr` = device pixels per CSS px. Returns sizes in CSS px:
 *   { found, rect: {x, y, w, h} (the visible picture), aspect,
 *     thickness: {top, right, bottom, left} (stripe found, CSS px),
 *     coverage: {top, ...} (share of the edge where its stripe shows),
 *     longestGap: {top, ...} (longest hidden stretch, share of the edge),
 *     bands: {top, right, bottom, left} (black next to the picture), problems: [string] }
 * `maxBand` (CSS px) is the largest black band allowed; `ignoreBands` lists sides where
 * black is the app's own design (e.g. the app's subtitle area under the video).
 */
export function analyzeFrame(img, { dpr = 1, maxBand = 4, minCoverage = 0.6, maxGap = 0.35, ignoreBands = [] } = {}) {
  const { width: W, height: H, data: d } = img;
  const sides = ['top', 'right', 'bottom', 'left'];
  const kind = new Uint8Array(W * H); // 0 other, 1 fill, 2..5 stripes top/right/bottom/left
  const rowFill = new Uint32Array(H), colFill = new Uint32Array(W);
  for (let y = 0; y < H; y++) {
    for (let x = 0; x < W; x++) {
      const k = classify(d, (y * W + x) * 4);
      if (!k) continue;
      kind[y * W + x] = k;
      if (k === 1) { rowFill[y]++; colFill[x]++; }
    }
  }
  // The picture's fill: the longest run of rows (columns) that are mostly fill. Other
  // things of a similar colour on the page (a blue button) are too small to count.
  // Thin lines of the app's own across the picture (a progress bar) may break a run:
  // gaps up to 12 px are bridged.
  // A sliver of 1-2 px past a gap (a blended row where the picture's edge meets the page)
  // is not part of the run: bridging to it would swallow the stripe in between.
  const longestRun = (arr) => {
    let max = 0; for (const v of arr) if (v > max) max = v;
    const gapMax = 12 * dpr, sliver = Math.ceil(3 * dpr);
    const segs = []; // [from, to] of rows that are mostly fill
    for (let i = 0, s = -1; i <= arr.length; i++) {
      const on = i < arr.length && max > 0 && arr[i] >= max * 0.3;
      if (on && s < 0) s = i;
      if (!on && s >= 0) { segs.push([s, i - 1]); s = -1; }
    }
    let best = [0, -1];
    for (let a = 0; a < segs.length; ) {
      let b = a;
      while (b + 1 < segs.length && segs[b + 1][0] - segs[b][1] - 1 <= gapMax) b++;
      let i = a, j = b;
      while (i < j && segs[i][1] - segs[i][0] + 1 < sliver) i++;
      while (j > i && segs[j][1] - segs[j][0] + 1 < sliver) j--;
      if (segs[j][1] - segs[i][0] > best[1] - best[0]) best = [segs[i][0], segs[j][1]];
      a = b + 1;
    }
    return { from: best[0], to: best[1], max };
  };
  const rr = longestRun(rowFill), cr = longestRun(colFill);
  if (rr.to - rr.from < 20 || cr.to - cr.from < 40) return { found: false, problems: ['the video picture is not on screen'] };
  const problems = [];
  const want = STRIPE * dpr;
  // Each stripe, measured outward from the fill's edge at samples along the edge:
  // coverage = share of samples where it shows; thickness = its usual (median) width
  // where it shows. An overlay hides it in places; a crop thins or removes it everywhere.
  const runFrom = (x, y, dx, dy, k) => {
    // A few px of blend between fill and stripe may come first (scaled platform views).
    let n = 0, skipped = 0;
    while (x >= 0 && y >= 0 && x < W && y < H && n < want * 3) {
      if (kind[y * W + x] === k) n++;
      else if (n === 0 && skipped < Math.ceil(2 * dpr) + 1) skipped++;
      else break;
      x += dx; y += dy;
    }
    return n ? n + skipped : 0;
  };
  const thickness = {}, coverage = {}, outer = {}, longestGap = {};
  const measureSide = (side, k, from, to, at) => {
    const runs = []; let samples = 0, gap = 0, maxGap = 0;
    for (let p = from + 2; p <= to - 2; p += 3) {
      samples++;
      const n = at(p, k);
      if (n > 0) { runs.push(n); gap = 0; } else if (++gap > maxGap) maxGap = gap;
    }
    runs.sort((a, b) => a - b);
    coverage[side] = samples ? runs.length / samples : 0;
    longestGap[side] = samples ? maxGap / samples : 1;
    const med = runs.length ? runs[runs.length >> 1] : 0;
    thickness[side] = Math.round((med / dpr) * 10) / 10;
    outer[side] = med;
  };
  measureSide('top', 2, cr.from, cr.to, (p, k) => runFrom(p, rr.from - 1, 0, -1, k));
  measureSide('bottom', 4, cr.from, cr.to, (p, k) => runFrom(p, rr.to + 1, 0, 1, k));
  measureSide('left', 5, rr.from, rr.to, (p, k) => runFrom(cr.from - 1, p, -1, 0, k));
  measureSide('right', 3, rr.from, rr.to, (p, k) => runFrom(cr.to + 1, p, 1, 0, k));
  for (const s of sides) {
    if (coverage[s] < minCoverage || longestGap[s] > maxGap) problems.push(`${s} edge of the video is cut off or covered (its stripe shows on ${Math.round(coverage[s] * 100)}% of the edge, longest hidden part ${Math.round(longestGap[s] * 100)}%)`);
    else if (thickness[s] < STRIPE - 1.01) problems.push(`${s} edge of the video is cut off by ${(STRIPE - thickness[s]).toFixed(1)} px`);
  }
  const x0 = cr.from - outer.left, x1 = cr.to + outer.right, y0 = rr.from - outer.top, y1 = rr.to + outer.bottom;
  const w = x1 - x0 + 1, h = y1 - y0 + 1;
  const aspect = w / h;
  if (Math.abs(aspect / (16 / 9) - 1) > 0.015) problems.push(`the visible picture is ${(w / dpr).toFixed(0)}x${(h / dpr).toFixed(0)} (aspect ${aspect.toFixed(3)}), not 16:9 (1.778)`);
  // Black bands: rows above/below (cols left/right) of the picture, along its length,
  // that are black for >= 90% of the length.
  const isBlackRow = (y, lim) => { let b = 0; for (let x = x0; x <= x1; x++) if (dark(d, (y * W + x) * 4, lim)) b++; return b / w >= 0.9; };
  const isBlackCol = (x, lim) => { let b = 0; for (let y = y0; y <= y1; y++) if (dark(d, (y * W + x) * 4, lim)) b++; return b / h >= 0.9; };
  // The picture's blurred outer edge (a few dim px) is part of the band, not a stop.
  const blend = Math.ceil(2 * dpr);
  const band = (from, step, end, test) => {
    let n = 0;
    for (let p = from; p !== end; p += step) {
      if (test(p, 10)) n++;
      else if (n < blend && test(p, 180)) n++;
      else break;
    }
    return n;
  };
  const bands = {
    top: band(y0 - 1, -1, -1, isBlackRow),
    bottom: band(y1 + 1, 1, H, isBlackRow),
    left: band(x0 - 1, -1, -1, isBlackCol),
    right: band(x1 + 1, 1, W, isBlackCol),
  };
  for (const s of sides) {
    bands[s] = Math.round((bands[s] / dpr) * 10) / 10;
    if (bands[s] > maxBand && !ignoreBands.includes(s)) problems.push(`black band ${bands[s]} px at the ${s} of the video`);
  }
  return {
    found: true,
    rect: { x: x0 / dpr, y: y0 / dpr, w: w / dpr, h: h / dpr },
    aspect: Math.round(aspect * 1000) / 1000,
    thickness, coverage, longestGap, bands, problems,
  };
}
