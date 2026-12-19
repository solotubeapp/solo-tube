// Real desktop Safari (safaridriver on a macOS runner): the web app's pages checked the way
// a learner sees them. Playwright's WebKit (with the fake YouTube player) covers playback,
// captions and the word card; this covers what only the real browser can show: layout,
// fonts, the cascade, storage and the theme. YouTube itself may refuse CI runners (bot
// check), so the video area is not judged here.
// Usage: node e2e/safari.mjs <baseUrl> <shotsDir>   (needs `npm i selenium-webdriver`)
import { mkdirSync, writeFileSync } from 'node:fs';
import { Builder, By, until } from 'selenium-webdriver';

const [base = 'https://solotube-web.web.app', dir = 'e2e-shots'] = process.argv.slice(2);
mkdirSync(dir, { recursive: true });
const failures = [];
const check = (ok, what) => {
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}`);
  if (!ok) failures.push(what);
};

const PAGES = [
  ['/', 'home'],
  ['/vi', 'home-vi'],
  ['/watch/FbSNfj2S6Pw', 'watch'],
  ['/search?q=productivity', 'search'],
  ['/channel/UCBJycsmduvYEL83R_U4JriQ', 'channel'],
  ['/clips', 'clips'],
  ['/words', 'words'],
  ['/words/dictation', 'dictation'],
  ['/premium', 'premium'],
  ['/library', 'library'],
  ['/history', 'history'],
  ['/settings', 'settings'],
];

const driver = await new Builder().forBrowser('safari').build();
try {
  await driver.manage().window().setRect({ width: 1440, height: 900, x: 0, y: 0 });
  // A learner with saved words and a watched video, so the pages show real content.
  await driver.get(base + '/settings');
  await driver.executeScript(`
    const now = Date.now(), day = 86400000;
    localStorage.setItem('solotube.learner.v1', JSON.stringify({
      settings: { level: 'B1', levelPicked: true, showEn: true, showVi: true, rate: 1, autoPause: false, followAlong: true, autoplay: false },
      words: [
        { lemma: 'resource', word: 'resources', videoId: 'cRDgnLa42PQ', t: 26, en: 'Singapore has no natural resources', vi: 'Singapore không có tài nguyên', savedAt: now - day },
        { lemma: 'location', word: 'location', videoId: 'cRDgnLa42PQ', t: 33, en: 'It has a great location', vi: 'Nó có vị trí tuyệt vời', savedAt: now - 2 * day },
      ],
      progress: { FbSNfj2S6Pw: { t: 42, dur: 600, at: now - 3600000 } },
      savedVideos: ['FbSNfj2S6Pw'],
    }));`);
  for (const [path, name] of PAGES) {
    await driver.get(base + path);
    await driver.wait(until.elementLocated(By.css('main')), 20_000);
    await driver.sleep(1500);
    const errorsShown = await driver.executeScript("return document.body.innerText.includes('Application error')");
    check(!errorsShown, `${path}: no application error`);
    const [sw, vw] = await driver.executeScript('return [document.documentElement.scrollWidth, document.documentElement.clientWidth]');
    check(sw <= vw, `${path}: no sideways scroll (${sw} <= ${vw})`);
    const height = await driver.executeScript('return document.documentElement.scrollHeight');
    for (let y = 0, i = 0; y < height && i < 4; y += 860, i++) {
      await driver.executeScript(`window.scrollTo(0, ${y})`);
      await driver.sleep(300);
      writeFileSync(`${dir}/desktop-safari-real--${name}-${i}.png`, await driver.takeScreenshot(), 'base64');
    }
  }

  // Words: the saved words are listed.
  await driver.get(base + '/words');
  await driver.wait(until.elementLocated(By.css('main')), 20_000);
  await driver.sleep(1500);
  const words = await driver.findElement(By.css('main')).getText();
  check(/location/i.test(words) && /resource/i.test(words), 'Words lists the saved words');

  // History: the watched video is there.
  await driver.get(base + '/history');
  await driver.sleep(1500);
  check(/productiv/i.test(await driver.findElement(By.css('main')).getText()), 'History shows the watched video');

  // Watch: the Transcript tab (side column on desktop) lists the subtitle lines.
  await driver.get(base + '/watch/FbSNfj2S6Pw');
  await driver.sleep(2500);
  await driver.findElement(By.xpath("//*[@role='tab'][contains(., 'Transcript')]")).click();
  await driver.sleep(500);
  writeFileSync(`${dir}/desktop-safari-real--watch-transcript.png`, await driver.takeScreenshot(), 'base64');
  check(/the truth/i.test(await driver.executeScript('return document.body.innerText')), 'Watch page shows the subtitles');

  // Settings: the theme switch works and is kept after a reload.
  await driver.get(base + '/settings');
  await driver.sleep(1000);
  const light = await driver.findElement(By.xpath("//*[@role='radio'][contains(., 'Light')]"));
  await light.click();
  check(await driver.executeScript("return document.documentElement.classList.contains('t-light')"), 'theme → light');
  await driver.navigate().refresh();
  await driver.sleep(1000);
  check(await driver.executeScript("return document.documentElement.classList.contains('t-light')"), 'light theme kept after reload');
  writeFileSync(`${dir}/desktop-safari-real--settings-light.png`, await driver.takeScreenshot(), 'base64');
  await driver.get(base + '/');
  await driver.sleep(1500);
  writeFileSync(`${dir}/desktop-safari-real--home-light.png`, await driver.takeScreenshot(), 'base64');
} finally {
  await driver.quit();
}
if (failures.length) {
  console.error(`${failures.length} Safari check(s) failed`);
  process.exit(1);
}
