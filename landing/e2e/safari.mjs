// Real desktop Safari (safaridriver on a macOS runner): the landing pages a learner opens
// first, checked the way a person would see them. Playwright's WebKit is close to Safari
// but not the same browser, so this runs alongside the Playwright projects.
// Usage: node e2e/safari.mjs <baseUrl> <shotsDir>   (needs `npm i selenium-webdriver`)
import { mkdirSync, writeFileSync } from 'node:fs';
import { Builder, By, until } from 'selenium-webdriver';

const [base = 'https://solotube-landing.web.app', dir = 'e2e-shots'] = process.argv.slice(2);
mkdirSync(dir, { recursive: true });
const failures = [];
const check = (ok, what) => {
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}`);
  if (!ok) failures.push(what);
};

const driver = await new Builder().forBrowser('safari').build();
try {
  await driver.manage().window().setRect({ width: 1440, height: 900, x: 0, y: 0 });
  for (const [path, h1] of [['/', 'Learn English from videos'], ['/vi', 'Học tiếng Anh'], ['/privacy', ''], ['/terms', '']]) {
    await driver.get(base + path);
    const head = await driver.wait(until.elementLocated(By.css('h1')), 20_000);
    check((await head.getText()).includes(h1), `${path}: heading "${h1 || '(any)'}"`);
    const [sw, vw] = await driver.executeScript('return [document.documentElement.scrollWidth, document.documentElement.clientWidth]');
    check(sw <= vw, `${path}: no sideways scroll (${sw} <= ${vw})`);
    const name = path === '/' ? 'en' : path.slice(1);
    const height = await driver.executeScript('return document.documentElement.scrollHeight');
    for (let y = 0, i = 0; y < height && i < 8; y += 860, i++) {
      await driver.executeScript(`window.scrollTo(0, ${y})`);
      await driver.sleep(400);
      writeFileSync(`${dir}/desktop-safari-real--${name}-${i}.png`, await driver.takeScreenshot(), 'base64');
    }
  }
  // Theme toggle and FAQ on the English page.
  await driver.get(base + '/');
  await driver.findElement(By.css('button[aria-label="Switch to light mode"]')).click();
  check(await driver.executeScript("return document.documentElement.classList.contains('t-light')"), 'theme toggle → light');
  await driver.navigate().refresh();
  check(await driver.executeScript("return document.documentElement.classList.contains('t-light')"), 'light theme kept after reload');
  writeFileSync(`${dir}/desktop-safari-real--en-light-0.png`, await driver.takeScreenshot(), 'base64');
  await driver.findElement(By.css('button[aria-label="Switch to dark mode"]')).click();
  const second = (await driver.findElements(By.css('#faq details')))[1];
  await driver.executeScript('arguments[0].scrollIntoView({block:"center"})', second);
  await second.findElement(By.css('summary')).click();
  check((await second.getAttribute('open')) !== null, 'FAQ answer opens');
  const six = await driver.findElement(By.css('#pricing input[type=radio][value="6 months"]'));
  await driver.executeScript('arguments[0].click()', six);
  check(await six.isSelected(), 'pricing: 6-month plan selectable');
  // Anchors land below the sticky header (scroll-padding), also from a legal page.
  const gap = (sel) =>
    driver.executeScript(
      `return Math.round(document.querySelector('${sel}').getBoundingClientRect().top - document.querySelector('header').getBoundingClientRect().bottom)`,
    );
  await driver.executeScript("document.querySelector('a[href=\"#download\"]').click()");
  await driver.sleep(1500);
  check((await gap('#download')) >= -1, 'hero "Notify me" shows the whole download card');
  check(
    (await driver.executeScript('return document.activeElement && document.activeElement.id')) === 'download-email',
    'hero "Notify me" leaves the cursor in the download email field',
  );
  await driver.get(base + '/privacy');
  await driver.findElement(By.css('header nav a[href="/#pricing"]')).click();
  await driver.wait(until.urlContains('/#pricing'), 10_000);
  await driver.sleep(1500);
  check((await gap('#pricing')) >= -1, 'Pricing link on a legal page lands on the section');
  writeFileSync(`${dir}/desktop-safari-real--privacy-to-pricing.png`, await driver.takeScreenshot(), 'base64');
} finally {
  await driver.quit();
}
if (failures.length) {
  console.error(`${failures.length} Safari check(s) failed`);
  process.exit(1);
}
