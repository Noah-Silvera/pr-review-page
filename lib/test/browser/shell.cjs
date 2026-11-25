const fs = require('fs');
const path = require('path');
const { chromium } = require(process.env.PLAYWRIGHT_CORE);

const [dir, scenario] = process.argv.slice(2);
const ORIGIN = 'http://localhost:9';
const PAGE = `${ORIGIN}/r/acme/shop/7/`;
const API = `${ORIGIN}/api/acme/shop/7`;
const docs = JSON.parse(fs.readFileSync(path.join(dir, 'docs.json'), 'utf8'));
const writes = [];

async function open(browser, width, height) {
  const context = await browser.newContext({ viewport: { width, height } });
  const errors = [];
  let version = 1;
  await context.route(`${ORIGIN}/**`, (route) => {
    const url = new URL(route.request().url());
    const file = (name, type) => route.fulfill({ contentType: type, body: fs.readFileSync(path.join(dir, name), 'utf8') });
    if (url.pathname === '/r/acme/shop/7/') return file('index.html', 'text/html');
    if (url.pathname === '/r/acme/shop/7/review-data.json') return file('review-data.json', 'application/json');
    if (url.pathname === '/api/acme/shop/7/docs') return route.fulfill({ json: { docs, seq: 1 } });
    if (url.pathname === '/api/acme/shop/7/changes') return route.fulfill({ json: { changes: [], seq: 1 } });
    if (url.pathname === '/api/acme/shop/7/write') {
      const ops = route.request().postDataJSON().ops;
      writes.push(...ops);
      return route.fulfill({ json: { results: ops.map((o) => ({ collection: o.collection, id: o.id, version: ++version, deleted: o.op === 'delete' })) } });
    }
    return route.abort();
  });
  const page = await context.newPage();
  page.on('pageerror', (e) => errors.push(e.message));
  return { page, errors };
}

async function go(page, hash) {
  await page.goto(`${PAGE}#${hash}`);
  await page.waitForSelector('.shell');
  await page.waitForFunction(() => document.querySelector('.abar, .ov-row'));
}

const shellClass = (page) => page.$eval('.shell', (e) => e.className);
const scrim = (page) => page.$('.scrim.open').then(Boolean);

const scenarios = {
  async fold(browser) {
    const { page, errors } = await open(browser, 1440, 900);
    const out = {};
    await go(page, 'finding-f1');
    out.start = await shellClass(page);
    await page.click('.side-fold');
    await page.click('.pfold');
    out.folded = await shellClass(page);
    await page.reload();
    await page.waitForSelector('.shell');
    out.afterReload = await shellClass(page);
    await page.click('.lslim');
    await page.click('.rslim');
    out.unfolded = await shellClass(page);
    await page.reload();
    await page.waitForSelector('.shell');
    out.unfoldedAfterReload = await shellClass(page);
    out.errors = errors;
    return out;
  },
  async drawer(browser) {
    const { page, errors } = await open(browser, 1100, 800);
    const out = {};
    await go(page, 'finding-f1');
    out.start = await scrim(page);
    await page.click('.lslim');
    out.opened = { scrim: await scrim(page), expanded: await page.getAttribute('.lslim', 'aria-expanded') };
    await page.keyboard.press('Escape');
    out.afterEscape = await scrim(page);
    await page.click('.lslim');
    await page.mouse.click(1080, 400);
    out.afterScrimClick = await scrim(page);
    await page.click('.lslim');
    await page.click('#side a[href="#commit-1"]');
    await page.waitForFunction(() => location.hash === '#commit-1');
    out.afterRoute = { scrim: await scrim(page), hash: await page.evaluate(() => location.hash) };
    out.errors = errors;
    return out;
  },
  async tiles(browser) {
    const { page, errors } = await open(browser, 1440, 900);
    const out = {};
    await go(page, 'finding-f1');
    const tiles = () => page.$$eval('nav.abar > *', (els) => els.map((e) => `${e.textContent.trim()}${e.disabled ? ' (disabled)' : ''}`));
    const last = () => writes.at(-1);
    const click = async (name) => { await page.click(`nav.abar >> role=button[name="${name}"]`); await page.waitForTimeout(150); };
    out.start = await tiles(page);
    out.lastInMain = await page.$eval('.main', (m) => m.lastElementChild.classList.contains('abar'));
    await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
    out.coversCard = await page.$eval('nav.abar', (bar) => {
      const card = bar.previousElementSibling?.previousElementSibling;
      return !!card && card.getBoundingClientRect().bottom > bar.getBoundingClientRect().top + 1;
    });
    await click('Dismiss');
    out.dismiss = { write: last(), tiles: await tiles(page) };
    await click('Restore');
    out.restore = { write: last(), tiles: await tiles(page) };
    await click('Park');
    out.park = { write: last(), tiles: await tiles(page) };
    await click('Un-park');
    await click('Finalize');
    out.finalize = { write: last(), tiles: await tiles(page) };
    out.errors = errors;
    return out;
  },
  async starters(browser) {
    const { page, errors } = await open(browser, 1440, 900);
    const out = {};
    await go(page, 'finding-f1');
    await page.click('nav.abar >> role=button[name="Ask"]');
    await page.waitForSelector('#fq-f1');
    out.chips = await page.$$eval('.askstart', (els) => els.map((e) => e.textContent));
    await page.click('.askstart >> nth=1');
    await page.waitForFunction(() => document.activeElement?.id === 'fq-f1');
    out.box = await page.$eval('#fq-f1', (q) => q.value);
    out.focused = await page.evaluate(() => document.activeElement.id);
    out.writes = writes.length;
    out.errors = errors;
    return out;
  },
  async phoneAsk(browser) {
    const { page, errors } = await open(browser, 390, 844);
    const out = {};
    await go(page, 'finding-f1');
    out.inlineBox = await page.$('#fq-f1').then(Boolean);
    await page.click('nav.abar >> role=button[name="Ask"]');
    await page.waitForFunction(() => document.activeElement?.id === 'fq-f1');
    out.screen = { hash: await page.evaluate(() => location.hash), title: await page.textContent('.tb-ph .tb-t1'), back: await page.getAttribute('.tb-ph a.icbtn', 'href'), tiles: await page.$('nav.abar').then(Boolean) };
    await page.click('.tb-ph a.icbtn');
    await page.waitForFunction(() => location.hash === '#finding-f1');
    out.backTo = await page.evaluate(() => location.hash);
    const wide = await open(browser, 1440, 900);
    await wide.page.goto(`${PAGE}#finding-f1/ask`);
    await wide.page.waitForSelector('#fq-f1');
    out.wide = { hash: await wide.page.evaluate(() => location.hash), inPanel: await wide.page.$eval('#fq-f1', (q) => !!q.closest('.rslot')) };
    out.errors = [...errors, ...wide.errors];
    return out;
  },
  async commitBar(browser) {
    const out = { errors: [] };
    for (const [width, key] of [[1440, 'dock'], [800, 'inline'], [390, 'phone']]) {
      const { page, errors } = await open(browser, width, 900);
      await go(page, 'commit-1');
      out[key] = await page.$$eval('.pb-a', (els) => els.map((e) => `${e.closest('.pagebar') ? 'pagebar' : 'topbar'} ${e.getAttribute('aria-label')}`));
      const row = () => page.$$eval('nav[aria-label="Commits"] a', (els) => els.map((e) => e.getAttribute('href')));
      out[`${key}Rows`] = { first: await row(), nextLinks: await page.$$eval('.main a[href="#commit-2"]', (els) => els.length) };
      await go(page, 'commit-2');
      out[`${key}Rows`].last = await row();
      out.errors.push(...errors);
    }
    return out;
  },
  async externalBar(browser) {
    const arrows = (page) => page.$$eval('.pb-a', (els) => els.map((e) => e.getAttribute('aria-label')));
    const phone = await open(browser, 390, 844);
    await go(phone.page, 'finding-gh-9');
    const out = { phoneExternal: { arrows: await arrows(phone.page), out: await phone.page.getAttribute('.tb-ph a.tb-gh', 'href') } };
    await go(phone.page, 'finding-f1');
    out.phoneOwn = await arrows(phone.page);
    const wide = await open(browser, 1440, 900);
    await go(wide.page, 'finding-gh-9');
    out.wideExternal = await arrows(wide.page);
    out.errors = [...phone.errors, ...wide.errors];
    return out;
  },
  async phoneReview(browser) {
    const { page, errors } = await open(browser, 360, 780);
    const link = () => page.$eval('.tb-ph .tb-rvp', (a) => { const r = a.getBoundingClientRect(); return { label: a.getAttribute('aria-label'), text: a.textContent, href: a.getAttribute('href'), current: a.getAttribute('aria-current'), tall: r.height >= 24 && r.width >= 24, inside: r.right <= innerWidth }; });
    await go(page, 'finding-f1');
    const out = { onFinding: await link() };
    await page.click('nav.abar >> role=button[name="Dismiss"]');
    await page.waitForTimeout(150);
    out.afterDecision = (await link()).label;
    await page.click('.tb-ph .tb-rvp');
    await page.waitForFunction(() => location.hash === '#review');
    out.onReview = (await link()).current;
    out.errors = errors;
    return out;
  },
};

(async () => {
  const browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
  try {
    process.stdout.write(JSON.stringify(await scenarios[scenario](browser)));
  } finally {
    await browser.close();
  }
})().catch((e) => {
  process.stderr.write(`${e.message.split('\n')[0]}\n`);
  process.exit(1);
});
