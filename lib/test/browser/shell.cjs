const fs = require('fs');
const path = require('path');
const { chromium } = require(process.env.PLAYWRIGHT_CORE);

const [dir, scenario] = process.argv.slice(2);
const ORIGIN = 'http://localhost:9';
const PAGE = `${ORIGIN}/r/acme/shop/7/`;
const API = `${ORIGIN}/api/acme/shop/7`;
const docs = JSON.parse(fs.readFileSync(path.join(dir, 'docs.json'), 'utf8'));
const writes = [];

async function open(browser, width, height, { held, clipboard, extra = [], data, mobile, touch, files = {}, fetched = [], scheme, noHighlighter, noShared, loaded = [] } = {}) {
  const context = await browser.newContext({ viewport: { width, height }, ...(scheme ? { colorScheme: scheme } : {}), permissions: clipboard ? ['clipboard-read', 'clipboard-write'] : [], ...(mobile ? { isMobile: true, hasTouch: true, deviceScaleFactor: 3 } : {}), ...(touch ? { hasTouch: true, deviceScaleFactor: 2 } : {}) });
  const errors = [];
  let version = 1;
  await context.route(`${ORIGIN}/**`, async (route) => {
    const url = new URL(route.request().url());
    const file = (name, type) => route.fulfill({ contentType: type, body: fs.readFileSync(path.join(dir, name), 'utf8') });
    if (url.pathname === '/r/acme/shop/7/') return file('index.html', 'text/html');
    if (/^\/(a|r\/acme\/shop\/7)\/shiki-[0-9a-f]{16}\.js$/.test(url.pathname)) {
      loaded.push(url.pathname);
      if (noHighlighter || (noShared && url.pathname.startsWith('/a/'))) return route.fulfill({ status: 404, body: '' });
      return route.fulfill({ contentType: 'text/javascript', body: fs.readFileSync(path.join(__dirname, '..', '..', 'page', 'lazy', 'shiki.js'), 'utf8') });
    }
    if (url.pathname === '/r/acme/shop/7/review-data.json') return data ? route.fulfill({ json: data(JSON.parse(fs.readFileSync(path.join(dir, 'review-data.json'), 'utf8'))) }) : file('review-data.json', 'application/json');
    const served = files[url.pathname.split('/').pop()];
    if (url.pathname.startsWith('/r/acme/shop/7/rel-') && served) { fetched.push(url.pathname.split('/').pop()); return route.fulfill(served); }
    if (url.pathname === '/api/acme/shop/7/docs') { await held; return route.fulfill({ json: { docs: [...docs, ...extra], seq: 1 } }); }
    if (url.pathname === '/api/acme/shop/7/changes') return route.fulfill({ json: { changes: [], seq: 1 } });
    if (url.pathname === '/api/acme/shop/7/write') {
      const ops = route.request().postDataJSON().ops;
      writes.push(...ops);
      return route.fulfill({ json: { results: ops.map((o) => ({ collection: o.collection, id: o.id, version: ++version, deleted: o.op === 'delete' })) } });
    }
    return route.abort();
  });
  await context.route((url) => url.origin !== ORIGIN, (route) => route.abort());
  const page = await context.newPage();
  page.on('pageerror', (e) => errors.push(e.message));
  return { page, errors };
}

async function go(page, hash) {
  await page.goto(`${PAGE}#${hash}`);
  await page.waitForSelector('.shell');
  await page.waitForFunction(() => document.querySelector('.abar, .cbar'));
}

const relPage = (page) => page.evaluate(() => {
  const norm = (t) => t.replace(/\s+/g, ' ').trim();
  const q = (sel) => document.querySelector(sel);
  return { hash: location.hash, title: q('.rvp-t1') && norm(q('.rvp-t1').innerText), count: q('.rvp-t2') && norm(q('.rvp-t2').textContent), back: !!document.getElementById('rel-back'),
    chrome: [!!q('.fp-h1'), !!q('.fp-tabs'), !!q('.code-head')], panes: [...document.querySelectorAll('.rv-pane')].map((p) => {
      const body = p.querySelector('.rv-body'), row = body.querySelector('tr.focus'), b = body.getBoundingClientRect(), r = row && row.getBoundingClientRect();
      return { head: norm(p.querySelector('.rv-ph').textContent), h: Math.round(b.height), visible: !!r && r.top >= b.top && r.bottom <= b.bottom };
    }), arrow: q('.rv-mid') && norm(q('.rv-mid').textContent), history: history.length, errorsOnScreen: !!q('.banner[role=alert]') };
});

const focusShown = (page, sel = '.rv-body') => page.waitForFunction((q) => {
  const bodies = [...document.querySelectorAll(q)];
  return bodies.length > 0 && bodies.every((b) => { const r = b.querySelector('tr.focus')?.getBoundingClientRect(), p = b.getBoundingClientRect(); return r && r.top >= p.top && r.bottom <= p.bottom; });
}, sel);

const viewedWrites = () => writes.filter((w) => w.collection === 'viewed');
const chips = async (page) => {
  if (await page.$eval('.cbar', (b) => getComputedStyle(b).display !== 'none')) {
    await page.click('.cbar');
    await page.waitForSelector('#side.open');
  }
  return page.$$eval('#side a.side-c', (rows) => rows.map((r) => { const c = r.querySelector('.ychip'); return c && { text: c.firstChild.nextSibling.textContent, cls: c.className }; }));
};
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
    await page.goto(`${PAGE}#finding-f1?panel=ask&ask=new`);
    await page.waitForSelector('#fq-f1');
    out.fromWide = { hash: await page.evaluate(() => location.hash), title: await page.textContent('.tb-ph .tb-t1') };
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
  async read(browser) {
    const out = { errors: [] };
    let release;
    const held = await open(browser, 1440, 900, { held: new Promise((r) => { release = r; }) });
    await held.page.goto(`${PAGE}#review`);
    await held.page.waitForTimeout(400);
    out.beforeDocs = { chips: await held.page.$$eval('.ychip', (els) => els.length), eyes: await held.page.$$eval('.yeye', (els) => els.length) };
    release();
    out.errors.push(...held.errors);
    for (const [width, key] of [[1440, 'wide'], [390, 'phone']]) {
      const { page, errors } = await open(browser, width, 900);
      await go(page, 'review');
      const r = { chips: await chips(page) };
      await go(page, 'commit-1');
      r.files = await page.$$eval('section.ov h2', (els) => els.map((e) => e.textContent).find((t) => t.startsWith('Files')));
      r.eyes = await page.$$eval('.ov-list .yeye', (els) => els.map((x) => [x.className, x.closest('.ov-frow, .ov-row').querySelector('.ygen')?.textContent ?? null]));
      out[key] = r;
      out.errors.push(...errors);
    }
    const { page, errors } = await open(browser, 1440, 900);
    await go(page, 'commit-1');
    out.bulkLabel = await page.textContent('.ov-head .btn.you');
    await page.click('.ov-head .btn.you');
    await page.waitForFunction(() => document.querySelector('nav.abar button[aria-label="Read, mark unread"]'));
    out.bulkWrites = viewedWrites().map((w) => [w.op, w.data?.path, w.data?.commit]);
    out.tile = await page.textContent('nav.abar button[aria-label="Read, mark unread"]');
    out.files = await page.$$eval('section.ov h2', (els) => els.map((e) => e.textContent).find((t) => t.startsWith('Files')));
    await go(page, 'review');
    out.chipsAfter = await chips(page);
    await go(page, 'commit-1');
    await page.click('nav.abar button[aria-label="Read, mark unread"]');
    await page.waitForFunction(() => !document.querySelector('nav.abar button[aria-label="Read, mark unread"]'));
    out.unread = { write: viewedWrites().slice(1).map((w) => [w.op, w.id === viewedWrites()[0].id]), tile: await page.textContent('nav.abar >> role=button[name="Mark read"]') };
    out.errors.push(...errors);
    return out;
  },
  async approve(browser) {
    const { page, errors } = await open(browser, 1440, 900, { clipboard: true });
    const pick = async (name) => { await page.click(`.send-seg >> role=button[name="${name}"]`); await page.waitForTimeout(150); };
    const state = () => page.evaluate(() => ({ warn: document.querySelector('.approve-warn .aw-h')?.textContent ?? null, open: document.querySelector('.approve-warn a')?.getAttribute('href') ?? null, post: document.querySelector('.sbtn.post')?.textContent ?? null }));
    const copy = async () => { await page.click('.sbtn.post'); await page.waitForTimeout(200); return page.evaluate(() => navigator.clipboard.readText()); };
    await go(page, 'review');
    await pick('Approve');
    const out = { approve: await state() };
    out.anywayPrompt = await copy();
    await pick('Comment');
    out.comment = await state();
    await pick('Block');
    out.block = await state();
    for (const n of [1, 2]) {
      await go(page, `commit-${n}`);
      await page.click('.ov-head .btn.you');
      await page.waitForFunction(() => !document.querySelector('.ov-head .btn.you'));
    }
    await go(page, 'review');
    await pick('Approve');
    out.allRead = await state();
    out.postPrompt = await copy();
    out.errors = errors;
    return out;
  },
  async changed(browser) {
    const commits = [{ sha: 'c1', title: 'Charge once' }, { sha: 'c2', title: 'Log the charge' }];
    const extra = [
      { collection: 'pushes', id: 'log', version: 1, data: { pushes: [{ at: '2026-01-02T00:00:00Z', before: 'h0', head: 'c2', kind: 'force_push', n: 2, source: 'timeline', commits,
        changes: [{ sha: 'c1', from: 'c0', kind: 'rewritten', plus: 1, minus: 0, title: 'Charge once' }, { sha: 'c2', from: 'c2', kind: 'unchanged', plus: 0, minus: 0, title: 'Log the charge' }] }] } },
      { collection: 'viewed', id: 'old-app', version: 1, data: { path: 'app.rb', commit: 'c0', at: '2026-01-01T00:00:00Z' } },
    ];
    const tags = (page) => page.evaluate(() => ({
      row: document.querySelector('#side a.side-c[href="#commit-1"] .side-changed')?.textContent ?? null,
      list: [...document.querySelectorAll('.ov-list .ychg')].map((e) => e.textContent),
      head: document.querySelector('.code-head .ychg')?.textContent ?? null,
    }));
    const wide = await open(browser, 1440, 900, { extra });
    await go(wide.page, 'review');
    const out = { review: await tags(wide.page) };
    await go(wide.page, 'commit-1');
    await wide.page.click('#cf-0');
    out.commit = await tags(wide.page);
    out.panelViewed = await wide.page.$('#c-panel label:has-text("Viewed")').then(Boolean);
    await wide.page.click('.ov-frow:has(#cf-0) button.yeye');
    await wide.page.waitForFunction(() => !document.querySelector('.ychg'));
    out.ticked = { ...(await tags(wide.page)), write: viewedWrites().map((w) => [w.op, w.data?.path, w.data?.commit]) };
    await go(wide.page, 'review');
    out.reviewTicked = await tags(wide.page);
    const phone = await open(browser, 390, 844, { extra });
    await phone.page.goto(`${PAGE}#commit-1/file-1`);
    await phone.page.waitForSelector('.code-head .ychg');
    out.phone = await tags(phone.page);
    await phone.page.check('.code-head label:has-text("Viewed") input');
    await phone.page.waitForFunction(() => !document.querySelector('.ychg'));
    out.phoneTicked = await tags(phone.page);
    out.errors = [...wide.errors, ...phone.errors];
    return out;
  },

  async newChips(browser) {
    const patch = (...rows) => `@@ -0,0 +1,${rows.length} @@\n${rows.join('\n')}`;
    const file = (path, ...rows) => ({ path, status: 'added', patch: patch(...rows), blob: null });
    const now = (sha, title, message, ...files) => ({ sha, title, message, author: 'me', files, verdict: null });
    const was = (c, message) => ({ sha: c.sha, title: c.title, ...(message === undefined ? {} : { message }) });
    const base = {
      big: now('b1b1b1b1', 'Big', 'Big', file('big.rb', '+x1', '+x2', '+x3', '+x4')),
      keep: now('k1k1k1k1', 'Keep', 'Keep', file('k.rb', '+k')),
      order: now('o1o1o1o1', 'Order', 'Order', file('o.rb', '+o1', '+o2')),
      word: now('w1w1w1w1', 'Reword', 'Reword\n\nold', file('w.rb', '+w')),
      edit: now('e1e1e1e1', 'Edit', 'Edit', file('e.rb', '+one', '+two'), file('g.rb', '+g')),
      legacy: now('l1l1l1l1', 'Legacy', 'Legacy', file('l.rb', '+l')),
    };
    const current = [
      now('s2s2s2s2', 'Part one', 'Part one', file('big.rb', '+x1')),
      now('k1k1k1k1', 'Keep', 'Keep', file('k.rb', '+k')),
      now('o2o2o2o2', 'Order', 'Order', file('o.rb', '+o1', '+o2')),
      now('w2w2w2w2', 'Reword', 'Reword\n\nnew', file('w.rb', '+w')),
      now('e2e2e2e2', 'Edit', 'Edit', file('e.rb', '+one', '-two', '+three'), file('g.rb', '+g')),
      now('l2l2l2l2', 'Legacy', 'Legacy reworded', file('l.rb', '+l')),
      now('n2n2n2n2', 'Brand new', 'Brand new', file('big.rb', '+x1', '+fresh', '+fresher')),
    ];
    const first = [base.big, base.keep, base.order, base.word, base.edit, base.legacy];
    const pcommit = first.map((c) => ({ collection: 'pcommit', id: c.sha, version: 1, data: { sha: c.sha, title: c.title, author: 'me', files: c.files.map(({ path: p, patch: t }) => ({ path: p, patch: t })) } }));
    const log = { pushes: [
      { n: 1, head: 'aaaaaaaaaa01', before: null, at: '2026-01-01T00:00:00Z', kind: 'opened', source: 'seen', commits: first.map((c) => was(c, c === base.legacy ? undefined : c.message)), changes: [] },
      { n: 2, head: 'bbbbbbbbbb02', before: 'aaaaaaaaaa01', at: '2026-01-02T00:00:00Z', kind: 'force_push', source: 'timeline', commits: current.map((c) => was(c, c.message)), changes: [] },
    ] };
    const extra = [{ collection: 'pushes', id: 'log', version: 1, data: log }, ...pcommit];
    const { page, errors } = await open(browser, 1440, 900, { extra, data: (d) => { d.commits = current; return d; } });
    await go(page, 'review');
    const out = { errors };
    out.rows = await page.$$eval('#side a.side-c', (rows) => rows.map((r) => ({ title: r.querySelector('.tt').firstChild.textContent, chips: [...r.querySelectorAll('.side-chip')].map((c) => c.textContent) })));
    return out;
  },
  async longPaths(browser) {
    const long = ['app/components/layouts/checkouts/step_component/step_component.html.erb', 'app/extensions/models/spree/product_extension.rb', 'Gemfile'];
    const patch = '@@ -0,0 +1,4 @@\n+a\n+b\n+target\n+c';
    const clone = (id, source, file, line) => {
      const base = docs.find((d) => d.collection === 'findings' && d.data.source === source).data;
      return { collection: 'findings', id, version: 1, data: { ...base, id, file, line, commit: 'c1' } };
    };
    const extra = [clone('f2', 'claude', long[0], 3), clone('gh-10', 'github', long[1], 2)];
    const { page, errors } = await open(browser, 1440, 900, { extra, data: (d) => {
      d.commits[0].files.push(...long.map((p) => ({ path: p, status: 'added', patch, blob: null })));
      return d;
    } });
    const leaks = () => page.evaluate((paths) => {
      const needles = paths.flatMap((p) => { const parts = p.split('/'); return parts.map((_, i) => parts.slice(0, i + 1).join('/') + (i + 1 < parts.length ? '/' : '')).filter((n) => n.includes('/')); });
      const found = [];
      const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      for (let n = walker.nextNode(); n; n = walker.nextNode()) {
        const el = n.parentElement;
        if (!n.textContent.trim() || el.closest('.pathv, script, style, textarea, .code-scroll') || !el.getClientRects().length) continue;
        const hit = needles.find((x) => n.textContent.includes(x));
        if (hit) found.push({ text: n.textContent.trim().slice(0, 100), hit, tag: `${el.tagName.toLowerCase()}.${el.className}` });
      }
      return found;
    }, long);
    const overflow = () => page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth);
    const out = { views: {} };
    for (const [width, height] of [[1440, 900], [390, 844]]) {
      await page.setViewportSize({ width, height });
      for (const hash of ['review', 'commit-1', 'commit-1/file-3', 'commit-1/file-4', 'finding-f2', 'finding-gh-10', 'finding-f1']) {
        await page.goto(`${PAGE}#${hash}`);
        await page.waitForSelector('.shell');
        await page.waitForTimeout(300);
        out.views[`${width} ${hash}`] = { leaks: await leaks(), fits: await overflow() };
      }
    }
    out.errors = errors;
    return out;
  },

  async eye(browser) {
    const { page, errors } = await open(browser, 1440, 900);
    await go(page, 'commit-1');
    const eye = '.ov-frow:has(#cf-0) button.yeye';
    const before = writes.length;
    const state = () => page.$eval(eye, (b) => ({ pressed: b.getAttribute('aria-pressed'), label: b.getAttribute('aria-label'), cls: b.className }));
    const out = { start: await state() };
    await page.click(eye);
    await page.waitForFunction((s) => document.querySelector(s).getAttribute('aria-pressed') === 'true', eye);
    out.on = { ...(await state()), current: await page.$eval('#cf-0', (b) => b.getAttribute('aria-current')) };
    out.codeWhileViewed = await page.$$eval('#c-panel .code-scroll td.src', (td) => td.length);
    await page.click(eye);
    await page.waitForFunction((s) => document.querySelector(s).getAttribute('aria-pressed') === 'false', eye);
    out.off = await state();
    out.writes = writes.slice(before).filter((w) => w.collection === 'viewed').map((w) => [w.op, w.data?.path ?? null]);
    out.errors = errors;
    return out;
  },
  async commitFind(browser) {
    const more = ['app/models/order.rb', 'app/models/line_item.rb', 'app/views/orders/show.html.erb', 'spec/models/order_spec.rb', 'config/routes.rb', 'lib/tasks/orders.rake'];
    const { page, errors } = await open(browser, 1440, 900, { data: (d) => {
      d.commits[0].files.push(...more.map((p) => ({ path: p, status: 'added', patch: '@@ -0,0 +1 @@\n+x', blob: null })));
      return d;
    } });
    const files = () => page.$$eval('.ov-row[id^="cf-"]', (b) => b.map((x) => x.title));
    const out = {};
    await go(page, 'commit-1');
    out.start = (await files()).length;
    await page.click('.ov-find');
    await page.keyboard.type('ordsh');
    out.typed = { files: await files(), ids: await page.$$eval('.ov-row[id^="cf-"]', (b) => b.map((x) => x.id)), focused: await page.evaluate(() => document.activeElement.className), heading: await page.$$eval('section.ov h2', (els) => els.map((e) => e.textContent).find((t) => t.startsWith('Files'))) };
    await page.fill('.ov-find', 'zzz');
    out.none = { files: await files(), note: await page.textContent('.ov-none') };
    await page.fill('.ov-find', '');
    out.cleared = (await files()).length;
    await go(page, 'commit-2');
    out.fewFiles = await page.$('.ov-find').then(Boolean);
    out.errors = errors;
    return out;
  },
  async foldShare(browser) {
    const { page, errors } = await open(browser, 1440, 900);
    await go(page, 'commit-1');
    await page.click('#cf-0');
    await page.waitForSelector('#c-panel');
    const widths = () => page.evaluate(() => ({ left: Math.round(document.getElementById('side')?.getBoundingClientRect().width || 0), right: Math.round(document.getElementById('c-panel').getBoundingClientRect().width), main: Math.round(document.querySelector('.body > .main').getBoundingClientRect().width) }));
    const out = { start: await widths() };
    await page.click('.side-fold');
    out.folded = await widths();
    await page.click('.lslim');
    out.unfolded = await widths();
    out.errors = errors;
    return out;
  },
  async resize(browser) {
    const { page, errors } = await open(browser, 1440, 900);
    await go(page, 'commit-1');
    await page.click('#cf-0');
    await page.waitForSelector('#c-panel');
    const widths = () => page.evaluate(() => ({ left: Math.round(document.getElementById('side').getBoundingClientRect().width), right: Math.round(document.getElementById('c-panel').getBoundingClientRect().width), main: Math.round(document.querySelector('.body > .main').getBoundingClientRect().width) }));
    const at = (sel) => page.$eval(sel, (g) => { const r = g.getBoundingClientRect(); return { x: r.left, y: r.top + r.height / 2 }; });
    const drag = async (sel, dx) => {
      const b = await at(sel);
      await page.mouse.move(b.x, b.y);
      await page.mouse.down();
      await page.mouse.move(b.x + dx / 2, b.y);
      await page.mouse.move(b.x + dx, b.y);
      await page.mouse.up();
    };
    const out = { start: await widths(), grips: await page.$$eval('.grip', (g) => g.map((x) => [x.className, x.getAttribute('role'), x.getAttribute('aria-valuenow')])) };
    await drag('.lgrip', 100);
    await drag('.rgrip', -150);
    out.dragged = await widths();
    await page.reload();
    await page.waitForSelector('#c-panel');
    out.reloaded = await widths();
    await drag('.rgrip', -2000);
    out.clamped = await widths();
    await page.focus('.lgrip');
    await page.keyboard.press('ArrowLeft');
    out.key = await widths();
    for (const sel of ['.lgrip', '.rgrip']) { const b = await at(sel); await page.mouse.dblclick(b.x, b.y); }
    out.reset = await widths();
    out.wrap = await page.$('#c-panel label:has-text("Wrap long lines")').then(Boolean);
    await page.check('#c-panel label:has-text("Wrap long lines") input');
    out.wrapped = await page.$eval('.shell', (x) => x.classList.contains('wrap-lines'));
    await page.setViewportSize({ width: 1100, height: 900 });
    await page.waitForTimeout(200);
    out.mid = await page.$$eval('.grip', (g) => g.filter((x) => getComputedStyle(x).display !== 'none').map((x) => x.className));
    await page.setViewportSize({ width: 800, height: 900 });
    await page.waitForTimeout(200);
    out.narrow = await page.$$eval('.grip', (g) => g.filter((x) => getComputedStyle(x).display !== 'none').map((x) => x.className));
    out.errors = errors;
    return out;
  },
  async askRows(browser) {
    const msgs = (q) => [{ who: 'me', text: q, at: '2026-11-20T10:00:00Z' }, { who: 'claude', text: `Answer to ${q}`, at: '2026-11-20T10:05:00Z' }];
    const extra = [
      { collection: 'threads', id: 'tq1', version: 1, data: { id: 'tq1', anchor: { kind: 'finding', finding_id: 'f1', commit: 'c1', path: 'app.rb', start: 3, end: 3 }, status: 'answered', messages: msgs('finding question') } },
      { collection: 'threads', id: 'tq2', version: 1, data: { id: 'tq2', anchor: { kind: 'line', commit: 'c1', path: 'app.rb', start: 2, end: 2, line_text: 'b' }, status: 'answered', messages: msgs('line question') } },
    ];
    const { page, errors } = await open(browser, 1440, 900, { extra });
    const out = {};
    await go(page, 'commit-1');
    await page.click('#side .side-f[title*="line question"]');
    await page.waitForSelector('#thread-tq2.flash');
    out.line = await page.evaluate(() => {
      const t = document.getElementById('thread-tq2'), r = t.getBoundingClientRect(), pb = t.closest('.rpbody').getBoundingClientRect();
      return { hash: location.hash, inPanel: !!t.closest('#c-panel'), visible: r.top >= pb.top && r.bottom <= pb.bottom + r.height, text: t.textContent.includes('Answer to line question') };
    });
    await page.click('#side .side-f[title*="finding question"]');
    await page.waitForFunction(() => location.hash === '#finding-f1?panel=ask&ask=tq1' && document.querySelector('.ptab[aria-selected="true"]'));
    out.finding = await page.evaluate(() => ({ hash: location.hash, tab: document.querySelector('.ptab[aria-selected="true"]').textContent.trim(), answer: document.body.textContent.includes('Answer to finding question') }));
    out.errors = errors;
    return out;
  },
  async outdatedAsk(browser) {
    const msgs = [{ who: 'me', text: 'old question', at: '2026-11-20T10:00:00Z' }, { who: 'claude', text: 'Answer to old question', at: '2026-11-20T10:05:00Z' }];
    const extra = [
      { collection: 'threads', id: 'tq3', version: 1, data: { id: 'tq3', anchor: { kind: 'line', commit: 'old1', path: 'app.rb', start: 2, end: 2, line_text: 'b' }, status: 'answered', messages: msgs } },
      { collection: 'place', id: 'threads_tq3', version: 1, data: { commit: 'c1', line: null, outdated: true, how: 'none', from: 'old1' } },
    ];
    const data = (d) => ({ ...d, rewritten_commits: [{ sha: 'old1', title: 'Old', message: 'Old\n', files: [{ path: 'app.rb', status: 'modified', patch: '@@ -1,3 +1,3 @@\n a\n b\n c', blob: null }] }] });
    const { page, errors } = await open(browser, 1440, 900, { extra, data });
    const out = {};
    await go(page, 'commit-1');
    out.sideBefore = await page.$$eval('#side .side-f', (els) => els.map((e) => e.textContent));
    await page.click('#side .side-f[title*="old question"]');
    await page.waitForSelector('#thread-tq3');
    out.card = await page.evaluate(() => { const t = document.getElementById('thread-tq3'); return { inOutdatedCard: !!t.closest('.outdated-card'), answer: t.textContent.includes('Answer to old question') }; });
    await page.click('#thread-tq3 >> role=button[name="Resolve"]');
    await page.waitForFunction(() => !document.querySelector('#side .side-f[title*="old question"]'));
    out.write = writes.filter((w) => w.collection === 'threads' && w.id === 'tq3').at(-1);
    out.errors = errors;
    return out;
  },
  async askChange(browser) {
    const out = {};
    const run = async (width, shot) => {
      const { page, errors } = await open(browser, width, 900, { clipboard: true });
      await go(page, 'finding-f1');
      await page.click('nav.abar >> role=button[name="Ask"]');
      await page.waitForSelector('#fq-f1');
      out.send = await page.$('.send').then(Boolean);
      out.emptyButtons = await page.$$eval('#fq-send-f1-held, #fq-send-f1-ask, #fq-send-f1-change', (els) => els.map((e) => `${e.id.split('-').pop()}:${e.hidden}`));
      await page.fill('#fq-f1', 'Rename this helper');
      out.filledButtons = await page.$$eval('#fq-send-f1-held, #fq-send-f1-ask, #fq-send-f1-change', (els) => els.map((e) => `${e.id.split('-').pop()}:${e.hidden}`));
      if (shot) await page.screenshot({ path: shot });
      out.sideways = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
      if (width >= 1000) {
        await page.click('#fq-send-f1-change');
        await page.waitForSelector('.askchange');
        out.chip = await page.$eval('.askchange', (e) => e.textContent.trim());
        if (shot) await page.screenshot({ path: shot.replace('.png', '-chip.png') });
        out.note = await page.$eval('.asknote', (e) => e.textContent.trim());
        out.changeWrite = writes.filter((w) => w.collection === 'threads').at(-1);
        out.changePrompt = await page.evaluate(() => navigator.clipboard.readText());
        await page.click('#ask-new-f1');
        await page.fill('#fq-f1', 'Why was this needed?');
        await page.click('#fq-send-f1-ask');
        await page.waitForFunction(() => document.querySelectorAll('.askme').length === 1 && !document.querySelector('.askchange'));
        out.askWrite = writes.filter((w) => w.collection === 'threads').at(-1);
        out.mixedPrompt = await page.evaluate(() => navigator.clipboard.readText());
        out.chips = await page.$$eval('.askchange', (e) => e.length);
        if (shot) await page.screenshot({ path: shot.replace('.png', '-sent.png') });
      }
      out.errors = (out.errors || []).concat(errors);
    };
    out.errors = [];
    await run(1440, process.env.ASK_SHOT_DOCK);
    const wide = { ...out };
    for (const k of Object.keys(out)) delete out[k];
    out.errors = [];
    await run(390, process.env.ASK_SHOT_PHONE);
    const phone = { ...out };
    if (process.env.ASK_SHOT_INLINE) {
      const { page } = await open(browser, 800, 900, { clipboard: true });
      await go(page, 'finding-f1');
      await page.click('nav.abar >> role=button[name="Ask"]');
      await page.waitForSelector('#fq-f1');
      await page.fill('#fq-f1', 'Rename this helper');
      await page.screenshot({ path: process.env.ASK_SHOT_INLINE });
    }
    return { dock: wide, phone };
  },
  async sideAsk(browser) {
    const { page, errors } = await open(browser, 1440, 900, { clipboard: true });
    await go(page, 'finding-f1');
    const row = 'a.side-f[href="#finding-f1"]';
    const marks = () => page.$$eval(`${row} .side-ask`, (els) => els.map((e) => e.getAttribute('title')));
    const before = await marks();
    await page.click('nav.abar >> role=button[name="Ask"]');
    await page.waitForSelector('#fq-f1');
    await page.fill('#fq-f1', 'Why was this needed?');
    await page.click('#fq-send-f1-ask');
    await page.waitForSelector('.askme');
    const after = await marks();
    const others = await page.$$eval('a.side-f:not([href="#finding-f1"]) .side-ask', (els) => els.length);
    if (process.env.SIDE_ASK_SHOT) await page.screenshot({ path: process.env.SIDE_ASK_SHOT });
    return { before, after, others, errors };
  },
  async roundReplies(browser) {
    const round = (n, extra) => ({ collection: 'assess', id: `r${n}-0`, version: 1, data: { thread: 'gh-9', round: n, ...extra } });
    const boxesFor = async (extra) => {
      const { page, errors } = await open(browser, 1440, 900, { extra });
      await go(page, 'finding-gh-9');
      await page.waitForSelector('#f-thread');
      return { ids: await page.$$eval('#f-thread textarea[id^="rep-"]', (els) => els.map((e) => e.id)), errors };
    };
    const empty = await boxesFor([round(1, { reply_decision: 'dropped' }), round(2, {}), round(3, {})]);
    const drafted = await boxesFor([round(1, { reply_decision: 'dropped' }), round(2, { reply_body: 'Fixed in the latest push' }), round(3, {})]);
    return { empty: empty.ids, drafted: drafted.ids, errors: empty.errors.concat(drafted.errors) };
  },
  async uncheckedRound(browser) {
    const doc = { collection: 'round', id: '4', version: 1, data: { round: 4, specs: 'unchecked', unchecked: true, static: false, stack: 'up', static_reason: 'round specs could not check them', counts: {}, head: 'c2' } };
    const { page, errors } = await open(browser, 1440, 900, { extra: [doc] });
    await page.goto(`${PAGE}#round-4`);
    await page.waitForSelector('.banner');
    const banners = await page.$$eval('.banner', (els) => els.map((e) => e.innerText.replace(/\s+/g, ' ').trim()));
    if (process.env.UNCHECKED_ROUND_SHOT) await page.screenshot({ path: process.env.UNCHECKED_ROUND_SHOT });
    return { title: await page.$eval('.pb-t strong', (e) => e.textContent.trim()), banners, errors };
  },
  async ranRoundNoSpec(browser) {
    const doc = { collection: 'round', id: '5', version: 1, data: { round: 5, specs: 'ran', static: false, unchecked: false, spec_count: 0, static_reason: null, counts: {}, head: 'c2' } };
    const { page, errors } = await open(browser, 1440, 900, { extra: [doc] });
    await page.goto(`${PAGE}#round-5`);
    await page.waitForSelector('.banner');
    const banners = await page.$$eval('.banner', (els) => els.map((e) => e.innerText.replace(/\s+/g, ' ').trim()));
    return { title: await page.$eval('.pb-t strong', (e) => e.textContent.trim()), banners, errors };
  },
  async provenance(browser) {
    const finding = (id, data) => ({ collection: 'findings', id, version: 1, data: { id, source: 'claude', label: 'suggestion', tag: 'non-blocking', confidence: 'plausible', file: 'app.rb', line: 2, commit: 'c1', subject: `subject ${id}`, explanation: 'x', decision: 'open', body: '', ...data } });
    const { page, errors } = await open(browser, 1440, 900, { extra: [finding('f2', { found_by: ['security'] }), finding('f3', { found_by: ['security', 'tests'] }), finding('f4', {})] });
    const lines = async (id) => {
      await go(page, `finding-${id}`);
      return page.$$eval('details .stack.muted > div', (els) => els.map((e) => e.textContent.trim()));
    };
    return { single: await lines('f2'), several: await lines('f3'), none: await lines('f4'), errors };
  },
  async findingAddress(browser) {
    const msgs = (q) => [{ who: 'me', text: q, at: '2026-11-20T10:00:00Z' }, { who: 'claude', text: `Answer to ${q}`, at: '2026-11-20T10:05:00Z' }];
    const thread = (id, q) => ({ collection: 'threads', id, version: 1, data: { id, anchor: { kind: 'finding', finding_id: 'f1', commit: 'c1', path: 'app.rb', start: 3, end: 3 }, status: 'answered', messages: msgs(q) } });
    const { page, errors } = await open(browser, 1440, 900, { extra: [thread('tq1', 'first question'), thread('tq2', 'second question')] });
    const out = {};
    const hash = () => page.evaluate(() => location.hash);
    const tab = () => page.$eval('.ptab[aria-selected="true"]', (e) => e.textContent.trim());
    const pressed = () => page.$$eval('.code-head .tabs button[aria-pressed="true"]', (b) => b.map((x) => x.textContent));
    await go(page, 'finding-f1?panel=code&code=c1/app.rb:3&diff=whole');
    await page.waitForSelector('.code-card');
    out.codeCold = { hash: await hash(), tab: await tab(), path: await page.$eval('.code-at .pv-name', (e) => e.textContent), pressed: await pressed(), marked: await page.$$eval('.code-card tr.focus .ln', (e) => e.map((x) => x.textContent.trim())) };
    await go(page, 'finding-f1?panel=code&code=c1%2Fapp.rb%3A3');
    await page.waitForSelector('.code-card');
    out.codeAround = { tab: await tab(), pressed: await pressed() };
    await page.click('.code-head button:has-text("Whole file")');
    out.codeWhole = { hash: await hash(), pressed: await pressed() };
    await go(page, 'finding-f1?panel=code&code=zzz/app.rb:3');
    out.codeUnknown = { tab: await tab(), card: await page.$('.code-card').then(Boolean) };
    await page.goto(`${PAGE}#finding-f1/ask`);
    await page.waitForSelector('#fq-f1');
    out.ask = { hash: await hash(), tab: await tab(), inPanel: await page.$eval('#fq-f1', (q) => !!q.closest('.rslot')) };
    await go(page, 'finding-f1?panel=ask&ask=tq1');
    await page.waitForSelector('.askconv');
    out.thread = { tab: await tab(), text: await page.$eval('.askconv', (e) => e.textContent) };
    await go(page, 'finding-f1?panel=ask');
    await page.waitForSelector('.askconv');
    out.newest = await page.$eval('.askconv', (e) => e.textContent);
    await go(page, 'finding-f1?panel=ask&ask=new');
    await page.waitForSelector('#fq-f1');
    out.fresh = await page.$('.askconv').then(Boolean);
    await page.click('#ask-before-f1');
    await page.click('#ask-c-tq2');
    out.pickedThread = { hash: await hash(), text: await page.$eval('.askconv', (e) => e.textContent) };
    await go(page, 'finding-f1?compose=preview');
    out.preview = { heading: await page.$eval('.ccard-h', (e) => e.textContent), field: await page.$('#f-body').then(Boolean), shown: await page.$eval('.ccard .ctext', (e) => e.textContent) };
    await go(page, 'finding-f1?compose=shut');
    out.shut = { field: await page.$('#f-body').then(Boolean), opener: await page.$('#f-compose').then(Boolean) };
    await page.click('#f-compose');
    out.reopened = { hash: await hash(), field: await page.$('#f-body').then(Boolean), tiles: await page.$$eval('.abar button', (els) => els.map((e) => e.textContent.trim())) };
    await go(page, 'finding-f1');
    const steps = [];
    const step = async (name, act) => {
      const before = await page.evaluate(() => history.length);
      await act();
      steps.push({ name, hash: await hash(), delta: (await page.evaluate(() => history.length)) - before });
    };
    await step('code', () => page.click('#ptab-code'));
    await step('repro', () => page.click('#ptab-repro'));
    await step('ask', () => page.click('#ptab-ask'));
    await step('diff', () => page.click('#ptab-diff'));
    await step('preview', () => page.click('.ccard-foot button:has-text("GitHub preview")'));
    await step('edit', () => page.click('.ccard-foot button:has-text("GitHub preview")'));
    await step('shut', () => page.click('#f-bodycard >> text=Cancel'));
    await step('write', () => page.click('#f-compose'));
    out.steps = steps;
    out.errors = errors;
    return out;
  },
  async commentFirst(browser) {
    const check = { collection: 'check', id: 'f1', version: 1, data: { head: 'c2', at: '2026-11-26T18:40:00Z', verdict: 'looks_not_fixed', decided_by: ['reading'],
      rungs: { spec: { status: 'none' }, walk: { status: 'not_needed' }, reading: { status: 'looks_not_fixed', text: 'Still there.' } } } };
    const { page, errors } = await open(browser, 1440, 900, { extra: [check] });
    const out = {};
    await go(page, 'finding-f1');
    await page.waitForSelector('#f-proof');
    out.order = await page.$$eval('#f-explanation, #f-bodycard, #f-proof, #f-call, #f-rows', (els) => els.map((e) => e.id));
    out.open = await page.$('#f-body').then(Boolean);
    out.focused = await page.evaluate(() => document.activeElement?.id || null);
    out.chipsInDetails = await page.$eval('.fdetails', (d) => !!d.querySelector('.fchips') && /found at/.test(d.textContent));
    out.impactInBox = await page.$eval('#f-explanation', (e) => !!e.querySelector('#f-impact-text'));
    out.explainer = await page.evaluate(() => /Checked strongest first/.test(document.body.textContent));
    out.writesAfterLoad = writes.length;
    await page.click('#f-impact-edit');
    await page.fill('#f-impact', 'Shoppers are charged twice');
    await page.waitForFunction(() => document.querySelector('#f-impact').value === 'Shoppers are charged twice');
    await page.waitForTimeout(900);
    out.impactWrite = writes.some((w) => w.collection === 'findings' && w.data?.impact === 'Shoppers are charged twice');
    await page.click('#f-bodycard >> text=Cancel');
    out.closed = await page.$('#f-compose').then(Boolean);
    out.errors = errors;
    return out;
  },
  async readFirst(browser) {
    const { page, errors } = await open(browser, 1440, 900);
    const out = {};
    const state = () => page.evaluate(() => ({ hash: location.hash, box: !!document.querySelector('#f-impact'), text: document.querySelector('#f-impact-text')?.textContent.trim() || null, link: document.querySelector('#f-impact-text a')?.textContent || null }));
    await go(page, 'finding-f1');
    await page.waitForSelector('#f-impact-text');
    out.read = await state();
    out.editButton = await page.$('#f-impact-edit').then(Boolean);
    await page.click('#f-impact-text');
    await page.waitForSelector('#f-impact');
    out.editing = await state();
    out.focused = await page.evaluate(() => document.activeElement?.id || null);
    await page.fill('#f-impact', 'Shoppers are [charged twice](https://example.com/x)\nevery time\nthey check out\nwith two items\nin the bag');
    out.fits = await page.$eval('#f-impact', (t) => t.scrollHeight <= t.clientHeight + 1);
    await page.waitForTimeout(900);
    out.impactWrite = writes.some((w) => w.collection === 'findings' && /charged twice\]/.test(w.data?.impact || ''));
    await page.keyboard.press('Escape');
    await page.waitForSelector('#f-impact-text');
    out.afterEscape = await state();
    await go(page, 'finding-f1?edit=impact');
    await page.waitForSelector('#f-impact');
    out.fromAddress = await state();
    await page.click('#f-explanation >> text=Done');
    await page.waitForSelector('#f-impact-text');
    out.afterDone = await state();
    await go(page, 'finding-f1?panel=repro');
    await page.waitForSelector('#f-steps-text');
    out.steps = await page.evaluate(() => ({ box: !!document.querySelector('#f-steps'), text: document.querySelector('#f-steps-text').textContent.trim() }));
    await page.click('#f-steps-edit');
    await page.waitForSelector('#f-steps');
    out.stepsHash = await page.evaluate(() => location.hash);
    out.errors = errors;
    return out;
  },
  async folds(browser) {
    const at = '2026-11-20T10:00:00Z';
    const thread = { collection: 'threads', id: 'tq', version: 1, data: { id: 'tq', anchor: { kind: 'line', commit: 'c1', path: 'app.rb', start: 1, end: 1, line_text: 'a' }, status: 'answered',
      messages: [{ who: 'me', text: 'Is a still used?', at }, { who: 'claude', text: 'Yes, by b.', at }] } };
    const { page, errors } = await open(browser, 1440, 900, { extra: [thread] });
    const full = async () => { await page.goto(`${PAGE}#commit-1/file-1/full`); await page.reload(); await page.waitForSelector('#fold-all'); };
    const state = () => page.evaluate(() => ({
      strips: [...document.querySelectorAll('.fold-h')].map((b) => [b.id, b.getAttribute('aria-expanded'), b.querySelector('.fold-kind').textContent, b.querySelector('.fold-t').textContent, b.querySelector('.fold-st')?.textContent ?? null]),
      all: document.getElementById('fold-all')?.firstChild.textContent ?? null,
      guts: [...document.querySelectorAll('.fold-gut')].map((g) => [g.closest('tr').dataset.line, g.getAttribute('aria-label')]),
      cardActs: !!document.getElementById('dca-f1-dismiss'),
      stored: JSON.parse(sessionStorage.getItem('review-page:folds:acme/shop#7') || '{}'),
    }));
    const out = { errors };
    await full();
    out.start = await state();
    await page.click('#fold-f-f1');
    await page.waitForFunction(() => document.getElementById('fold-f-f1').getAttribute('aria-expanded') === 'false');
    out.folded = await state();
    await full();
    out.reloaded = await state();
    await page.keyboard.press('c');
    await page.waitForSelector('.fold-gut');
    out.hidden = await state();
    await page.click('tr[data-line="2"] .fold-gut');
    await page.waitForSelector('#fold-f-gh-9');
    out.oneLine = await state();
    await page.keyboard.press('c');
    await page.waitForFunction(() => !document.querySelector('.fold-gut'));
    out.shown = await state();
    await page.goto(`${PAGE}#commit-1`);
    await page.waitForSelector('.code-card');
    out.commitPage = await page.evaluate(() => ({ strips: document.querySelectorAll('.fold').length, all: !!document.getElementById('fold-all'), cards: document.querySelectorAll('tr.note').length }));
    await page.evaluate(() => sessionStorage.setItem('review-page:folds:acme/shop#7', JSON.stringify({ 't-tq': { n: 1 }, 'f-f1': { n: 0 } })));
    await full();
    out.replied = await state();
    return out;
  },
  async filesView(browser) {
    const run = (head, n) => Array.from({ length: n }, (_, i) => ` ${head}${i}`).join('\n');
    const long = (head) => `@@ -1,90 +1,92 @@\n${run(head, 40)}\n+${head} added one\n${run(head, 40)}\n+${head} added two\n${run(head, 10)}`;
    const { page, errors } = await open(browser, 1440, 420, { data: (d) => {
      d.commits[0].files.forEach((f, i) => { f.patch = long(`f${i}_`); });
      return d;
    } });
    const out = {};
    const visible = (sel) => page.$eval(sel, (e) => getComputedStyle(e).display !== 'none' && e.getClientRects().length > 0);
    await go(page, 'commit-1');
    await page.evaluate(() => window.scrollTo(0, 120));
    out.scrollBefore = await page.evaluate(() => window.scrollY);
    out.hashBefore = await page.evaluate(() => location.hash);
    out.sideBefore = await visible('#side');
    out.mainBefore = await visible('.main');
    await page.click('.pfull');
    await page.waitForSelector('.shell.fx');
    out.fullHash = await page.evaluate(() => location.hash);
    out.fullClass = await shellClass(page);
    out.sideInFull = await visible('#side');
    out.mainInFull = await visible('.main');
    await page.waitForSelector('#fx-next-change');
    out.topBefore = await page.$eval('.rpbody', (e) => e.scrollTop);
    await page.click('#fx-next-change');
    await page.waitForTimeout(600);
    out.topAfter = await page.$eval('.rpbody', (e) => e.scrollTop);
    const rows = await page.$$('#fxtab-panel .ov-list .ov-row');
    out.fileRows = rows.length;
    await rows[1].click();
    await page.waitForTimeout(200);
    out.otherHash = await page.evaluate(() => location.hash);
    out.otherClass = await shellClass(page);
    await page.keyboard.press('Escape');
    await page.waitForFunction(() => !location.hash.endsWith('/full') && !document.querySelector('.shell.fx'));
    out.hashAfter = await page.evaluate(() => location.hash);
    out.classAfter = await shellClass(page);
    out.sideAfter = await visible('#side');
    out.mainAfter = await visible('.main');
    out.scrollAfter = await page.evaluate(() => window.scrollY);
    out.errors = errors;
    return out;
  },
  async relationView(browser) {
    const run = (head, n) => Array.from({ length: n }, (_, i) => ` ${head}${i}`).join('\n');
    const long = (head) => `@@ -1,90 +1,92 @@\n${run(head, 40)}\n+${head} added one\n${run(head, 40)}\n+${head} added two\n${run(head, 10)}`;
    const relations = [
      { from: { path: 'app.rb', line: 3 }, to: { path: 'lib/log.rb', line: 60 }, kind: 'constant', why: 'Log', sure: true, count: 2 },
      { from: { path: 'lib/log.rb', line: 1 }, to: { path: 'app.rb', line: 2 }, kind: 'tests', why: 'LogTest', sure: true, count: 1 },
      { from: { path: 'app.rb', line: 1 }, to: { path: 'Gemfile.lock', line: 2 }, kind: 'constant', why: 'Lock', sure: true, count: 1 },
    ];
    const data = (d) => {
      d.commits[0].files.forEach((f, i) => { f.patch = long(`f${i}_`); });
      d.commits[1].files[0].patch = `@@ -0,0 +1,120 @@\n${Array.from({ length: 120 }, (_, i) => `+log ${i + 1}`).join('\n')}`;
      return { ...d, relations, relations_source: { source: 'xref', walk_errors: 0 } };
    };
    const out = {};
    const { page, errors } = await open(browser, 1440, 900, { scheme: 'light', data });
    const hash = () => page.evaluate(() => location.hash);
    const params = () => page.evaluate(() => Object.fromEntries(new URLSearchParams(location.hash.split('?')[1] || '')));
    const panes = () => page.evaluate(() => [...document.querySelectorAll('.rv-pane')].map((p) => {
      const body = p.querySelector('.rv-body'), box = body.getBoundingClientRect(), focus = body.querySelector('tr.focus'), r = focus?.getBoundingClientRect();
      return { head: p.querySelector('.rv-ph a, .rv-ph .rv-name').textContent, dir: p.querySelector('.rv-dir')?.textContent || null, tag: p.querySelector('.rv-tag')?.textContent || null,
        focusText: focus ? focus.querySelector('td.src').textContent : null, focusVisible: !!r && r.top >= box.top && r.bottom <= box.bottom, focusFrac: r ? Math.round(100 * (r.top - box.top) / box.height) : null,
        scrollable: body.scrollHeight > body.clientHeight, overflowY: getComputedStyle(body).overflowY, acts: p.querySelectorAll('.dcard-acts').length, cards: p.querySelectorAll('.dcard').length,
        buttons: p.querySelectorAll('td.ln button').length, lineHeight: getComputedStyle(body.querySelector('td.src')).lineHeight, fontSize: getComputedStyle(body.querySelector('td.src')).fontSize };
    }));
    const mid = () => page.$eval('.rv-mid', (e) => e.innerText.replace(/\s+/g, ' ').trim());
    await go(page, 'commit-1');
    await page.click('.pfull');
    await page.waitForSelector('.shell.fx #fxtab-related');
    out.entered = await hash();
    await page.waitForSelector('.fx-main .rblk');
    await page.evaluate(() => { document.querySelector('.fx-main .rpbody').scrollTop = 400; });
    await page.waitForTimeout(300);
    out.scrollBefore = await page.$eval('.fx-main .rpbody', (e) => e.scrollTop);
    await page.click('#fxtab-related');
    await page.waitForSelector('.rel-row');
    out.related = await params();
    out.storedTab = await page.evaluate(() => localStorage.getItem('review-page:fx-tab'));
    out.rowsBefore = await page.$$eval('.rel-row', (els) => els.length);
    const lengthBefore = await page.evaluate(() => history.length);
    await page.click('.rel-row:has-text("log.rb") >> nth=0');
    await page.waitForSelector('.rel-view');
    await page.waitForTimeout(300);
    out.pick = { params: await params(), panes: await panes(), mid: await mid(), current: await page.$$eval('.rel-row.on', (els) => els.map((e) => [e.getAttribute('aria-current'), e.innerText.replace(/\s+/g, ' ').trim()])),
      lengthDelta: (await page.evaluate(() => history.length)) - lengthBefore, diffGone: !(await page.$('.fx-main .code-head')), sideStill: await page.$('.fx-side .rel-pane').then(Boolean) };
    out.addressBefore = await hash();
    await page.click('.rel-row:has-text("Gemfile.lock")');
    await page.waitForTimeout(300);
    out.second = { params: await params(), panes: await panes(), mid: await mid(), lengthDelta: (await page.evaluate(() => history.length)) - lengthBefore };
    await page.click('.topbar .tb-dk a.icbtn');
    await page.waitForSelector('.fx-main .code-head');
    await page.waitForTimeout(300);
    out.back = { hash: await hash(), scroll: await page.$eval('.fx-main .rpbody', (e) => e.scrollTop), relView: await page.$('.rel-view').then(Boolean) };
    await page.keyboard.press('Escape');
    await page.waitForFunction(() => !location.hash.includes('/full') && !document.querySelector('.shell.fx'));
    out.left = await hash();

    await page.click('.pfull');
    await page.waitForSelector('#fxtab-related');
    out.reenter = await hash();
    await page.click('.rel-head .tabs[aria-label="Related view"] button >> nth=1');
    await page.waitForSelector('.rel-view');
    await page.waitForTimeout(300);
    out.graph = { params: await params(), picked: await page.$$eval('.rg-node.picked', (els) => els.map((e) => e.dataset.path)), stored: await page.evaluate(() => localStorage.getItem('review-page:related-graph')),
      stroke: await page.$eval('.rg-node.picked .rg-box', (e) => getComputedStyle(e).strokeWidth), pairs: (await panes()).map((x) => x.head) };
    await page.click('.rel-head .tabs[aria-label="Related view"] button >> nth=0');
    await page.waitForSelector('.rel-list');
    out.list = { params: await params(), relView: await page.$('.rel-view').then(Boolean) };
    const address = await page.evaluate(() => location.href);

    const fresh = await open(browser, 1440, 900, { scheme: 'light', data });
    await fresh.page.goto(address);
    await fresh.page.waitForSelector('.rel-view');
    await fresh.page.waitForTimeout(300);
    out.fresh = { pairs: await fresh.page.$$eval('.rv-ph a', (els) => els.map((e) => e.textContent)), storage: await fresh.page.evaluate(() => [localStorage.getItem('review-page:fx-tab'), localStorage.getItem('review-page:related-graph')]),
      hash: await fresh.page.evaluate(() => location.hash) };
    await fresh.page.goto(address.replace(/rel=[^&]*/, 'rel=nope'));
    await fresh.page.reload();
    await fresh.page.waitForSelector('.fx-main .code-head');
    out.stale = { relView: await fresh.page.$('.rel-view').then(Boolean), hash: await fresh.page.evaluate(() => location.hash) };

    await page.click('.rel-row:has-text("log.rb") >> nth=0');
    await page.waitForSelector('.rel-view');
    await page.click('.rv-left .rv-ph a');
    await page.waitForFunction(() => !document.querySelector('.rel-view'));
    await page.waitForTimeout(300);
    out.link = { hash: await hash(), focused: await page.evaluate(() => document.activeElement.id), relView: await page.$('.rel-view').then(Boolean) };
    out.errors = [...errors, ...fresh.errors];
    return out;
  },
  async openGraph(browser) {
    const relations = [
      { from: { path: 'app.rb', line: 3 }, to: { path: 'lib/log.rb', line: 3 }, kind: 'constant', why: 'Log', sure: true, count: 1 },
      { from: { path: 'app.rb', line: 1 }, to: { path: 'config/missing.rb', line: 20 }, kind: 'route', why: 'orders', sure: true, count: 1 },
      { from: { path: 'lib/log.rb', line: 1 }, to: { path: 'config/other.rb', line: 2 }, kind: 'route', why: 'other', sure: true, count: 1 },
    ];
    const data = (d) => ({ ...d, relations, relations_source: { source: 'xref', walk_errors: 0 } });
    const link = (page) => page.$eval('#open-graph', (e) => ({ tag: e.tagName, href: e.getAttribute('href'), name: e.textContent.trim(), cls: e.className }));
    const switches = (page) => page.$$('.rel-head .tabs[aria-label="Related view"]').then((els) => els.length);
    const out = {};
    const wide = await open(browser, 1440, 900, { scheme: 'light', data });
    const page = wide.page;
    await go(page, 'commit-1');
    out.fileTab = await link(page);
    await page.click('#ftab-related');
    await page.waitForSelector('.rel-pane');
    out.relatedTab = { link: await link(page), switches: await switches(page), rows: await page.$$eval('.rel-row', (els) => els.length), svg: await page.$('.rel-svg').then(Boolean) };
    await page.evaluate(() => localStorage.setItem('review-page:related-graph', '1'));
    await page.reload();
    await page.waitForSelector('.rel-pane');
    out.storedGraph = { switches: await switches(page), svg: await page.$('.rel-svg').then(Boolean), rows: await page.$$eval('.rel-row', (els) => els.length) };
    await page.evaluate(() => localStorage.clear());
    await page.click('#open-graph');
    await page.waitForSelector('.rel-view');
    await page.waitForSelector('.rg-node.picked');
    out.landed = { hash: await page.evaluate(() => location.hash), fx: await page.$('.shell.fx').then(Boolean), picked: await page.$$eval('.rg-node.picked', (els) => els.map((e) => e.dataset.path)), view: await page.$$eval('.rel-head .tabs[aria-label="Related view"] button', (els) => els.map((e) => `${e.textContent.trim()}:${e.getAttribute('aria-pressed')}`)),
      heads: await page.$$eval('.rv-ph a, .rv-ph .rv-name', (els) => els.map((e) => e.textContent)), stored: await page.evaluate(() => [localStorage.getItem('review-page:related-graph'), localStorage.getItem('review-page:fx-tab')]) };
    await page.keyboard.press('Escape');
    await page.waitForFunction(() => !location.hash.includes('/full') && !document.querySelector('.shell.fx'));
    out.graphLeft = await page.evaluate(() => location.hash);
    await page.click('#cf-1');
    await page.waitForFunction(() => document.querySelector('.cp-h .pathv')?.getAttribute('title') === 'Gemfile.lock');
    out.noRelated = { button: await page.$('#open-graph').then(Boolean), tabs: await page.$('#ftab-related').then(Boolean) };
    const tablet = await open(browser, 900, 800, { scheme: 'light', data });
    await go(tablet.page, 'commit-1');
    await tablet.page.click('#ftab-related');
    await tablet.page.waitForSelector('.rel-pane');
    out.tablet = { button: await tablet.page.$('#open-graph').then(Boolean), switches: await switches(tablet.page) };
    const inline = await open(browser, 700, 800, { scheme: 'light', data });
    await go(inline.page, 'commit-1');
    await inline.page.click('#ftab-related');
    await inline.page.waitForSelector('.rel-pane');
    out.inline = { button: await inline.page.$('#open-graph').then(Boolean), switches: await switches(inline.page) };
    await inline.page.click('.rel-head .tabs[aria-label="Related view"] button >> nth=1');
    await inline.page.waitForSelector('.rel-svg');
    out.inlineGraph = await inline.page.$('.rel-svg').then(Boolean);
    out.errors = [...wide.errors, ...tablet.errors, ...inline.errors];
    return out;
  },
  async tablet(browser) {
    const relations = [
      { from: { path: 'app.rb', line: 3 }, to: { path: 'lib/log.rb', line: 60 }, kind: 'constant', why: 'Log', sure: true, count: 2 },
      { from: { path: 'lib/log.rb', line: 1 }, to: { path: 'app.rb', line: 2 }, kind: 'tests', why: 'LogTest', sure: true, count: 1 },
      { from: { path: 'app.rb', line: 1 }, to: { path: 'extra/e0.rb', line: 1 }, kind: 'constant', why: 'Extra', sure: true, count: 1 },
    ];
    const data = (d) => {
      const first = d.commits[0].files[0];
      for (let i = 0; i < 5; i++) d.commits[0].files.push({ ...first, path: `extra/e${i}.rb` });
      return { ...d, relations, relations_source: { source: 'xref', walk_errors: 0 } };
    };
    const full = '#commit-1/file-1/full';
    const out = {};
    const errors = [];
    const start = async (hash, width = 820, height = 1180) => {
      const o = await open(browser, width, height, { scheme: 'light', data, touch: true });
      errors.push(o.errors);
      await o.page.goto(`${PAGE}${hash}`);
      await o.page.waitForSelector('.shell.fxd');
      return o.page;
    };
    const hash = (p) => p.evaluate(() => location.hash);
    const shown = (p) => p.evaluate(() => { const e = document.getElementById('fx-side'); return !!e && getComputedStyle(e).display !== 'none'; });
    const focusIn = (p) => p.evaluate(() => { const a = document.activeElement; return a?.id || (a?.closest('#fx-side') ? 'fx-side' : a?.closest('.fx-main') ? 'fx-main' : a?.tagName); });

    const page = await start(full);
    out.entered = {
      cls: await page.$eval('.shell', (e) => e.className), shown: await shown(page), viewport: 820,
      main: await page.$eval('.fx-main', (e) => Math.round(e.getBoundingClientRect().width)),
      button: await page.$eval('#fx-toggle', (e) => ({ text: e.textContent.trim(), expanded: e.getAttribute('aria-expanded'), controls: e.getAttribute('aria-controls') })),
      related: await page.$('#fx-side .rel-pane').then(Boolean),
    };
    const length = await page.evaluate(() => history.length);
    await page.tap('#fx-toggle');
    await page.waitForFunction(() => location.hash.includes('drawer=open'));
    out.opened = { hash: await hash(page), shown: await shown(page), expanded: await page.$eval('#fx-toggle', (e) => e.getAttribute('aria-expanded')), delta: (await page.evaluate(() => history.length)) - length,
      focus: await focusIn(page), width: await page.$eval('#fx-side', (e) => Math.round(e.getBoundingClientRect().width)), above: await page.evaluate(() => { const r = document.getElementById('fx-side').getBoundingClientRect(); return document.elementFromPoint(r.left + 20, r.top + 200)?.closest('#fx-side') != null; }) };
    const address = await page.evaluate(() => location.href);

    const fresh = await start(address.slice(address.indexOf('#')));
    out.fresh = { hash: await hash(fresh), shown: await shown(fresh), scrim: await fresh.$('.fxd-scrim').then(Boolean) };

    await page.tap('.fxd-scrim', { position: { x: 50, y: 300 } });
    await page.waitForFunction(() => !location.hash.includes('drawer'));
    out.scrim = { hash: await hash(page), shown: await shown(page), focus: await focusIn(page), expanded: await page.$eval('#fx-toggle', (e) => e.getAttribute('aria-expanded')) };

    await page.tap('#fx-toggle');
    await page.waitForSelector('#cf-1');
    await page.tap('#cf-1');
    await page.waitForFunction(() => location.hash.includes('file-2'));
    out.filePick = { hash: await hash(page), shown: await shown(page), focus: await focusIn(page) };

    const related = '#commit-1/file-1/full?side=related&view=list&scope=this';
    const pick = async (p) => {
      const before = await p.evaluate(() => history.length);
      await p.click('#fx-side .rel-row:has-text("log.rb") >> nth=0');
      await p.waitForSelector('.rel-view');
      return { hash: await hash(p), shown: await shown(p), relView: await p.$('.rel-view').then(Boolean), delta: (await p.evaluate(() => history.length)) - before, focus: await focusIn(p) };
    };
    const boxBack = await start(`${related}&drawer=open`);
    out.boxPick = await pick(boxBack);
    await boxBack.evaluate(() => history.back());
    await boxBack.waitForFunction(() => !document.querySelector('.rel-view'));
    out.back = { hash: await hash(boxBack), shown: await shown(boxBack), fxd: await boxBack.$('.shell.fxd').then(Boolean) };

    const boxEsc = await start(`${related}&drawer=open`);
    await pick(boxEsc);
    await boxEsc.keyboard.press('Escape');
    await boxEsc.waitForFunction(() => !location.hash.includes('/full') && !document.querySelector('.shell.fx'));
    out.escLeft = { hash: await hash(boxEsc), fx: await boxEsc.$('.shell.fx').then(Boolean) };
    await boxEsc.evaluate(() => history.back());
    await boxEsc.waitForSelector('.rel-view');
    out.escBack = { hash: await hash(boxEsc), shown: await shown(boxEsc) };

    const boxClose = await start(`${related}&drawer=open`);
    await pick(boxClose);
    await boxClose.click('.topbar .tb-dk a.icbtn');
    await boxClose.waitForFunction(() => !document.querySelector('.rel-view'));
    out.closed = { hash: await hash(boxClose), shown: await shown(boxClose), fx: await boxClose.$('.shell.fx').then(Boolean) };

    const graph = await start(`${related}&drawer=open`);
    await graph.click('#fx-side .rel-head .tabs[aria-label="Related view"] button >> nth=1');
    await graph.waitForSelector('.rel-view');
    out.graph = { hash: await hash(graph), shown: await shown(graph) };

    const find = await start(`${full}?side=files&drawer=open`);
    await find.focus('#fx-side .ov-find');
    await find.keyboard.press('Escape');
    await find.waitForFunction(() => !location.hash.includes('drawer'));
    out.findEsc = { hash: await hash(find), shown: await shown(find), fx: await find.$('.shell.fx').then(Boolean), focus: await focusIn(find) };
    await find.keyboard.press('Escape');
    await find.waitForFunction(() => !location.hash.includes('/full') && !document.querySelector('.shell.fx'));
    out.secondEsc = { hash: await hash(find), fx: await find.$('.shell.fx').then(Boolean) };

    const commitPage = await open(browser, 820, 1180, { scheme: 'light', data, touch: true });
    errors.push(commitPage.errors);
    const cp = commitPage.page;
    await go(cp, 'commit-1');
    await cp.click('#ftab-related');
    await cp.waitForSelector('.rel-pane');
    out.commit = { switches: await cp.$$('.rel-head .tabs[aria-label="Related view"]').then((els) => els.length), rows: await cp.$$eval('.rel-row', (els) => els.length),
      graph: await cp.$eval('#open-graph', (e) => e.getAttribute('href')), pfull: await cp.$eval('a.pfull', (e) => e.getAttribute('href')) };
    await cp.click('#ftab-file');
    await cp.keyboard.press('f');
    await cp.waitForSelector('.shell.fx');
    out.fKey = { hash: await hash(cp), fx: await cp.$('.shell.fx').then(Boolean) };
    await cp.keyboard.press('Escape');
    await cp.waitForFunction(() => !location.hash.includes('/full') && !document.querySelector('.shell.fx'));
    await cp.click('#ftab-related');
    await cp.click('#open-graph');
    await cp.waitForSelector('.rel-view');
    const bar = (p) => p.evaluate(() => ({ title: document.querySelector('.rvp-t1')?.innerText.replace(/\s+/g, ' ').trim(), count: document.querySelector('.rvp-t2')?.textContent, rel: new URLSearchParams(location.hash.split('?')[1]).get('rel'),
      position: getComputedStyle(document.querySelector('.rvp-bar')).position, panes: [...document.querySelectorAll('.rel-view .rv-pane')].map((e) => Math.round(e.getBoundingClientRect().width)),
      view: Math.round(document.querySelector('.rel-view').getBoundingClientRect().height), host: Math.round(document.querySelector('.rv-host').getBoundingClientRect().height),
      barBox: (() => { const b = document.querySelector('.rvp-bar').getBoundingClientRect(), m = document.querySelector('.fx-main').getBoundingClientRect(); return [Math.round(b.left - m.left), Math.round(m.right - b.right)]; })(),
      buttons: [...document.querySelectorAll('.rvp-bar .icbtn')].map((e) => [e.id, e.getAttribute('aria-label'), e.disabled]) }));
    out.bar = await bar(cp);
    const length2 = await cp.evaluate(() => history.length);
    await cp.click('#rvp-next');
    await cp.waitForFunction((r) => new URLSearchParams(location.hash.split('?')[1]).get('rel') !== r, out.bar.rel);
    out.next = { ...(await bar(cp)), delta: (await cp.evaluate(() => history.length)) - length2 };
    await cp.click('#rvp-close');
    await cp.waitForFunction(() => !location.hash.includes('rel='));
    out.barClosed = { hash: await hash(cp), rel: await cp.$('.rel-view').then(Boolean), bar: await cp.$('.rvp-bar').then(Boolean), shown: await shown(cp) };
    const desk = await open(browser, 1100, 900, { scheme: 'light', data });
    errors.push(desk.errors);
    await desk.page.goto(`${PAGE}#commit-1/file-1/full?side=related&view=graph&scope=this&rel=lib%2Flog.rb`);
    await desk.page.waitForSelector('.rel-view');
    out.deskBar = await desk.page.$('.rvp-bar').then(Boolean);
    const small = await open(browser, 700, 900, { scheme: 'light', data, touch: true });
    errors.push(small.errors);
    await go(small.page, 'commit-1');
    await small.page.click('#ftab-related');
    await small.page.waitForSelector('.rel-pane');
    out.small = { switches: await small.page.$$('.rel-head .tabs[aria-label="Related view"]').then((els) => els.length), graph: await small.page.$('#open-graph').then(Boolean), pfull: await small.page.$('a.pfull').then(Boolean) };

    const narrow = await open(browser, 743, 1000, { scheme: 'light', data, touch: true });
    errors.push(narrow.errors);
    await go(narrow.page, 'commit-1/file-1/full');
    out.narrow = { fx: await narrow.page.$('.shell.fx').then(Boolean), fxd: await narrow.page.$('.shell.fxd').then(Boolean) };

    const resize = await start(`${full}?side=files&drawer=open`);
    await resize.setViewportSize({ width: 1100, height: 900 });
    await resize.waitForFunction(() => !document.querySelector('.shell.fxd'));
    out.resized = { fx: await resize.$('.shell.fx').then(Boolean), shown: await shown(resize), side: await resize.$eval('#fx-side', (e) => Math.round(e.getBoundingClientRect().width)), scrim: await resize.$('.fxd-scrim').then(Boolean),
      toggle: await resize.$('#fx-toggle').then(Boolean), tabs: await resize.$$eval('#fx-side .ptab', (els) => els.length) };
    out.errors = errors.flat();
    return out;
  },
  async outsideFull(browser) {
    const lock = Array.from({ length: 40 }, (_, i) => `gem line ${i + 1}`).join('\n');
    const big = Array.from({ length: 3000 }, (_, i) => `  big_${i + 1} = ${i + 1}`).join('\n');
    const relations = [
      { from: { path: 'app.rb', line: 1 }, to: { path: 'config/missing.rb', line: 20 }, kind: 'constant', why: 'Lock', sure: true, count: 1 },
      { from: { path: 'app.rb', line: 2 }, to: { path: 'lib/big.rb', line: 2500 }, kind: 'constant', why: 'Big', sure: true, count: 1 },
      { from: { path: 'app.rb', line: 3 }, to: { path: 'gem:rails-7.1.0/lib/rails.rb', line: 5 }, kind: 'constant', why: 'Rails', sure: false, basis: 'gem', count: 1 },
    ];
    const outside = { 'config/missing.rb': 'rel-0000000000000001.txt', 'lib/big.rb': 'rel-0000000000000002.txt', 'gem:rails-7.1.0/lib/rails.rb': 'rel-0000000000000003.txt' };
    const files = { 'rel-0000000000000001.txt': { contentType: 'text/plain', body: lock }, 'rel-0000000000000002.txt': { contentType: 'text/plain', body: big },
      'rel-0000000000000003.txt': { contentType: 'text/plain', body: lock } };
    const data = (d) => ({ ...d, relations, relations_source: { source: 'xref', walk_errors: 0, outside } });
    const out = {};
    const { page, errors } = await open(browser, 1440, 900, { scheme: 'light', data, files });
    const hash = () => page.evaluate(() => location.hash);
    const view = (p) => p.evaluate(() => {
      const main = document.querySelector('.fx-main'), box = main.querySelector('.rpbody').getBoundingClientRect(), focus = main.querySelector('tr.focus'), r = focus?.getBoundingClientRect();
      const pressed = (el) => el.getAttribute('aria-pressed') === 'true';
      const view = [...main.querySelectorAll('[aria-label="Diff view"] button')], layout = [...main.querySelectorAll('[aria-label="Diff layout"] button')];
      return { fx: document.querySelector('.shell').classList.contains('fx'), focusLine: focus?.dataset.line || null, focusVisible: !!r && r.top >= box.top && r.bottom <= box.bottom,
        view: view.map((b) => [b.textContent, pressed(b), b.disabled]), layout: layout.map((b) => b.disabled), layoutPressed: layout.map(pressed), buttons: main.querySelectorAll('td.ln button').length,
        header: main.querySelector('.cp-h')?.innerText.replace(/\s+/g, ' ').trim() || null, title: main.querySelector('.cp-h .pathv')?.getAttribute('title') || null,
        tabs: [...document.querySelectorAll('.fx-side .ptab')].map((b) => b.textContent.replace(/\s+/g, ' ').trim()), current: document.querySelectorAll('.fx-side [aria-current=true]').length,
        rows: main.querySelectorAll('td.src').length, blocks: main.querySelectorAll('.code-scroll > .rblk').length, hasRel: !!document.querySelector('.rel-view') };
    });
    await go(page, 'commit-1');
    await page.click('.pfull');
    await page.waitForSelector('#fxtab-related');
    await page.click('#fxtab-related');
    await page.click('.rel-head .tabs[aria-label="Which files"] button >> nth=1');
    await page.click('.rel-row:has-text("missing.rb")');
    await page.waitForSelector('.rel-view');
    await page.waitForTimeout(300);
    await page.click('.rv-right .rv-ph a');
    await page.waitForSelector('.fx-main tr.focus');
    await page.waitForTimeout(300);
    out.address = await hash();
    out.opened = await view(page);
    await page.click('.topbar .tb-dk a.icbtn');
    await page.waitForSelector('.rel-view');
    out.backToRel = await hash();
    await page.evaluate(() => history.forward());
    await page.waitForSelector('.fx-main tr.focus');
    await page.keyboard.press('Escape');
    await page.waitForFunction(() => !location.hash.includes('/full') && !document.querySelector('.shell.fx'));
    out.left = { hash: await hash(), fx: await page.$eval('.shell', (e) => e.classList.contains('fx')) };
    const direct = await open(browser, 1440, 900, { scheme: 'light', data, files });
    await direct.page.goto(`${PAGE}#commit-1/outside-config%2Fmissing.rb:20/full?side=files`);
    await direct.page.waitForSelector('.fx-main tr.focus');
    await direct.page.waitForTimeout(300);
    out.direct = await view(direct.page);
    const bigPage = await open(browser, 1440, 900, { scheme: 'light', data, files });
    await bigPage.page.goto(`${PAGE}#commit-1/outside-lib%2Fbig.rb:2500/full?side=files`);
    await bigPage.page.waitForSelector('.fx-main tr.focus');
    await bigPage.page.waitForFunction(() => !document.querySelector('.fx-main .rph'));
    out.big = await view(bigPage.page);
    const gem = await open(browser, 1440, 900, { scheme: 'light', data, files });
    await gem.page.goto(`${PAGE}#commit-1/outside-gem%3Arails-7.1.0%2Flib%2Frails.rb:5/full?side=files`);
    await gem.page.waitForSelector('.fx-main tr.focus');
    out.gem = await view(gem.page);
    await gem.page.keyboard.press('Escape');
    await gem.page.waitForFunction(() => !location.hash.includes('/full') && !document.querySelector('.shell.fx'));
    out.gemLeft = await gem.page.evaluate(() => location.hash);
    await direct.page.goto(`${PAGE}#commit-1/outside-config%2Fmissing.rb:20/full?side=files`);
    await direct.page.waitForSelector('.fx-main tr.focus');
    await direct.page.click('.topbar .tb-dk a.icbtn');
    await direct.page.waitForFunction(() => !location.hash.includes('/full') && !document.querySelector('.shell.fx'));
    out.backArrow = await direct.page.evaluate(() => location.hash);
    out.errors = [...errors, ...direct.errors, ...bigPage.errors, ...gem.errors];
    return out;
  },
  async colours(browser) {
    const text = 'class Shop\n  def charge(amount)\n    total = amount * 2\n    log("charged #{total}")\n    total\n  end\nend\n';
    const patch = '@@ -1,7 +1,7 @@\n class Shop\n   def charge(amount)\n-    total = amount\n+    total = amount * 2\n-    log("charged")\n+    log("charged #{total}")\n     total\n   end\n end';
    const fit = (d) => {
      d.blobs['blob-c1'] = text;
      d.commits[0].files[0].patch = patch;
      return d;
    };
    const rowsOf = (page) => page.$$eval('.rpbody table tr:not(.hunk):not(.skip):not(.note)', (trs) => trs.filter((tr) => tr.querySelector('td.src')).map((tr) => {
      const cell = tr.querySelector('td.src');
      const spans = [...cell.querySelectorAll('span')];
      return { kind: tr.classList.contains('add') ? '+' : tr.classList.contains('rem') ? '-' : '', text: cell.textContent, coloured: cell.classList.contains('hl'), spans: spans.length, base: getComputedStyle(cell).color, colours: spans.map((s) => getComputedStyle(s).color) };
    }));
    const out = {};
    out.lightLoaded = [];
    const light = await open(browser, 1440, 900, { data: fit, scheme: 'light', loaded: out.lightLoaded });
    await go(light.page, 'commit-1/file-1');
    await light.page.waitForSelector('.rpbody td.src.hl');
    await light.page.waitForFunction(() => document.querySelectorAll('.rpbody td.src.hl').length >= 6);
    out.light = await rowsOf(light.page);
    await light.page.click('#ln-cc1-app\\.rb-1');
    await light.page.waitForSelector('.selbar');
    await light.page.fill('textarea[id^="ask-"]', 'why a class?');
    await light.page.click('.selbar button.primary');
    await light.page.waitForFunction(() => !document.querySelector('.selbar'));
    out.comment = writes.filter((w) => w.collection === 'findings').at(-1);
    out.lightErrors = light.errors;
    const dark = await open(browser, 1440, 900, { data: fit, scheme: 'dark' });
    await go(dark.page, 'commit-1/file-1');
    await dark.page.waitForFunction(() => document.querySelectorAll('.rpbody td.src.hl').length >= 6);
    out.dark = await rowsOf(dark.page);
    out.darkErrors = dark.errors;
    out.fallbackLoaded = [];
    const fallback = await open(browser, 1440, 900, { data: fit, scheme: 'light', noShared: true, loaded: out.fallbackLoaded });
    await go(fallback.page, 'commit-1/file-1');
    await fallback.page.waitForFunction(() => document.querySelectorAll('.rpbody td.src.hl').length >= 6);
    out.fallback = await rowsOf(fallback.page);
    out.fallbackErrors = fallback.errors;
    out.plainLoaded = [];
    const plain = await open(browser, 1440, 900, { data: fit, scheme: 'light', noHighlighter: true, loaded: out.plainLoaded });
    await go(plain.page, 'commit-1/file-1');
    await plain.page.waitForSelector('.rpbody td.src');
    await plain.page.waitForTimeout(500);
    out.plain = await rowsOf(plain.page);
    out.plainErrors = plain.errors;
    return out;
  },
  async split(browser) {
    const text = 'class Shop\n  def charge(amount)\n    total = amount * 2\n    log("charged #{total}")\n    total\n  end\nend\n';
    const patch = '@@ -1,7 +1,7 @@\n class Shop\n   def charge(amount)\n-    total = amount\n+    total = amount * 2\n-    log("charged")\n+    log("charged #{total}")\n     total\n   end\n end';
    const { page, errors } = await open(browser, 1440, 900, { scheme: 'light', data: (d) => {
      d.blobs['blob-c1'] = text;
      d.commits[0].files[0].patch = patch;
      return d;
    } });
    const out = {};
    const layout = () => page.evaluate(() => localStorage.getItem('review-page:layout'));
    const state = () => page.evaluate(() => ({ split: !!document.querySelector('table.split'), switch: !!document.querySelector('#layout-split'), pressed: document.querySelector('#layout-split')?.getAttribute('aria-pressed') ?? null }));
    const enter = async () => {
      await go(page, 'commit-1/file-1');
      await page.click('.pfull');
      await page.waitForSelector('.shell.fx');
      await page.waitForSelector('.fx-main table');
    };
    await enter();
    out.start = await state();
    out.pair = await page.$$eval('table.split tr', (trs) => trs.filter((tr) => tr.querySelector('td.src.l.rem') && tr.querySelector('td.src.r.add')).map((tr) => ({ left: tr.querySelector('td.src.l.rem').textContent, right: tr.querySelector('td.src.r.add').textContent, chg: tr.classList.contains('chg') })));
    out.rows = await page.$$eval('table.split tr', (trs) => trs.map((tr) => (tr.querySelector('td[colspan="6"]') ? 'note' : tr.classList.contains('chg') ? 'chg' : tr.className || 'row')));
    out.card = await page.$$eval('table.split td[colspan="6"]', (tds) => tds.map((td) => ({ card: !!td.querySelector('.card, .fcard, [class*="card"]'), text: td.textContent.replace(/\s+/g, ' ').trim().slice(0, 60), prev: td.parentElement.previousElementSibling?.querySelector('td.src.r')?.textContent ?? null })));
    out.leftCells = await page.$$eval('table.split td.ln.l', (tds) => tds.map((td) => ({ text: td.textContent.trim(), button: td.querySelector('button')?.id ?? null })));
    await page.click('#lo-cc1-app\\.rb-3');
    await page.waitForSelector('.selbar');
    await page.fill('textarea[id^="ask-"]', 'why double it?');
    await page.click('.selbar button.primary');
    await page.waitForFunction(() => !document.querySelector('.selbar'));
    out.comment = writes.filter((w) => w.collection === 'findings').at(-1);
    await page.setViewportSize({ width: 1440, height: 260 });
    await page.waitForTimeout(200);
    out.topBefore = await page.$eval('.rpbody', (e) => e.scrollTop);
    await page.click('#fx-next-change');
    await page.waitForTimeout(600);
    out.topAfter = await page.$eval('.rpbody', (e) => e.scrollTop);
    out.changeStep = await page.evaluate(() => {
      const body = document.querySelector('.rpbody').getBoundingClientRect();
      const rows = [...document.querySelectorAll('table.split tr')].filter((tr) => tr.getBoundingClientRect().bottom > body.top);
      const first = rows.find((tr) => tr.getBoundingClientRect().top >= body.top - 1) || rows[0];
      return { chg: first.classList.contains('chg'), text: first.textContent.replace(/\s+/g, ' ').trim().slice(0, 60), top: Math.round(first.getBoundingClientRect().top - body.top) };
    });
    await page.setViewportSize({ width: 1440, height: 900 });
    const pick = async (side, other) => {
      const box = await page.$eval(`table.split td.src.${side}.rem, table.split td.src.${side}.add`, (e) => { const r = e.getBoundingClientRect(); return { x: r.x + 10, y: r.y + r.height / 2 }; });
      await page.mouse.move(box.x, box.y);
      await page.mouse.down();
      await page.mouse.up();
      return { pick: await page.$eval('.code-scroll', (t) => t.dataset.pick), otherSelect: await page.$eval(`table.split td.src.${other}`, (e) => getComputedStyle(e).userSelect), ownSelect: await page.$eval(`table.split td.src.${side}`, (e) => getComputedStyle(e).userSelect) };
    };
    await page.evaluate(() => document.querySelector('.rpbody').scrollTo(0, 0));
    out.pickLeft = await pick('l', 'r');
    out.pickRight = await pick('r', 'l');
    await page.click('#layout-unified');
    await page.waitForFunction(() => !document.querySelector('table.split'));
    out.unified = { state: await state(), stored: await layout(), pressed: await page.$eval('#layout-unified', (e) => e.getAttribute('aria-pressed')) };
    await page.reload();
    await enter();
    out.reloaded = { state: await state(), stored: await layout() };
    await page.click('#layout-split');
    await page.waitForSelector('table.split');
    out.restored = { state: await state(), stored: await layout() };
    await page.setViewportSize({ width: 1100, height: 900 });
    await page.waitForFunction(() => !document.querySelector('table.split'));
    out.narrow = { state: await state(), stored: await layout() };
    await page.setViewportSize({ width: 1440, height: 900 });
    await page.waitForSelector('table.split');
    out.wide = { state: await state(), stored: await layout() };
    out.related = await page.$('#fxtab-related').then(Boolean);
    out.errors = errors;
    return out;
  },
  async blocks(browser) {
    const runs = { 10: [2, 2], 46: [4, 4], 200: [1, 2], 330: [0, 3] };
    const text = [], body = [];
    let removed = 0;
    for (let n = 1; n <= 400; n++) {
      const [rem, add] = runs[n] || [0, 0];
      for (let k = 0; k < rem; k++) { body.push(`-  old_${n}_${k} = ${k}`); removed++; }
      for (let k = 0; k < add; k++) { body.push(`+  new_${n}_${k} = ${k}`); text.push(`  new_${n}_${k} = ${k}`); }
      const wide = n % 40 === 3 ?` + ${'long_operand_'.repeat(16)}` : '';
      body.push(`   value_${n} = compute(${n})${wide}`);
      text.push(`  value_${n} = compute(${n})${wide}`);
    }
    const patch = `@@ -1,${400 + removed} +1,${text.length} @@\n${body.join('\n')}`;
    const { page, errors } = await open(browser, 1440, 900, { scheme: 'light', data: (d) => {
      d.blobs['blob-c1'] = `${text.join('\n')}\n`;
      d.commits[0].files[0].patch = patch;
      return d;
    } });
    const out = {};
    await go(page, 'commit-1/file-1');
    await page.waitForSelector('.rpbody td.src');
    out.docked = await page.evaluate(() => ({ blocks: document.querySelectorAll('.code-scroll .rblk').length, tables: document.querySelectorAll('.code-card .code-scroll table').length }));
    await page.click('.pfull');
    await page.waitForSelector('.shell.fx');
    await page.waitForSelector('.fx-main .rblk');
    const measure = () => page.evaluate(() => {
      const blocks = [...document.querySelectorAll('.fx-main .code-scroll > .rblk')];
      const isChg = (tr) => tr.classList.contains('add') || tr.classList.contains('rem') || tr.classList.contains('chg');
      const lastCode = (b) => [...b.querySelectorAll('tr[data-line]')].at(-1);
      const shown = blocks.filter((b) => b.getBoundingClientRect().top < innerHeight && b.getBoundingClientRect().bottom > 0);
      const res = {
        shownClipped: shown.some((b) => b.getBoundingClientRect().width + 1 < b.querySelector('table').offsetWidth),
        overflowing: document.querySelector('.fx-main .code-scroll').scrollWidth > document.querySelector('.fx-main .code-scroll').clientWidth,
        count: blocks.length,
        tables: blocks.map((b) => b.querySelectorAll('table').length),
        widths: blocks.map((b) => b.querySelector('table').offsetWidth),
        lnWidths: [blocks[0], blocks.at(-1)].map((b) => b.querySelector('td.ln').offsetWidth),
        splitRuns: blocks.slice(1).filter((b, i) => isChg(lastCode(blocks[i])) && isChg(b.querySelector('tr[data-line]'))).length,
        codeRows: blocks.map((b) => b.querySelectorAll('tr[data-line]').length),
        gaps: blocks.slice(1).map((b, i) => Math.round(b.getBoundingClientRect().top - blocks[i].getBoundingClientRect().bottom)),
        scrollWidth: document.querySelector('.fx-main .code-scroll').scrollWidth,
      };
      return res;
    });
    const walk = async () => {
      await page.evaluate(() => document.querySelector('.rpbody').scrollTo(0, 0));
      await page.waitForTimeout(200);
      const starts = await page.evaluate(() => {
        const trs = [...document.querySelectorAll('.fx-main .code-scroll tbody tr')];
        const run = (tr) => tr.classList.contains('add') || tr.classList.contains('rem') || tr.classList.contains('chg');
        return trs.filter((tr, i) => tr.hasAttribute('data-line') && run(tr) && !(i && run(trs[i - 1]))).map((tr) => [...tr.querySelectorAll('td.src')].map((td) => td.textContent.trim()).join('|'));
      });
      const seen = [];
      for (let i = 0; i < starts.length + 1; i++) {
        await page.click('#fx-next-change');
        await page.waitForTimeout(250);
        seen.push(await page.evaluate(() => {
          const edge = document.querySelector('.rpbody .code-head').getBoundingClientRect().bottom;
          const trs = [...document.querySelectorAll('.fx-main .code-scroll tbody tr[data-line]')];
          const hit = trs.find((tr) => Math.abs(tr.getBoundingClientRect().top - edge) < 6);
          return hit ? [...hit.querySelectorAll('td.src')].map((td) => td.textContent.trim()).join('|') : null;
        }));
      }
      return { starts, seen };
    };
    const select = async (line) => {
      await page.evaluate((n) => document.getElementById(`ln-cc1-app.rb-${n}`).scrollIntoView({ block: 'center', inline: 'start', behavior: 'instant' }), line);
      await page.click(`#ln-cc1-app\\.rb-${line}`);
      await page.waitForFunction((n) => document.querySelector('.selbar')?.closest('tr').previousElementSibling.getAttribute('data-line') === String(n), line);
      return page.evaluate(() => {
        const bar = document.querySelector('.selbar').closest('tr');
        const row = bar.previousElementSibling;
        return { line: row.getAttribute('data-line'), sameBlock: row.closest('.rblk') === bar.closest('.rblk') && !!row.closest('.rblk') };
      });
    };
    for (const layout of ['split', 'unified']) {
      await page.click(`#layout-${layout}`);
      await page.waitForSelector(layout === 'split' ? 'table.split' : 'table.fxu');
      await page.waitForSelector('.fx-main .rblk');
      out[layout] = { measure: await measure(), walk: await walk(), select: await select(layout === 'split' ? 300 : 280) };
    }
    out.errors = errors;
    return out;
  },
  async longlines(browser) {
    const runs = { 10: [2, 2], 80: [1, 2], 170: [0, 3] };
    const LONG_CTX = `  # ${'c'.repeat(396)}`, LONG_ADD = `  new_150 = '${'a'.repeat(390)}'`;
    const text = [], body = [];
    let removed = 0;
    for (let n = 1; n <= 200; n++) {
      const [rem, add] = runs[n] || [0, 0];
      for (let k = 0; k < rem; k++) { body.push(`-  old_${n}_${k} = ${k}`); removed++; }
      for (let k = 0; k < add; k++) { body.push(`+  new_${n}_${k} = ${k}`); text.push(`  new_${n}_${k} = ${k}`); }
      if (n === 150) { body.push(`+${LONG_ADD}`); text.push(LONG_ADD); }
      const line = n === 60 ? LONG_CTX : `  value_${n} = compute(${n})`;
      body.push(` ${line}`);
      text.push(line);
    }
    const patch = `@@ -1,${200 + removed} +1,${text.length} @@\n${body.join('\n')}`;
    const { page, errors } = await open(browser, 1440, 900, { scheme: 'light', data: (d) => {
      d.blobs['blob-c1'] = `${text.join('\n')}\n`;
      d.commits[0].files[0].patch = patch;
      return d;
    } });
    await go(page, 'commit-1/file-1');
    await page.waitForSelector('.rpbody td.src');
    await page.click('.pfull');
    await page.waitForSelector('.shell.fx');
    await page.click('#dv-cc1-app\\.rb-whole');
    await page.click('#layout-split');
    await page.waitForSelector('table.split');
    const setWrap = async (on) => {
      await page.setChecked('#c-panel label:has-text("Wrap long lines") input', on);
      await page.waitForSelector(on ? '.shell.wrap-lines' : '.shell:not(.wrap-lines)');
      await page.waitForSelector('.fx-main .rblk');
      await page.waitForTimeout(300);
    };
    const measure = () => page.evaluate(() => {
      const scroller = document.querySelector('.fx-main .code-scroll');
      const blocks = [...scroller.querySelectorAll(':scope > .rblk')];
      const probe = document.createElement('span');
      probe.style.cssText = 'position: absolute; visibility: hidden; width: 100ch';
      scroller.append(probe);
      const ch = probe.getBoundingClientRect().width / 100;
      probe.remove();
      const rows = [...scroller.querySelectorAll('tr[data-line]')];
      const longCells = [...scroller.querySelectorAll('td.src')].filter((td) => td.textContent.length >= 390);
      const tall = rows.filter((tr) => tr.getBoundingClientRect().height > 24);
      return {
        ch,
        scrollerRight: scroller.getBoundingClientRect().right,
        rightLn: document.querySelector('.fx-main table.split tr[data-line="1"] td.ln.r')?.getBoundingClientRect().left ?? null,
        blockWidth: blocks[0]?.getBoundingClientRect().width,
        scrollerWidth: scroller.clientWidth,
        overflowing: scroller.scrollWidth > scroller.clientWidth,
        lw: [...scroller.querySelectorAll('td.src.lw')].map((td) => td.textContent),
        longCells: longCells.map((td) => ({ lw: td.classList.contains('lw'), text: td.textContent, h: td.closest('tr').getBoundingClientRect().height })),
        tallCount: tall.length,
        tallAreLong: tall.every((tr) => [...tr.querySelectorAll('td.src')].some((td) => td.textContent.length >= 390)),
        others24: rows.filter((tr) => ![...tr.querySelectorAll('td.src')].some((td) => td.textContent.length >= 390)).every((tr) => tr.getBoundingClientRect().height === 24),
        unifiedLw: scroller.querySelectorAll('table.fxu td.src.lw').length,
        splitWidths: [...new Set(blocks.map((b) => b.querySelector('table').offsetWidth))],
      };
    });
    const scrollTo = (n) => page.evaluate((n) => document.getElementById(`ln-cc1-app.rb-${n}`).scrollIntoView({ block: 'center', behavior: 'instant' }), n);
    const out = { texts: { ctx: LONG_CTX, add: LONG_ADD } };
    await page.waitForSelector('.fx-main .rblk');
    await page.waitForTimeout(300);
    await scrollTo(60);
    await page.waitForTimeout(200);
    out.start = await measure();
    await scrollTo(150);
    await page.waitForTimeout(200);
    out.late = await measure();
    await setWrap(true);
    await scrollTo(60);
    await page.waitForTimeout(200);
    out.wrapOn = await measure();
    await setWrap(false);
    await page.click('#layout-unified');
    await page.waitForSelector('table.fxu');
    await page.waitForSelector('.fx-main .rblk');
    await page.waitForTimeout(300);
    out.unified = await measure();
    out.errors = errors;
    return out;
  },
  async progressive(browser) {
    const LAST = 3000, KEY = 'cc1-app.rb', ESC = 'cc1-app\\.rb';
    const runs = new Set([100, 700, 1300, 1900, 2500, 2900]);
    const entries = [], text = [];
    for (let n = 1; n <= LAST; n++) {
      if (runs.has(n)) {
        for (let k = 0; k < 2; k++) entries.push({ mark: '-', text: `  old_${n}_${k} = ${k}`, removed: n });
        for (let k = 0; k < 2; k++) { entries.push({ mark: '+', text: `  new_${n}_${k} = ${k}` }); text.push(`  new_${n}_${k} = ${k}`); }
      }
      const line = n % 97 === 0 ? `  # ${'a long comment that wraps when the diff is wrapped '.repeat(6)}${n}` : `  value_${n} = compute(${n})`;
      entries.push({ mark: ' ', text: line });
      text.push(line);
    }
    let oldNo = 0, newNo = 0, oldAt2900 = null;
    for (const e of entries) {
      if (e.mark !== '+') oldNo++;
      if (e.mark !== '-') newNo++;
      e.old = oldNo;
      e.new = newNo;
      if (e.removed === 2900 && oldAt2900 == null) oldAt2900 = oldNo;
    }
    const hunks = [];
    entries.forEach((e, i) => {
      if (e.mark === ' ') return;
      const from = Math.max(0, i - 3), to = Math.min(entries.length - 1, i + 3);
      if (hunks.length && from <= hunks.at(-1).to + 1) hunks.at(-1).to = to; else hunks.push({ from, to });
    });
    const patch = hunks.flatMap(({ from, to }) => {
      const slice = entries.slice(from, to + 1);
      const olds = slice.filter((e) => e.mark !== '+'), news = slice.filter((e) => e.mark !== '-');
      return [`@@ -${olds[0].old},${olds.length} +${news[0].new},${news.length} @@`, ...slice.map((e) => `${e.mark}${e.text}`)];
    }).join('\n');
    const fixture = (d) => {
      d.blobs['blob-c1'] = `${text.join('\n')}\n`;
      d.commits[0].files[0].patch = patch;
      return d;
    };
    const noIdle = (page) => page.addInitScript(() => { window.requestIdleCallback = () => 0; });
    const grabData = (page) => page.addInitScript(() => {
      const json = Response.prototype.json;
      Response.prototype.json = async function () { const v = await json.call(this); if (v && v.blobs) window.__data = v; return v; };
    });
    const scroller = '#c-panel .rpbody';
    const filled = (page) => page.waitForFunction(() => !document.querySelector('.rph'), null, { timeout: 15000 });
    const enterWhole = async (page) => {
      await go(page, 'commit-1/file-1');
      await page.waitForSelector('.rpbody td.src');
      await page.click(`#dv-${ESC}-whole`);
      await page.waitForSelector('.rpbody td.src');
    };
    const { page, errors } = await open(browser, 1440, 900, { scheme: 'light', data: fixture });
    await grabData(page);
    const out = {};
    await go(page, 'commit-1/file-1');
    await page.waitForSelector('.rpbody td.src');
    await page.click(`#dv-${ESC}-whole`);
    await page.waitForSelector('.rpbody td.src');
    out.docked = await page.evaluate(() => ({ blocks: document.querySelectorAll('.rblk').length, rph: document.querySelectorAll('.rph').length, tables: document.querySelectorAll('.code-card .code-scroll table').length }));
    const enter = await page.evaluate(async () => {
      const href = document.querySelector('.pfull').getAttribute('href');
      const heard = new Promise((resolve) => addEventListener('hashchange', resolve, { once: true }));
      location.hash = href;
      await heard;
      const box = document.querySelector('#c-panel .rpbody').getBoundingClientRect(), ph = [...document.querySelectorAll('.rph')];
      return { rph: ph.length, firstGap: ph[0] ? ph[0].getBoundingClientRect().top - box.bottom : null, blocks: document.querySelectorAll('.fx-main .rblk').length };
    });
    const started = Date.now();
    await filled(page);
    enter.fillMs = Date.now() - started;
    out.enter = enter;
    const lines = (p) => p.evaluate(({ last, key }) => {
      const missing = [];
      for (let n = 1; n <= last; n++) if (!document.getElementById(`ln-${key}-${n}`)) missing.push(n);
      return { missing: missing.slice(0, 5), count: missing.length };
    }, { last: LAST, key: KEY });
    const probe = (p) => p.evaluate(() => {
      const blocks = [...document.querySelectorAll('#c-panel .code-scroll > .rblk')];
      blocks.forEach((b, i) => { b.__probe = i; });
      return blocks.length;
    });
    const compare = (p) => p.evaluate(() => {
      const blocks = [...document.querySelectorAll('#c-panel .code-scroll > .rblk')];
      const fresh = blocks.map((b, i) => (b.__probe === i ? null : i)).filter((i) => i != null);
      const holds = (b) => !!b.querySelector('[id^="ln-"][id$="-2500"]');
      return { count: blocks.length, fresh: fresh.length, strangers: fresh.filter((i) => !holds(blocks[i]) && !blocks[i].querySelector('tr.note')).length, holdsFresh: fresh.some((i) => holds(blocks[i])), rph: document.querySelectorAll('.rph').length };
    });
    const selectAt = async (wrap) => {
      await page.locator('label:has-text("Wrap long lines") input').setChecked(wrap);
      await page.waitForTimeout(150);
      await page.evaluate((id) => document.getElementById(id).scrollIntoView({ block: 'center', inline: 'start', behavior: 'instant' }), `ln-${KEY}-2500`);
      await page.waitForTimeout(250);
      const total = await probe(page);
      const before = await page.$eval(scroller, (e) => e.scrollTop);
      const box = await page.locator(`#ln-${ESC}-2500`).boundingBox();
      await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
      await page.waitForSelector('.selbar');
      await page.waitForTimeout(300);
      const after = await page.$eval(scroller, (e) => e.scrollTop);
      const same = await compare(page);
      const barAfter = await page.evaluate(() => document.querySelector('.selbar').closest('tr').previousElementSibling.getAttribute('data-line'));
      await page.evaluate((id) => document.getElementById(id).click(), `ln-${KEY}-2500`);
      await page.waitForFunction(() => !document.querySelector('.selbar'));
      return { total, drift: Math.abs(after - before), same, barAfter, wrap };
    };
    for (const layout of ['split', 'unified']) {
      if (layout === 'unified') {
        out.enterUnified = await page.evaluate(() => {
          document.getElementById('layout-unified').click();
          return { rph: document.querySelectorAll('.rph').length, blocks: document.querySelectorAll('.fx-main .rblk').length };
        });
        await filled(page);
      }
      out[layout] = { lines: await lines(page), off: await selectAt(false), on: await selectAt(true) };
      await page.locator('label:has-text("Wrap long lines") input').setChecked(false);
    }
    await page.click('#layout-split');
    await filled(page);
    await page.evaluate(() => {
      const blob = window.__data.blobs['blob-c1'].split('\n');
      blob[999] = '  value_1000 = CHANGED';
      window.__data.blobs['blob-c1'] = blob.join('\n');
    });
    await page.locator('label:has-text("Wrap long lines") input').setChecked(true);
    await filled(page);
    out.stale = await page.evaluate(() => {
      const row = document.getElementById('ln-cc1-app.rb-1000').closest('tr');
      return { text: [...row.querySelectorAll('td.src')].map((td) => td.textContent.trim()).join('|') };
    });
    await page.locator('label:has-text("Wrap long lines") input').setChecked(false);
    await filled(page);
    await page.click(`#dv-${ESC}-changes`);
    await page.waitForSelector('button[data-skip-from]');
    out.fold = await page.evaluate(async () => {
      const btn = [...document.querySelectorAll('button[data-skip-from]')].find((b) => +b.dataset.skipFrom > 1000);
      const from = +btn.dataset.skipFrom, to = +btn.textContent.match(/lines (\d+)–(\d+)/)[2];
      const before = !!document.getElementById(`ln-cc1-app.rb-${from + 5}`);
      btn.click();
      await new Promise((resolve) => setTimeout(resolve, 100));
      return { from, to, before, focused: document.activeElement?.id === `ln-cc1-app.rb-${from}` };
    });
    await filled(page);
    out.fold.shown = await page.evaluate(({ from, to }) => {
      let missing = 0;
      for (let n = from; n <= to; n++) if (!document.getElementById(`ln-cc1-app.rb-${n}`)) missing++;
      const row = document.getElementById(`ln-cc1-app.rb-${from + 2}`)?.closest('tr');
      return { missing, text: row ? [...row.querySelectorAll('td.src')].map((td) => td.textContent.trim()).join('|') : null, still: !!document.querySelector(`[data-skip-from="${from}"]`) };
    }, out.fold);

    const relations = [{ from: { path: 'Gemfile.lock', line: 2 }, to: { path: 'app.rb', line: 2900 }, kind: 'constant', why: 'Charge', sure: true, count: 1 }];
    const linked = await open(browser, 1440, 900, { scheme: 'light', data: (d) => ({ ...fixture(d), relations, relations_source: { source: 'xref' } }) });
    await noIdle(linked.page);
    await enterWhole(linked.page);
    await linked.page.evaluate(() => { location.hash = '#commit-1/file-2/full'; });
    await linked.page.waitForSelector('#fxtab-related');
    await linked.page.click('#fxtab-related');
    await linked.page.waitForSelector('.rel-row');
    await linked.page.click('.rel-row >> nth=0');
    await linked.page.waitForSelector('.rv-right tr.focus', { timeout: 5000 }).catch(() => {});
    await linked.page.waitForTimeout(300);
    out.linked = await linked.page.evaluate(() => {
      const body = document.querySelector('.rv-right .rv-body'), sc = body.getBoundingClientRect(), row = body.querySelector('tr.focus'), r = row.getBoundingClientRect();
      return { focused: row.querySelector('[id^="ln-"]').id, onScreen: r.top >= sc.top && r.bottom <= sc.bottom, rph: body.querySelectorAll('.rph').length };
    });

    const anchored = await open(browser, 1440, 900, { scheme: 'light', data: fixture });
    await go(anchored.page, 'commit-1/file-1');
    await anchored.page.waitForSelector('.rpbody td.src');
    await anchored.page.locator('label:has-text("Wrap long lines") input').setChecked(true);
    await anchored.page.click(`#dv-${ESC}-whole`);
    await anchored.page.waitForSelector('.rpbody td.src');
    out.anchored = await anchored.page.evaluate(async () => {
      const heard = new Promise((resolve) => addEventListener('hashchange', resolve, { once: true }));
      location.hash = document.querySelector('.pfull').getAttribute('href');
      await heard;
      const sc = document.querySelector('#c-panel .rpbody');
      sc.scrollTo(0, 30000);
      const started = performance.now();
      let line = null, base = null, worst = 0;
      await new Promise((resolve) => {
        const tick = () => {
          const box = sc.getBoundingClientRect();
          if (line == null) {
            const tr = [...document.querySelectorAll('.fx-main tr[data-line]')].find((r) => { const b = r.getBoundingClientRect(); return b.top > box.top + 100 && b.bottom < box.bottom - 100; });
            if (tr) { line = tr.dataset.line; base = tr.getBoundingClientRect().top - box.top; }
          } else {
            const tr = document.querySelector(`.fx-main tr[data-line="${line}"]`);
            worst = Math.max(worst, Math.abs(tr.getBoundingClientRect().top - box.top - base));
          }
          if (!document.querySelector('.rph') || performance.now() - started > 15000) resolve(); else requestAnimationFrame(tick);
        };
        tick();
      });
      return { line, worst, rph: document.querySelectorAll('.rph').length };
    });

    const stepped = await open(browser, 1440, 900, { scheme: 'light', data: fixture });
    await noIdle(stepped.page);
    await enterWhole(stepped.page);
    await stepped.page.evaluate(() => { location.hash = document.querySelector('.pfull').getAttribute('href'); });
    await stepped.page.waitForSelector('.shell.fx .rblk');
    const tops = [], heads = [], rphs = [];
    for (let i = 0; i < 8; i++) {
      await stepped.page.click('#fx-next-change');
      await stepped.page.waitForTimeout(150);
      const at = await stepped.page.evaluate(() => {
        const sc = document.querySelector('#c-panel .rpbody'), edge = sc.querySelector('.code-head').getBoundingClientRect().bottom;
        const trs = [...document.querySelectorAll('.fx-main .code-scroll tbody tr[data-line]')];
        const hit = trs.find((tr) => Math.abs(tr.getBoundingClientRect().top - edge) < 6);
        return { top: sc.scrollTop, text: hit ? [...hit.querySelectorAll('td.src')].map((td) => td.textContent.trim()).join('|') : null };
      });
      tops.push(at.top);
      heads.push(at.text);
      rphs.push(await stepped.page.evaluate(() => document.querySelectorAll('.rph').length));
    }
    out.stepped = { tops, heads, rphs };
    out.errors = [...errors, ...linked.errors, ...anchored.errors, ...stepped.errors];
    return out;
  },
  async predraw(browser) {
    const synth = (last, tag, runs) => {
      const entries = [];
      for (let n = 1; n <= last; n++) {
        if (runs.includes(n)) {
          entries.push({ mark: '-', text: `  old_${tag}_${n} = 0` });
          entries.push({ mark: '+', text: `  new_${tag}_${n} = 0` });
        }
        entries.push({ mark: ' ', text: `  ${tag}_${n} = compute(${n})` });
      }
      let oldNo = 0, newNo = 0;
      for (const e of entries) {
        if (e.mark !== '+') oldNo++;
        if (e.mark !== '-') newNo++;
        e.old = oldNo;
        e.new = newNo;
      }
      const hunks = [];
      entries.forEach((e, i) => {
        if (e.mark === ' ') return;
        const from = Math.max(0, i - 3), to = Math.min(entries.length - 1, i + 3);
        if (hunks.length && from <= hunks.at(-1).to + 1) hunks.at(-1).to = to; else hunks.push({ from, to });
      });
      const patch = hunks.flatMap(({ from, to }) => {
        const slice = entries.slice(from, to + 1);
        const olds = slice.filter((e) => e.mark !== '+'), news = slice.filter((e) => e.mark !== '-');
        return [`@@ -${olds[0].old},${olds.length} +${news[0].new},${news.length} @@`, ...slice.map((e) => `${e.mark}${e.text}`)];
      }).join('\n');
      return { patch, text: `${entries.filter((e) => e.mark !== '-').map((e) => e.text).join('\n')}\n` };
    };
    const fixture = (secondLines) => {
      const first = synth(3000, 'value', [100, 1500, 2900]), second = synth(secondLines, 'item', [50, 900, 1800]);
      return (d) => {
        d.blobs['blob-c1'] = first.text;
        d.blobs['blob-c2b'] = second.text;
        d.commits[0].files[0].patch = first.patch;
        d.commits[0].files.splice(1, 0, { path: 'second.rb', status: 'modified', patch: second.patch, blob: 'blob-c2b' });
        return d;
      };
    };
    const instrument = (page) => page.addInitScript(() => {
      window.__queued = 0;
      window.__slices = [];
      const idle = window.requestIdleCallback.bind(window);
      window.requestIdleCallback = (f, o) => {
        window.__queued++;
        return idle((d) => {
          window.__queued--;
          const started = performance.now();
          f(d);
          window.__slices.push({ ms: performance.now() - started, rph: document.querySelectorAll('.rph').length });
        }, o);
      };
    });
    const noIdle = (page) => page.addInitScript(() => { window.requestIdleCallback = () => 0; });
    const done = (page) => page.waitForFunction(() => !document.querySelector('.rph') && window.__queued === 0, null, { timeout: 90000 });
    const prepare = async (page, layout) => {
      await go(page, 'commit-1/file-2');
      await page.waitForSelector('.rpbody td.src');
      await page.click('#dv-cc1-second\\.rb-whole');
      await page.waitForSelector('.rpbody td.src');
      await page.evaluate(() => { location.hash = '#commit-1/file-1?diff=whole'; });
      await page.waitForSelector('#dv-cc1-app\\.rb-whole[aria-pressed=true]');
      await page.waitForSelector('.rpbody td.src');
      await page.evaluate(() => { location.hash = '#commit-1/file-1/full?diff=whole'; });
      await page.waitForSelector('.shell.fx .rblk');
      await page.click(`#layout-${layout}`);
      await page.waitForSelector(layout === 'split' ? 'table.split' : 'table.fxu');
    };
    const switchTo = (page) => page.evaluate(() => {
      const real = window.requestIdleCallback;
      window.requestIdleCallback = () => 0;
      document.getElementById('cf-1').click();
      const box = document.querySelector('#c-panel .rpbody').getBoundingClientRect();
      const now = {
        rph: document.querySelectorAll('.rph').length,
        blocks: document.querySelectorAll('#c-panel .code-scroll > .rblk').length,
        onFile2: !!document.getElementById('ln-cc1-second.rb-1'),
        firstScreenRph: [...document.querySelectorAll('.rph')].filter((p) => { const r = p.getBoundingClientRect(); return r.bottom > box.top && r.top < box.bottom; }).length,
        hl: document.querySelectorAll('#c-panel td.src.hl').length
      };
      window.requestIdleCallback = real;
      return now;
    });
    const out = {};
    const errors = [];
    for (const layout of ['split', 'unified']) {
      const warm = await open(browser, 1440, 900, { scheme: 'light', data: fixture(2000) });
      let release;
      const gate = new Promise((resolve) => { release = resolve; });
      await warm.page.route(/shiki-[0-9a-f]{16}\.js$/, async (route) => { await gate; await route.fallback(); });
      await instrument(warm.page);
      await prepare(warm.page, layout);
      await done(warm.page);
      release();
      await warm.page.waitForSelector('#c-panel td.src.hl');
      const settled = await warm.page.evaluate(() => {
        const firstEmpty = window.__slices.findIndex((x) => x.rph === 0);
        return { slices: window.__slices.length, fillSlices: firstEmpty + 1, predrawSlices: window.__slices.length - firstEmpty - 1, longest: Math.max(...window.__slices.map((x) => x.ms)) };
      });
      const now = await switchTo(warm.page);
      await warm.page.waitForFunction(() => document.querySelectorAll('#c-panel td.src.hl').length > 0, null, { timeout: 10000 }).catch(() => {});
      await warm.page.waitForTimeout(300);
      const later = await warm.page.evaluate(() => {
        const box = document.querySelector('#c-panel .rpbody').getBoundingClientRect();
        const cells = [...document.querySelectorAll('#c-panel td.src[data-hl]')].filter((c) => { const r = c.getBoundingClientRect(); return r.bottom > box.top && r.top < box.bottom; });
        return { visible: cells.length, coloured: cells.filter((c) => c.classList.contains('hl')).length };
      });
      out[layout] = { settled, now, later };
      errors.push(...warm.errors);

      const cold = await open(browser, 1440, 900, { scheme: 'light', data: fixture(2000) });
      await noIdle(cold.page);
      await prepare(cold.page, layout);
      out[layout].cold = await switchTo(cold.page);
      errors.push(...cold.errors);
    }
    const capped = await open(browser, 1440, 900, { scheme: 'light', data: fixture(18500) });
    await instrument(capped.page);
    await prepare(capped.page, 'split');
    await capped.page.waitForFunction(() => !document.querySelector('.rph'), null, { timeout: 30000 });
    await capped.page.evaluate(() => { window.__first = [...document.querySelectorAll('#c-panel .code-scroll > .rblk')].filter((b) => !b.querySelector('tr.note')); });
    await done(capped.page);
    await capped.page.locator('label:has-text("Wrap long lines") input').setChecked(true);
    out.capped = { first: await capped.page.evaluate(() => window.__first.length) };
    out.capped.kept = await capped.page.evaluate(() => {
      const now = new Set(document.querySelectorAll('#c-panel .code-scroll > .rblk'));
      return { kept: window.__first.filter((b) => now.has(b)).length, rph: document.querySelectorAll('.rph').length };
    });
    out.capped.drawn = await switchTo(capped.page);
    errors.push(...capped.errors);
    out.errors = errors;
    return out;
  },
  async fileOrder(browser) {
    const cassette = 'spec/cassettes/Checkout/charges_once.yml';
    const { page, errors } = await open(browser, 1440, 900, { data: (d) => {
      d.commits[0].files.unshift({ path: cassette, status: 'added', patch: '@@ -0,0 +1 @@\n+x', blob: null });
      return d;
    } });
    await go(page, 'commit-1');
    const rows = () => page.$$eval('.ov-list .ov-row', (els) => els.map((e) => e.title).filter(Boolean));
    const out = { list: await rows(), errors: [] };
    await page.click(`.ov-list .ov-row[title="${out.list[0]}"]`);
    out.nextAfterFirst = await page.$eval('#c-next', (e) => e.textContent).catch(() => null);
    await page.click(`.ov-list .ov-row[title="${out.list[out.list.length - 1]}"]`);
    out.nextAfterLast = await page.$('#c-next') ? 'shown' : null;
    out.cassette = cassette;
    out.errors = errors;
    return out;
  },
  async leftStatus(browser) {
    const out = { errors: [] };
    const rows = (page) => page.$$eval('#side a.side-c', (els) => els.map((r) => ({
      badge: r.querySelector('.cs')?.className ?? null, text: r.querySelector('.cs')?.textContent.trim() ?? null,
      read: r.querySelector('.ychip')?.childNodes[1]?.textContent ?? null, marks: r.querySelectorAll('.side-dots > *').length,
      changed: r.querySelector('.side-changed')?.textContent ?? null, current: r.getAttribute('aria-current'),
    })));
    const markRead = async (page) => {
      await go(page, 'commit-2');
      await page.click('.ov-head .btn.you');
      await page.waitForFunction(() => document.querySelector('nav.abar button[aria-label="Read, mark unread"]'));
    };
    const first = await open(browser, 1440, 900);
    await go(first.page, 'review');
    out.start = await rows(first.page);
    out.asksLine = await first.page.$('.side-asks').then(Boolean);
    await go(first.page, 'commit-2');
    out.openRow = await rows(first.page);
    await markRead(first.page);
    await go(first.page, 'review');
    out.afterRead = await rows(first.page);
    out.errors.push(...first.errors);
    const msgs = [{ who: 'me', text: 'is this logged twice?', at: '2026-11-20T10:00:00Z' }];
    const asked = await open(browser, 1440, 900, { extra: [
      { collection: 'threads', id: 'tq1', version: 1, data: { id: 'tq1', anchor: { kind: 'line', commit: 'c2', path: 'lib/log.rb', start: 2, end: 2, line_text: 'b' }, status: 'held', messages: msgs } },
    ] });
    await markRead(asked.page);
    await go(asked.page, 'review');
    out.question = await rows(asked.page);
    out.errors.push(...asked.errors);
    const moved = await open(browser, 1440, 900, { extra: [
      { collection: 'pushes', id: 'log', version: 1, data: { pushes: [{ at: '2026-01-02T00:00:00Z', before: 'h0', head: 'c2', kind: 'force_push', n: 2, source: 'timeline', commits: [{ sha: 'c1', title: 'Charge once' }, { sha: 'c2', title: 'Log the charge' }],
        changes: [{ sha: 'c1', from: 'c0', kind: 'rewritten', plus: 1, minus: 0, title: 'Charge once' }, { sha: 'c2', from: 'c2', kind: 'unchanged', plus: 0, minus: 0, title: 'Log the charge' }] }] } },
      { collection: 'viewed', id: 'old-app', version: 1, data: { path: 'app.rb', commit: 'c0', at: '2026-01-01T00:00:00Z' } },
    ] });
    await go(moved.page, 'review');
    out.changed = (await rows(moved.page))[0].changed;
    out.errors.push(...moved.errors);
    return out;
  },
  async toCheck(browser) {
    const T0 = '2026-11-20T10:00:00Z';
    const missing = 'dead0001beef';
    const gh = (id, author, commit, extra = {}) => ({ collection: 'findings', id, version: 1, data: { id, source: 'github', author, label: 'comment', subject: `${id} subject`, explanation: '',
      file: 'app.rb', line: 2, commit, decision: 'open', body: `${id} body`, url: `https://github.example/c/${id}`, ...extra } });
    const ghDoc = (id, author, extra = {}) => ({ collection: 'gh', id, version: 1, data: { state: 'posted', author, created_at: T0, ...extra } });
    const f1 = docs.find((d) => d.collection === 'findings' && d.id === 'f1');
    const extra = [
      { collection: 'github', id: 'snapshot', version: 1, data: { viewer: 'me' } },
      { ...f1, version: 2, data: { ...f1.data, done_at: '2026-11-21T10:00:00Z' } },
      ghDoc('f1', 'me'),
      gh('gh-10', 'bob', missing), ghDoc('gh-10', 'bob'),
      gh('gh-11', 'coderabbitai[bot]', missing), ghDoc('gh-11', 'coderabbitai[bot]'),
      gh('gh-12', 'bob', 'c2'), ghDoc('gh-12', 'bob'),
      { collection: 'assess', id: 'reply-gh-12-1', version: 1, data: { thread: 'gh-12', reply_decision: 'open', draft_reply: 'Good point, fixing.' } },
      gh('gh-13', 'bob', 'c2'), ghDoc('gh-13', 'bob'),
      { collection: 'assess', id: 'reply-gh-13-1', version: 1, data: { thread: 'gh-13', reply_decision: 'approved', reply_body: 'Done.', draft_reply: 'Done.' } },
      { collection: 'gh_reply', id: 'reply-gh-13-1', version: 1, data: { state: 'posted', created_at: '2026-11-21T10:00:00Z' } },
      gh('gh-14', 'bob', 'c2'), ghDoc('gh-14', 'bob', { resolved: true, resolved_at: '2026-11-21T10:00:00Z' }),
      gh('gh-15', 'bob', 'c2', { decision: 'dropped', dropped_at: '2026-11-21T10:00:00Z' }), ghDoc('gh-15', 'bob'),
    ];
    const out = { errors: [] };
    const shots = process.env.SHOT_DIR;
    const first = await open(browser, 1440, 900, { extra });
    await go(first.page, 'commit-1');
    await first.page.click('.ov-head .btn.you');
    await first.page.waitForSelector('#side .ychip.full');
    await first.page.goto(`${PAGE}#to-check`);
    await first.page.waitForSelector('.tc-grid');
    const read = (page) => page.evaluate(() => {
      const rows = [...document.querySelectorAll('.tc-grid[id^="tc-"]')].map((r) => ({ id: r.id.slice(3), text: r.textContent }));
      const side = [...document.querySelectorAll('#side a.side-c')].map((r) => ({ badge: r.querySelector('.cs')?.className, text: r.querySelector('.tt')?.textContent }));
      const items = [...document.querySelectorAll('#side a.side-f')].map((a) => ({ href: a.getAttribute('href'), text: a.textContent }));
      const group = [...document.querySelectorAll('#side .eyebrow')].some((e) => e.textContent === 'Not on a commit');
      return { rows, side, items, group, fits: document.documentElement.scrollWidth <= document.documentElement.clientWidth };
    });
    const wide = await read(first.page);
    out.toCheck = wide.rows.map((r) => r.id);
    out.draftLines = wide.rows.filter((r) => r.text.includes('Draft reply waiting for your review')).map((r) => r.id);
    out.rebuildLines = wide.rows.filter((r) => /On dead0001be, a commit this page does not have: the page is behind the pull request head and needs a rebuild\./.test(r.text)).map((r) => r.id);
    out.outdatedWord = wide.rows.some((r) => /outdated/.test(r.text));
    out.rows = wide.side;
    out.group = wide.group;
    out.rebuildItems = wide.items.filter((x) => x.text.includes('needs rebuild')).map((x) => x.href);
    out.wideFits = wide.fits;
    if (shots) {
      fs.mkdirSync(shots, { recursive: true });
      await first.page.screenshot({ path: path.join(shots, 'to-check-1440.png'), fullPage: true });
      await first.page.locator('#side').screenshot({ path: path.join(shots, 'left-column-1440.png') });
    }
    out.errors.push(...first.errors);
    const phone = await open(browser, 390, 844, { extra, mobile: true });
    await phone.page.goto(`${PAGE}#to-check`);
    await phone.page.waitForSelector('.tc-grid[id^="tc-"]');
    out.phoneFits = (await read(phone.page)).fits;
    if (shots) await phone.page.screenshot({ path: path.join(shots, 'to-check-390.png'), fullPage: true });
    await go(phone.page, 'review');
    await phone.page.click('.cbar');
    await phone.page.waitForSelector('#side.open');
    out.phoneSideFits = (await read(phone.page)).fits;
    if (shots) await phone.page.screenshot({ path: path.join(shots, 'left-column-390.png') });
    out.errors.push(...phone.errors);
    return out;
  },
  async resolvedOnGitHub(browser) {
    const T0 = '2026-11-20T10:00:00Z';
    const gh = (id, line) => ({ collection: 'findings', id, version: 1, data: { id, source: 'github', author: 'bob', label: 'comment', subject: `${id} subject`, explanation: '',
      file: 'app.rb', line, commit: 'c2', decision: 'open', body: `${id} body`, url: `https://github.example/c/${id}` } });
    const ghDoc = (id, extra = {}) => ({ collection: 'gh', id, version: 1, data: { state: 'posted', author: 'bob', created_at: T0, ...extra } });
    const resolved = { resolved: true, resolved_at: '2026-11-21T10:00:00Z' };
    const extra = [
      { collection: 'github', id: 'snapshot', version: 1, data: { viewer: 'me' } },
      gh('gh-20', 4), ghDoc('gh-20', resolved),
      gh('gh-21', 3), ghDoc('gh-21', { ...resolved, replies: [{ author: 'bob', body: 'One more thing', created_at: '2026-11-22T10:00:00Z' }] }),
      gh('gh-22', 2), ghDoc('gh-22'),
    ];
    const { page, errors } = await open(browser, 1440, 900, { extra });
    const seen = () => page.evaluate(() => ({
      side: [...document.querySelectorAll('#side a.side-f')].map((a) => a.getAttribute('href')),
      sideText: document.querySelector('#side')?.textContent || '',
      overview: [...document.querySelectorAll('a.ov-row')].map((a) => a.getAttribute('href')),
      ends: Object.fromEntries([...document.querySelectorAll('a.ov-row')].map((a) => [a.getAttribute('href'), a.querySelector('.ov-end')?.textContent || null])),
      amberEnds: (() => {
        const probe = document.body.appendChild(Object.assign(document.createElement('span'), { style: 'color: var(--amber-ink)' }));
        const amber = getComputedStyle(probe).color;
        probe.remove();
        return [...document.querySelectorAll('a.ov-row .ov-end')].filter((e) => getComputedStyle(e).color === amber).map((e) => e.closest('a').getAttribute('href'));
      })(),
      panel: document.querySelector('.rslot')?.textContent || '',
    }));
    const out = { errors };
    await go(page, 'commit-2');
    await page.waitForSelector('a.ov-row');
    out.commit = await seen();
    await go(page, 'finding-gh-22');
    out.other = await seen();
    await page.goto(`${PAGE}#to-check`);
    await page.waitForSelector('.tc-grid');
    out.toCheck = await page.$$eval('.tc-grid[id^="tc-"]', (rows) => rows.map((r) => r.id.slice(3)));
    await go(page, 'finding-gh-20');
    out.direct = await page.evaluate(() => document.querySelector('h1')?.textContent || '');
    return out;
  },
  async commitsBar(browser) {
    const out = { errors: [] };
    for (const [width, mobile] of [[1440, false], [1100, false], [390, true]]) {
      const { page, errors } = await open(browser, width, 900, { mobile });
      await go(page, 'review');
      const bar = await page.evaluate(() => {
        const b = document.querySelector('.cbar');
        return b && { display: getComputedStyle(b).display, text: b.querySelector('.cbar-t')?.textContent, dots: [...b.querySelectorAll('.cdot')].map((d) => d.className) };
      });
      const r = { bar };
      if (bar && bar.display !== 'none') {
        await page.click('.cbar');
        await page.waitForSelector('#side.open');
        r.drawer = await page.$$eval('#side.open a.side-c .cs', (els) => els.map((e) => e.className));
        r.visible = await page.$eval('#side', (e) => getComputedStyle(e).display !== 'none');
      }
      out[width] = r;
      out.errors.push(...errors);
    }
    return out;
  },
  async replyPreview(browser) {
    const text = '**bold** and `code`';
    const extra = [{ collection: 'assess', id: 'reply-gh-9-1', version: 1, data: { thread: 'gh-9', reply_decision: 'open', reply_body: text } }];
    const { page, errors } = await open(browser, 1440, 900, { extra });
    const out = {};
    await go(page, 'finding-gh-9');
    await page.waitForSelector('#rep-reply-gh-9-1');
    const toggle = page.locator('#f-thread button', { hasText: 'GitHub preview' });
    out.before = await toggle.getAttribute('aria-pressed');
    await toggle.click();
    await page.waitForSelector('#f-thread .ctext strong');
    out.pressed = await toggle.getAttribute('aria-pressed');
    out.strong = await page.$eval('#f-thread .ctext strong', (e) => e.textContent);
    out.code = await page.$eval('#f-thread .ctext code', (e) => e.textContent);
    out.textarea = await page.$('#rep-reply-gh-9-1').then(Boolean);
    await toggle.click();
    await page.waitForSelector('#rep-reply-gh-9-1');
    out.after = await toggle.getAttribute('aria-pressed');
    out.restored = await page.inputValue('#rep-reply-gh-9-1');
    out.errors = errors;
    return out;
  },
  async unchangedFile(browser) {
    const f1 = docs.find((d) => d.collection === 'findings' && d.id === 'f1');
    const finding = (id, file, commit) => ({ ...f1, id, data: { ...f1.data, id, file, line: 2, commit, side: null, start_line: null } });
    const extra = [finding('fu1', 'lib/untouched.rb', 'c2'), finding('fu2', 'lib/untouched.rb', 'c1'), finding('fu3', 'lib/nolink.rb', 'c2'), finding('fu4', 'lib/elsewhere.rb', 'c2')];
    const ref = (sha, path) => [`https://github.com/acme/shop/blob/${sha}/${path}#L2`, { path, sha, blob: `${sha}:${path}`, start: 2, end: 2 }];
    const data = (d) => ({ ...d,
      blobs: { ...d.blobs, 'b0:lib/untouched.rb': 'one\ntwo\nthree\n', 'zz9:lib/elsewhere.rb': 'old\nolder\n' },
      refs: { ...d.refs, ...Object.fromEntries([ref('b0', 'lib/untouched.rb'), ref('zz9', 'lib/elsewhere.rb')]) } });
    const { page, errors } = await open(browser, 1440, 900, { extra, data });
    const out = {};
    for (const id of ['fu1', 'fu2', 'fu3', 'fu4']) {
      await go(page, `finding-${id}`);
      await page.waitForSelector('#f-panel .code-card');
      out[id] = await page.$eval('#f-panel .code-card', (card) => ({
        head: card.querySelector('.code-head .muted')?.textContent || null,
        empty: card.querySelector('p.muted.pad')?.textContent || null,
        lines: [...card.querySelectorAll('[id^="ln-"]')].map((r) => `${r.id.split('-').pop()}${r.closest('tr')?.classList.contains('focus') ? '*' : ''}`),
        text: [...card.querySelectorAll('[id^="ln-"]')].map((r) => r.closest('tr').textContent.replace(/\s+/g, ' ').trim()) }));
    }
    out.errors = errors;
    return out;
  },
  async replyPreviewAddress(browser) {
    const reply = (id, thread, round, body) => ({ collection: 'assess', id, version: 1, data: { thread, round, verdict: 'fixed', reply_decision: 'open', reply_body: body } });
    const extra = [{ collection: 'assess', id: 'reply-gh-9-1', version: 1, data: { thread: 'gh-9', reply_decision: 'open', reply_body: '**bold** reply' } },
      { collection: 'round', id: '2', version: 1, data: { round: 2, specs: 'ran', static: false, counts: {}, head: 'c2' } },
      reply('r2-1', 'gh-31', 2, '**first** reply'), reply('r2-2', 'gh-32', 2, '**second** reply')];
    const st = (page) => page.evaluate(() => ({ hash: location.hash, history: history.length }));
    const shown = (page) => page.evaluate(() => ({ hash: location.hash, pressed: [...document.querySelectorAll('button')].filter((b) => b.textContent === 'GitHub preview').map((b) => b.getAttribute('aria-pressed')),
      boxes: [...document.querySelectorAll('textarea[id^="rep-"]')].map((t) => t.id), strong: [...document.querySelectorAll('.ctext strong')].map((s) => s.textContent) }));
    const cold = async (hash, sel) => {
      const c = await open(browser, 1440, 900, { extra });
      await c.page.goto(`${PAGE}${hash}`);
      await c.page.waitForSelector(sel);
      const value = await shown(c.page);
      out.errors.push(...c.errors);
      await c.page.close();
      return value;
    };
    const { page, errors } = await open(browser, 1440, 900, { extra });
    const out = { errors };
    const toggle = (scope, n) => page.locator(`${scope} button`, { hasText: 'GitHub preview' }).nth(n).click();

    await go(page, 'finding-gh-9');
    await page.waitForSelector('#rep-reply-gh-9-1');
    out.finding = await st(page);
    await toggle('#f-thread', 0);
    await page.waitForFunction(() => location.hash.includes('preview='));
    out.findingOn = await st(page);
    out.findingCold = await cold(out.findingOn.hash, '#f-thread .ctext strong');
    await toggle('#f-thread', 0);
    await page.waitForFunction(() => !location.hash.includes('preview='));
    out.findingOff = await st(page);

    await page.goto(`${PAGE}#round-2`);
    await page.waitForSelector('#rep-r2-2');
    out.round = await st(page);
    await toggle('.main', 0);
    await page.waitForFunction(() => location.hash.includes('preview=r2-1'));
    out.roundFirst = await st(page);
    await toggle('.main', 1);
    await page.waitForFunction(() => location.hash.includes('r2-2'));
    out.roundBoth = await st(page);
    out.roundCold = await cold(out.roundBoth.hash, '.ctext strong');
    await toggle('.main', 0);
    await page.waitForFunction(() => !location.hash.includes('r2-1'));
    out.roundSecond = await shown(page);
    out.roundSecondHistory = (await st(page)).history;
    return out;
  },
  async replyFinalize(browser) {
    const id = 'reply-gh-9-1';
    const extra = [{ collection: 'assess', id, version: 1, data: { thread: 'gh-9', reply_decision: 'open', reply_body: 'Fixed in **latest**' } }];
    const { page, errors } = await open(browser, 1440, 900, { extra });
    const out = {};
    const mine = () => writes.filter((w) => w.collection === 'assess' && w.id === id);
    const state = async () => ({ pill: await page.$eval('#f-thread .msg .pill', (e) => e.textContent), textarea: await page.$(`#rep-${id}`).then(Boolean),
      strong: await page.$('#f-thread .ctext strong').then(Boolean), buttons: await page.$$eval('#f-thread .msg button', (els) => els.map((e) => e.textContent)),
      orphanLabels: await page.$$eval('#f-thread label[for]', (els) => els.filter((e) => !document.getElementById(e.htmlFor)).length) });
    await go(page, 'finding-gh-9');
    await page.waitForSelector(`#rep-${id}`);
    await page.click(`#rep-finalize-${id}`);
    await page.waitForSelector('#f-thread .ctext strong');
    out.finalized = await state();
    out.finalizeWrite = mine().at(-1).data;
    await page.click(`#rep-unfinalize-${id}`);
    await page.waitForSelector(`#rep-${id}`);
    out.unfinalized = await state();
    out.unfinalizeWrite = mine().at(-1).data;
    await page.click(`#rep-finalize-${id}`);
    await page.waitForSelector('#f-thread .ctext strong');
    await page.click(`#rep-drop-${id}`);
    await page.waitForSelector(`#rep-${id}`);
    out.dropWrite = mine().at(-1).data;
    const empty = await open(browser, 1440, 900, { extra: [{ collection: 'assess', id, version: 1, data: { thread: 'gh-9', reply_decision: 'open' } }] });
    await go(empty.page, 'finding-gh-9');
    await empty.page.waitForSelector(`#rep-${id}`);
    out.emptyDisabled = await empty.page.$eval(`#rep-finalize-${id}`, (b) => ({ disabled: b.disabled, title: b.title }));
    out.errors = [...errors, ...empty.errors];
    return out;
  },
  async replyFinalizeSettles(browser) {
    const id = 'reply-gh-9-1';
    const extra = [
      { collection: 'github', id: 'snapshot', version: 1, data: { viewer: 'me' } },
      { ...docs.find((d) => d.collection === 'findings' && d.id === 'gh-9'), version: 2, data: { ...docs.find((d) => d.collection === 'findings' && d.id === 'gh-9').data, commit: 'c2' } },
      { collection: 'gh', id: 'gh-9', version: 1, data: { state: 'posted', author: 'ann', created_at: '2026-11-20T10:00:00Z' } },
      { collection: 'assess', id, version: 1, data: { thread: 'gh-9', reply_decision: 'approved', reply_body: 'Fixed in latest' } },
    ];
    const { page, errors } = await open(browser, 1440, 900, { extra });
    const out = {};
    const row = () => page.$eval('#side a.side-c[href="#commit-2"]', (r) => ({ chips: [...r.querySelectorAll('.side-count')].map((c) => c.textContent), cs: r.querySelector('.cs')?.className ?? null }));
    const chipsOf = (p) => p.$eval('#side a.side-c[href="#commit-1"]', (r) => [...r.querySelectorAll('.side-count')].map((c) => c.textContent));
    await go(page, 'review');
    await page.waitForSelector('#side a.side-c[href="#commit-2"] .side-count');
    out.before = await row();
    out.ownDraft = await chipsOf(page);
    const f1 = docs.find((d) => d.collection === 'findings' && d.id === 'f1');
    const fin = await open(browser, 1440, 900, { extra: [{ ...f1, version: 2, data: { ...f1.data, finalized: true, finalized_at: '2026-11-20T10:00:00Z' } }] });
    await go(fin.page, 'review');
    await fin.page.waitForSelector('#side a.side-c[href="#commit-1"]');
    out.ownFinalized = await chipsOf(fin.page);
    errors.push(...fin.errors);
    await go(page, 'finding-gh-9');
    await page.waitForSelector(`#rep-finalize-${id}`);
    await page.click(`#rep-finalize-${id}`);
    await page.waitForSelector(`#rep-unfinalize-${id}`);
    await page.evaluate(() => { location.hash = '#review'; });
    await page.waitForSelector('#side a.side-c[href="#commit-2"]');
    out.after = await row();
    out.errors = errors;
    return out;
  },
  async topLevelReplies(browser) {
    const snapshot = { viewer: 'me', reviews: [{ author: 'sam', state: 'COMMENTED', submitted_at: '2026-12-01T10:00:00Z', url: 'https://github.com/r55' }],
      comments: [{ key: 'review-55', author: 'sam', body: 'Fine overall', url: 'https://github.com/r55', created_at: '2026-12-01T10:00:00Z' },
        { key: 'issue-11', author: 'alex', body: 'The QA steps skip the **cart**', url: 'https://github.com/i11', created_at: '2026-12-01T09:00:00Z' }] };
    const extra = [{ collection: 'github', id: 'snapshot', version: 1, data: snapshot },
      { collection: 'assess', id: 'reply-issue-11-1', version: 1, data: { comment: 'issue-11', reply_decision: 'open', reply_body: 'Added a cart step' } }];
    const { page, errors } = await open(browser, 1440, 900, { extra });
    const out = {};
    const norm = (t) => t.replace(/\s+/g, ' ').trim();
    await go(page, 'review');
    await page.waitForSelector('#gh-reviews');
    out.order = await page.$$eval('#gh-reviews > .stack > .row strong', (els) => els.map((e) => e.textContent));
    out.bold = await page.$eval('#tl-issue-11 .ctext strong', (e) => e.textContent);
    out.draftBox = await page.$('#rep-reply-issue-11-1').then(Boolean);
    out.approveLabel = await page.$eval('#rep-approve-reply-issue-11-1', (e) => e.textContent);
    out.samBoxVisible = await page.isVisible('#rep-reply-review-55-1');
    out.postEnabledBefore = await page.$$eval('button.sbtn.post', (els) => els.map((e) => !e.disabled));
    await page.click('#tl-review-55-reply');
    await page.fill('#rep-reply-review-55-1', 'Thanks');
    await page.waitForTimeout(1200);
    out.focus = await page.evaluate(() => document.activeElement?.id);
    out.newWrite = writes.filter((w) => w.collection === 'assess' && w.id === 'reply-review-55-1').map((w) => ({ op: w.op, data: w.data })).at(-1);
    await page.click('#rep-approve-reply-issue-11-1');
    await page.waitForFunction(() => document.querySelector('#tl-issue-11 .pill.edit'));
    out.approvedPill = await page.$eval('#tl-issue-11 .msg .pill', (e) => e.textContent);
    out.postEnabled = await page.$$eval('button.sbtn.post', (els) => els.map((e) => !e.disabled));
    out.countLine = await page.$eval('.pr-count', (e) => e.textContent);
    out.approveWrite = writes.filter((w) => w.collection === 'assess' && w.id === 'reply-issue-11-1').at(-1).data;
    out.blocks = await page.$$eval('.ov h3.eyebrow', (els) => els.map((e) => e.textContent));
    out.topRow = await page.$$eval('.ov li', (els) => els.map((e) => e.textContent.replace(/\s+/g, ' ').trim()).filter((t) => t.includes('cart step')));
    await page.evaluate(() => { location.hash = '#to-check'; });
    await page.waitForSelector('[id^="tc-reply-"]');
    out.drafts = await page.$$eval('h2', (els) => els.map((e) => e.textContent).filter((t) => t.startsWith('Drafts')));
    out.draftRows = await page.$$eval('[id^="tc-reply-"]', (els) => els.map((e) => e.innerText.replace(/\s+/g, ' ').trim()));
    out.errors = errors;
    return out;
  },
  async reviewReplies(browser) {
    const extra = [
      { collection: 'assess', id: 'reply-gh-9-1', version: 1, data: { thread: 'gh-9', reply_decision: 'approved', reply_body: 'Page reply text' } },
      { collection: 'assess', id: 'r2-0', version: 1, data: { thread: 'gh-9', round: 2, reply_decision: 'approved', reply_body: 'Round reply text' } },
    ];
    const { page, errors } = await open(browser, 1440, 900, { extra });
    const out = {};
    await go(page, 'review');
    const link = (text) => page.locator('li', { hasText: text }).locator('a').first();
    await page.waitForSelector('li >> text=Page reply text');
    out.page = { text: await link('Page reply text').textContent(), href: await link('Page reply text').getAttribute('href') };
    out.round = { text: await link('Round reply text').textContent(), href: await link('Round reply text').getAttribute('href') };
    await link('Page reply text').click();
    await page.waitForSelector('#rep-reply-gh-9-1');
    out.hash = await page.evaluate(() => location.hash);
    out.errors = errors;
    return out;
  },
  async related(browser) {
    const relations = [
      { from: { path: 'app.rb', line: 3 }, to: { path: 'lib/log.rb', line: 3 }, kind: 'constant', why: 'a very long constant name that would otherwise push the row wider than a phone screen can show', sure: true, count: 2 },
      { from: { path: 'lib/log.rb', line: 1 }, to: { path: 'app.rb', line: 2 }, kind: 'tests', why: 'LogTest', sure: true, count: 1 },
      { from: { path: 'app.rb', line: 3 }, to: { path: 'Gemfile.lock', line: 2 }, kind: 'method', why: 'charge', sure: false, basis: 'guess', count: 1 },
      { from: { path: 'app.rb', line: 1 }, to: { path: 'config/missing.rb', line: null }, kind: 'route', why: 'orders', sure: true, count: 1 },
    ];
    const data = (d) => ({ ...d, relations, relations_source: { source: 'xref', walk_errors: 2 }, rewritten_commits: [{ sha: 'zzz', title: 'Old', message: 'Old\n', files: [{ path: 'app.rb', status: 'modified', patch: '@@ -1 +1 @@\n-a\n+b', blob: null }] }] });
    const norm = (t) => t.replace(/\s+/g, ' ').trim();
    const rows = (page) => page.$$eval('.rel-row', (els) => els.map((e) => ({ tag: e.tagName, text: e.innerText.replace(/\s+/g, ' ').trim(), tall: e.getBoundingClientRect().height >= 44 })));
    const heads = (page) => page.$$eval('.rel-pane h3', (els) => els.map((e) => e.textContent.trim()));
    const scope = (page) => page.$$eval('.rel-head .tabs[aria-label="Which files"] button', (els) => els.map((e) => `${e.textContent.trim()}:${e.getAttribute('aria-pressed')}`));
    const selected = (page) => page.$$eval('.ptab', (els) => els.filter((e) => e.getAttribute('aria-selected') === 'true').map((e) => e.id));
    const focused = (page) => page.evaluate(() => document.activeElement.id);
    const text = (page, sel) => page.$(sel).then((e) => (e ? e.innerText().then(norm) : null));
    const stored = (page) => page.evaluate(() => localStorage.getItem('review-page:file-tab'));
    const out = {};
    const wide = await open(browser, 1440, 900, { data });
    await go(wide.page, 'commit-1');
    out.tabs = await wide.page.$$eval('.ptabs [role=tab]', (els) => els.map((e) => e.innerText.replace(/\s+/g, ' ').trim()));
    out.nameInBody = await wide.page.$eval('#c-panel-h', (e) => !!e.closest('.rpbody'));
    out.pillLabel = await wide.page.getAttribute('#ftab-related .rel-pill', 'aria-label');
    out.fileTab = await selected(wide.page);
    await wide.page.click('#ftab-related');
    out.stored = await stored(wide.page);
    out.relatedTab = await selected(wide.page);
    out.scope = await scope(wide.page);
    out.partial = await text(wide.page, '.rel-head .muted');
    out.heads = await heads(wide.page);
    out.sep = await wide.page.$$eval('.rel-sep', (els) => els.map((e) => e.textContent.trim()));
    out.rows = await rows(wide.page);
    out.maybeStyle = await wide.page.$eval('.rel-li.maybe', (e) => getComputedStyle(e).borderLeftStyle);
    out.tagText = await text(wide.page, '.rel-tag');
    out.detailBefore = await text(wide.page, '.rel-detail');
    await wide.page.click('.rel-tag');
    out.expanded = await wide.page.getAttribute('.rel-tag', 'aria-expanded');
    out.detail = await text(wide.page, '.rel-detail');
    await wide.page.click('.rel-tag');
    out.detailAfter = await text(wide.page, '.rel-detail');
    await wide.page.click('.rel-head .tabs[aria-label="Which files"] button >> nth=1');
    out.allScope = await scope(wide.page);
    out.allHeads = await heads(wide.page);
    out.chips = await wide.page.$$eval('.rel-in', (els) => els.length);
    out.allRows = await rows(wide.page);
    await wide.page.click('.rel-head .tabs[aria-label="Which files"] button >> nth=0');
    await wide.page.click('.rel-li.maybe .rel-row');
    await wide.page.waitForFunction(() => document.activeElement.id === 'ln-cc1-Gemfile.lock-2');
    out.sameCommit = { panel: await wide.page.getAttribute('#c-panel-h .pathv', 'title'), tab: await selected(wide.page), stored: await stored(wide.page), back: await text(wide.page, '#rel-back'),
      note: await text(wide.page, '#rel-note'), backBeforeName: await wide.page.evaluate(() => { const b = document.getElementById('rel-back'); return !!(b.compareDocumentPosition(document.getElementById('c-panel-h')) & Node.DOCUMENT_POSITION_FOLLOWING); }) };
    await wide.page.click('#rel-back');
    out.backed = { tab: await selected(wide.page), panel: await wide.page.getAttribute('#c-panel-h .pathv', 'title'), chip: await wide.page.$('#rel-back').then(Boolean) };
    await wide.page.click('#ftab-file');
    out.noChipAfterBack = await wide.page.$('#rel-back').then(Boolean);
    await wide.page.click('#ftab-related');
    await wide.page.reload();
    await wide.page.waitForSelector('.rel-pane');
    out.reloaded = await selected(wide.page);
    await wide.page.click('.rel-row >> nth=0');
    await wide.page.waitForFunction(() => document.activeElement.id === 'ln-cc2-lib/log.rb-3');
    out.otherCommit = { panel: await wide.page.getAttribute('#c-panel-h .pathv', 'title'), hash: await wide.page.evaluate(() => location.hash), tab: await selected(wide.page), back: await text(wide.page, '#rel-back'), note: await text(wide.page, '#rel-note') };
    await wide.page.click('#rel-back');
    await wide.page.waitForFunction(() => location.hash.startsWith('#commit-1/file-1?tab=related'));
    out.otherBacked = { panel: await wide.page.getAttribute('#c-panel-h .pathv', 'title'), tab: await selected(wide.page) };
    await wide.page.click('#ftab-related');
    await wide.page.click('.rel-row >> nth=0');
    await wide.page.waitForFunction(() => location.hash.startsWith('#commit-2/file-1?tab=file'));
    await wide.page.click('.ov-list .ov-row >> nth=0');
    out.pickedByHand = await wide.page.$('#rel-back').then(Boolean);
    await wide.page.goto(`${PAGE}#rewritten-zzz`);
    await wide.page.waitForSelector('strong:has-text("Removed commit")');
    out.rewritten = await wide.page.$('.ptablist [role=tab]').then(Boolean);
    const phone = await open(browser, 390, 844, { data });
    await phone.page.goto(`${PAGE}#commit-1/file-1`);
    await phone.page.waitForSelector('.fp-tabs');
    out.phoneBetween = await phone.page.evaluate(() => { const d = document.querySelector('.fp-tabs'); return [d.previousElementSibling.className, d.nextElementSibling.className]; });
    await phone.page.click('#ftab-related');
    out.phoneRows = await rows(phone.page);
    out.phoneWidth = await phone.page.evaluate(() => [document.documentElement.scrollWidth, innerWidth]);
    await phone.page.click('.rel-row >> nth=0');
    await phone.page.waitForSelector('.rvp-bar');
    out.phoneRoute = await relPage(phone.page);
    await phone.page.click('#rvp-back');
    await phone.page.waitForSelector('.rel-pane');
    out.phoneBack = { hash: await phone.page.evaluate(() => location.hash), tab: await selected(phone.page), title: await phone.page.getAttribute('.fp-h1', 'title') };
    await phone.page.click('.rel-li.maybe .rel-tag');
    out.phoneWidthOpen = await phone.page.evaluate(() => [document.documentElement.scrollWidth, innerWidth]);
    out.errors = [...wide.errors, ...phone.errors];
    return out;
  },
  async relatedOutside(browser) {
    const text = `${[...Array(200)].map((_, n) => `y${n + 1}`).join('\n')}\n`;
    const relations = [
      { from: { path: 'app.rb', line: 3 }, to: { path: 'lib/log.rb', line: 3 }, kind: 'constant', why: 'Log', sure: true, count: 1 },
      { from: { path: 'app.rb', line: 1 }, to: { path: 'config/missing.rb', line: 150 }, kind: 'route', why: 'orders', sure: true, count: 1 },
      { from: { path: 'app.rb', line: 2 }, to: { path: 'spec/x_spec.rb', line: 1 }, kind: 'tests', why: 'XSpec', sure: true, count: 1 },
      { from: { path: 'app.rb', line: 3 }, to: { path: 'lib/gone.rb', line: 2 }, kind: 'method', why: 'charge', sure: false, basis: 'guess', count: 1 },
    ];
    const outside = { 'config/missing.rb': 'rel-0000000000000001.txt', 'lib/gone.rb': 'rel-0000000000000002.txt' };
    const files = { 'rel-0000000000000001.txt': { contentType: 'text/plain', body: text }, 'rel-0000000000000002.txt': { status: 404, contentType: 'text/plain', body: 'nope' } };
    const data = (d) => ({ ...d, relations, relations_source: { source: 'xref', walk_errors: 0, outside } });
    const norm = (t) => t.replace(/\s+/g, ' ').trim();
    const text1 = (page, sel) => page.$(sel).then((e) => (e ? e.innerText().then(norm) : null));
    const rows = (page) => page.$$eval('.rel-row', (els) => els.map((e) => ({ tag: e.tagName, text: e.innerText.replace(/\s+/g, ' ').trim() })));
    const selected = (page) => page.$$eval('.ptab', (els) => els.filter((e) => e.getAttribute('aria-selected') === 'true').map((e) => e.id));
    const fits = (page) => page.evaluate(() => [document.documentElement.scrollWidth, innerWidth]);
    const shaded = (page) => page.$$eval('tr.focus', (els) => els.map((e) => e.dataset.line));
    const probe = () => ({ focused: document.activeElement.id, top: Math.round(document.activeElement.getBoundingClientRect().top), height: innerHeight });
    const fetched = [];
    const out = {};
    const wide = await open(browser, 1440, 900, { data, files, fetched });
    await go(wide.page, 'commit-1');
    await wide.page.click('#ftab-related');
    await wide.page.click('.rel-head .tabs[aria-label="Which files"] button >> nth=1');
    out.rows = await rows(wide.page);
    await wide.page.click('.rel-row:has-text("missing.rb")');
    await wide.page.waitForFunction(() => document.activeElement.id === 'ln-out-config/missing.rb-150');
    out.opened = { hash: await wide.page.evaluate(() => location.hash), panel: await wide.page.getAttribute('#c-panel-h .pathv', 'title'), shaded: await shaded(wide.page),
      lines: await wide.page.$$eval('.code-card tr', (els) => els.length), tag: await text1(wide.page, '.code-head .muted'), link: await wide.page.getAttribute('.code-head a[target=_blank]', 'href'),
      dir: await text1(wide.page, '.code-head .pathv'), back: await text1(wide.page, '#rel-back'), note: await text1(wide.page, '#rel-note'), where: await wide.page.evaluate(probe) };
    await wide.page.click('#rel-back');
    await wide.page.waitForFunction(() => location.hash.startsWith('#commit-1/file-1?tab=related'));
    out.backed = { tab: await selected(wide.page), panel: await wide.page.getAttribute('#c-panel-h .pathv', 'title'), chip: await wide.page.$('#rel-back').then(Boolean) };
    await wide.page.click('.rel-row:has-text("missing.rb")');
    await wide.page.waitForSelector('.code-card tr.focus');
    out.fetchedOnce = [...fetched];
    await wide.page.click('#rel-back');
    await wide.page.click('.rel-li.maybe .rel-row');
    await wide.page.waitForSelector('.code-card [role=alert]');
    out.failed = { message: await text1(wide.page, '.code-card [role=alert]'), note: await text1(wide.page, '#rel-note') };
    await wide.page.click('#rel-back');
    await wide.page.click('.rel-row:has-text("missing.rb")');
    await wide.page.waitForSelector('.code-card tr.focus');
    await wide.page.click('#cf-0');
    out.pickedByHand = { hash: await wide.page.evaluate(() => location.hash), outside: await wide.page.$('.code-head .muted').then(Boolean) };
    await go(wide.page, 'commit-1');
    await wide.page.click('#ftab-related');
    await wide.page.click('#open-graph');
    await wide.page.waitForSelector('.rel-svg .rg-node');
    await wide.page.click('.rel-head .tabs[aria-label="Which files"] button >> nth=1');
    await wide.page.waitForSelector('.rg-node[data-path="config/missing.rb"]');
    out.graph = await wide.page.$$eval('.rg-node:not(.focus)', (els) => els.map((e) => [e.dataset.path, e.getAttribute('role')]).sort());
    await wide.page.click('.rg-node[data-path="config/missing.rb"]');
    await wide.page.waitForFunction(() => location.hash.includes('rel=config'));
    await wide.page.waitForSelector('.rel-view .rv-right');
    out.graphOpened = { rel: await wide.page.evaluate(() => new URLSearchParams(location.hash.split('?')[1]).get('rel')), right: await text1(wide.page, '.rv-right .rv-ph'), picked: await wide.page.$$eval('.rg-node.picked', (els) => els.map((e) => e.dataset.path)) };
    const phone = await open(browser, 390, 844, { data, files, fetched });
    await phone.page.goto(`${PAGE}#commit-1/file-1`);
    await phone.page.waitForSelector('.fp-tabs');
    await phone.page.click('#ftab-related');
    await phone.page.click('.rel-head .tabs[aria-label="Which files"] button >> nth=1');
    await phone.page.click('.rel-row:has-text("missing.rb")');
    await phone.page.waitForSelector('.rvp-bar');
    await focusShown(phone.page);
    out.phoneOpened = { ...(await relPage(phone.page)), fits: await fits(phone.page) };
    await phone.page.click('.rv-right .rv-ph a');
    await phone.page.waitForFunction(() => document.activeElement.id === 'ln-out-config/missing.rb-150');
    out.phoneLinked = { hash: await phone.page.evaluate(() => location.hash), title: await phone.page.getAttribute('.fp-h1', 'title'), back: await phone.page.$('#rel-back').then(Boolean), shaded: await shaded(phone.page), fits: await fits(phone.page) };
    await phone.page.reload();
    await phone.page.waitForSelector('.code-card tr.focus');
    await phone.page.waitForFunction(() => document.activeElement.id === 'ln-out-config/missing.rb-150');
    out.phoneReloaded = { hash: await phone.page.evaluate(() => location.hash), title: await phone.page.getAttribute('.fp-h1', 'title'), shaded: await shaded(phone.page), back: await phone.page.$('#rel-back').then(Boolean), fits: await fits(phone.page), where: await phone.page.evaluate(probe) };
    await phone.page.goto(`${PAGE}#commit-1/file-1`);
    await phone.page.waitForSelector('.fp-tabs');
    await phone.page.click('#ftab-related');
    await phone.page.click('.rel-head .tabs[aria-label="Which files"] button >> nth=1');
    await phone.page.click('.rel-row:has-text("missing.rb")');
    await phone.page.waitForSelector('#rvp-back');
    await phone.page.click('#rvp-back');
    await phone.page.waitForSelector('.rel-pane');
    out.phoneBack = { hash: await phone.page.evaluate(() => location.hash), tab: await selected(phone.page), title: await phone.page.getAttribute('.fp-h1', 'title') };
    out.errors = [...wide.errors, ...phone.errors];
    return out;
  },
  async relatedGems(browser) {
    const text = `${[...Array(20)].map((_, n) => `g${n + 1}`).join('\n')}\n`;
    const relations = [
      { from: { path: 'app.rb', line: 3 }, to: { path: 'lib/log.rb', line: 3 }, kind: 'constant', why: 'Log', sure: true, count: 1 },
      { from: { path: 'app.rb', line: 3 }, to: { path: 'lib/gone.rb', line: 2 }, kind: 'method', why: 'charge', sure: false, basis: 'guess', count: 1 },
      { from: { path: 'app.rb', line: 2 }, to: { gem: 'solidus_core-4.8.1', path: 'lib/spree/core.rb', line: 7 }, kind: 'method', why: 'Spree.config', sure: false, basis: 'gem', count: 2 },
      { from: { path: 'app.rb', line: 1 }, to: { gem: 'sidekiq-pro-7.3.0', path: 'lib/sidekiq/pro.rb', line: 1 }, kind: 'method', why: 'Sidekiq::Pro', sure: false, basis: 'gem', count: 1 },
      { from: { path: 'app.rb', line: 1 }, to: { gem: 'solidus_core-4.8.1', path: 'lib/spree/only.rb', line: 1 }, kind: 'tests', why: 'Only', sure: false, basis: 'gem', count: 1 },
    ];
    const outside = { 'gem:solidus_core-4.8.1/lib/spree/core.rb': 'rel-0000000000000003.txt', 'gem:solidus_core-4.8.1/lib/spree/only.rb': 'rel-0000000000000004.txt' };
    const files = { 'rel-0000000000000003.txt': { contentType: 'text/plain', body: text }, 'rel-0000000000000004.txt': { contentType: 'text/plain', body: text } };
    const data = (d) => ({ ...d, relations, relations_source: { source: 'xref', walk_errors: 0, outside } });
    const norm = (t) => t.replace(/\s+/g, ' ').trim();
    const text1 = (page, sel) => page.$(sel).then((e) => (e ? e.innerText().then(norm) : null));
    const texts = (page, sel) => page.$$eval(sel, (els) => els.map((e) => e.innerText.replace(/\s+/g, ' ').trim()));
    const out = {};
    const wide = await open(browser, 1440, 900, { data, files });
    await go(wide.page, 'commit-1');
    await wide.page.click('#ftab-related');
    out.pill = await text1(wide.page, '#ftab-related');
    out.thisPr = await texts(wide.page, '.rel-row');
    await wide.page.click('.rel-head .tabs[aria-label="Which files"] button >> nth=1');
    out.scope = await texts(wide.page, '.rel-head .tabs[aria-label="Which files"] button');
    out.heads = await wide.page.$$eval('.rel-group .eyebrow', (els) => els.map((e) => e.textContent));
    out.sep = await wide.page.$$eval('.rel-sep', (els) => els.map((e) => e.textContent));
    out.order = await wide.page.$$eval('.rel-group', (groups) => groups.map((g) => [...g.querySelectorAll('.rel-row')].map((e) => e.innerText.replace(/\s+/g, ' ').trim())));
    out.rows = await wide.page.$$eval('.rel-li.maybe', (els) => els.map((li) => ({ row: li.querySelector('.rel-row').tagName, tag: li.querySelector('.rel-tag').tagName, tagText: li.querySelector('.rel-tag').innerText, detail: !!li.querySelector('.rel-detail'), controls: li.querySelector('.rel-tag').getAttribute('aria-controls') })));
    await wide.page.click('.rel-tag.static >> nth=0');
    out.afterTagClick = await wide.page.$('.rel-detail').then(Boolean);
    await wide.page.click('.rel-row:has-text("core.rb")');
    await wide.page.waitForFunction(() => document.activeElement.id === 'ln-out-gem:solidus_core-4.8.1/lib/spree/core.rb-7');
    out.opened = { hash: await wide.page.evaluate(() => location.hash), panel: await wide.page.getAttribute('#c-panel-h .pathv', 'title'), note: await text1(wide.page, '#gem-note'),
      link: await wide.page.$('.code-head a[target=_blank]').then(Boolean), notInPr: await wide.page.$$eval('.code-head .muted', (els) => els.map((e) => e.innerText)),
      dir: await text1(wide.page, '.code-head .pathv'), back: await text1(wide.page, '#rel-back'), relNote: await wide.page.$('#rel-note').then(Boolean), lines: await wide.page.$$eval('.code-card tr', (els) => els.length) };
    await wide.page.click('#rel-back');
    await wide.page.waitForFunction(() => !location.hash.includes('/outside-') && !document.getElementById('rel-back'));
    out.backed = { tab: await wide.page.$$eval('.ptab',(els) => els.filter((e) => e.getAttribute('aria-selected') === 'true').map((e) => e.id)), panel: await wide.page.getAttribute('#c-panel-h .pathv', 'title') };
    await wide.page.click('#open-graph');
    await wide.page.waitForSelector('.rel-svg .rg-node');
    await wide.page.click('.rel-head .tabs[aria-label="Which files"] button >> nth=1');
    await wide.page.waitForSelector('.rg-node[data-path="lib/gone.rb"]');
    out.graph = await wide.page.$$eval('.rg-node:not(.focus)', (els) => els.map((e) => e.dataset.path).sort());
    const phone = await open(browser, 390, 844, { data, files });
    await phone.page.goto(`${PAGE}#commit-1/file-1`);
    await phone.page.waitForSelector('.fp-tabs');
    await phone.page.click('#ftab-related');
    await phone.page.click('.rel-head .tabs[aria-label="Which files"] button >> nth=1');
    await phone.page.click('.rel-row:has-text("core.rb")');
    await phone.page.waitForSelector('.rvp-bar');
    await focusShown(phone.page);
    out.phoneOpened = { ...(await relPage(phone.page)), fits: await phone.page.evaluate(() => [document.documentElement.scrollWidth, innerWidth]) };
    out.errors = [...wide.errors, ...phone.errors];
    return out;
  },
  async relatedGraph(browser) {
    const longPath = 'app/components/layouts/checkouts/step_component/step_component_with_a_long_name.html.erb';
    const relations = [
      { from: { path: 'app.rb', line: 3 }, to: { path: 'lib/log.rb', line: 3 }, kind: 'constant', why: 'Log', sure: true, count: 2 },
      { from: { path: 'lib/log.rb', line: 1 }, to: { path: 'app.rb', line: 2 }, kind: 'tests', why: 'LogTest', sure: true, count: 1 },
      { from: { path: 'app.rb', line: 3 }, to: { path: 'Gemfile.lock', line: 2 }, kind: 'method', why: 'charge', sure: false, basis: 'guess', count: 1 },
      { from: { path: 'app.rb', line: 1 }, to: { path: 'config/missing.rb', line: null }, kind: 'route', why: 'orders', sure: true, count: 1 },
      { from: { path: 'spec/app_spec.rb', line: 1 }, to: { path: 'app.rb', line: 1 }, kind: 'tests', why: 'App', sure: true, count: 1 },
      { from: { path: longPath, line: 1 }, to: { path: 'app.rb', line: 1 }, kind: 'renders', why: 'app', sure: false, basis: 'regex', count: 1 },
    ];
    const data = (d) => ({ ...d, relations, relations_source: { source: 'xref', walk_errors: 0 } });
    const view = (page) => page.$$eval('.rel-head .tabs[aria-label="Related view"] button', (els) => els.map((e) => `${e.textContent.trim()}:${e.getAttribute('aria-pressed')}`));
    const nodes = (page) => page.$$eval('.rel-svg .rg-node:not(.focus)', (els) => els.map((e) => ({ path: e.dataset.path, link: e.getAttribute('tabindex') === '0', role: e.getAttribute('role'), label: e.getAttribute('aria-label'),
      dashed: e.querySelector('rect').getAttribute('stroke-dasharray') })));
    const edges = (page) => page.$$eval('.rel-svg .rg-edge', (els) => els.map((e) => ({ other: e.dataset.other, dashed: getComputedStyle(e).strokeDasharray !== 'none', both: e.hasAttribute('marker-start') })));
    const words = (page) => page.$$eval('.rel-svg .rg-w', (els) => els.map((e) => ({ text: e.textContent, italic: getComputedStyle(e).fontStyle })));
    const selected = (page) => page.$$eval('.ptab', (els) => els.filter((e) => e.getAttribute('aria-selected') === 'true').map((e) => e.id));
    const fits = (page) => page.evaluate(() => [document.documentElement.scrollWidth, innerWidth]);
    const strayPaths = (page) => page.$$eval('.rel-svg text', (els) => els.filter((e) => e.textContent.includes('/') && !e.closest('.pathv')).map((e) => e.textContent));
    const out = {};
    const wide = await open(browser, 1440, 900, { data });
    await go(wide.page, 'commit-1');
    await wide.page.click('#ftab-related');
    out.listFirst = { view: await view(wide.page), svg: await wide.page.$('.rel-svg').then(Boolean), rows: await wide.page.$$eval('.rel-row', (els) => els.length) };
    await wide.page.click('#open-graph');
    await wide.page.waitForSelector('.rel-svg .rg-node');
    out.graph = { view: await view(wide.page), stored: await wide.page.evaluate(() => localStorage.getItem('review-page:related-graph')), list: await wide.page.$('.rel-list').then(Boolean),
      label: await wide.page.getAttribute('.rel-svg [role=group]', 'aria-label'), nodes: await nodes(wide.page), edges: await edges(wide.page), words: await words(wide.page), stray: await strayPaths(wide.page) };
    out.focusDashed = await wide.page.$eval('.rel-svg .rg-node.focus rect', (e) => e.getAttribute('stroke-dasharray'));
    out.svgFits = await wide.page.$eval('.rel-svg', (e) => e.getBoundingClientRect().width <= e.parentElement.clientWidth);
    await wide.page.click('.rel-head .tabs[aria-label="Which files"] button >> nth=1');
    out.all = { scope: await wide.page.$$eval('.rel-head .tabs[aria-label="Which files"] button', (els) => els.map((e) => e.getAttribute('aria-pressed'))), nodes: await nodes(wide.page), edges: await edges(wide.page), words: await words(wide.page), stray: await strayPaths(wide.page) };
    out.allNames = await wide.page.$$eval('.rel-svg .rg-name', (els) => els.map((e) => e.textContent));
    await wide.page.reload();
    await wide.page.waitForSelector('.rel-pane');
    out.reloaded = { view: await view(wide.page), svg: await wide.page.$('.rel-svg').then(Boolean) };
    await wide.page.click('.rel-head .tabs[aria-label="Which files"] button >> nth=0');
    const rel = (page) => page.evaluate(() => new URLSearchParams(location.hash.split('?')[1]).get('rel'));
    const heads = (page) => page.$$eval('.rv-ph a, .rv-ph .rv-name', (els) => els.map((e) => e.textContent));
    await wide.page.click('.rel-svg .rg-link[data-path="Gemfile.lock"]');
    await wide.page.waitForSelector('.rel-view');
    out.clicked = { hash: await wide.page.evaluate(() => location.hash.split('?')[0]), rel: await rel(wide.page), heads: await heads(wide.page), picked: await wide.page.$$eval('.rg-node.picked', (els) => els.map((e) => e.dataset.path)) };
    await wide.page.focus('.rel-svg .rg-link[data-path="lib/log.rb"]');
    await wide.page.keyboard.press('Enter');
    await wide.page.waitForFunction(() => location.hash.includes('rel=lib'));
    await wide.page.waitForSelector('.rel-view');
    out.entered = { hash: await wide.page.evaluate(() => location.hash.split('?')[0]), rel: await rel(wide.page), heads: await heads(wide.page), picked: await wide.page.$$eval('.rg-node.picked', (els) => els.map((e) => e.dataset.path)) };
    await wide.page.click('.topbar .tb-dk a.icbtn');
    await wide.page.waitForSelector('.fx-main .code-head');
    out.backToGraph = { rel: await rel(wide.page), view: await view(wide.page), svg: await wide.page.$('.rel-svg').then(Boolean), relView: await wide.page.$('.rel-view').then(Boolean) };
    await wide.page.click('.rel-head .tabs[aria-label="Related view"] button >> nth=0');
    await wide.page.waitForSelector('.rel-list');
    out.backToList = { view: await view(wide.page), svg: await wide.page.$('.rel-svg').then(Boolean) };
    const phone = await open(browser, 390, 844, { data });
    await phone.page.goto(`${PAGE}#commit-1/file-1`);
    await phone.page.waitForSelector('.fp-tabs');
    await phone.page.click('#ftab-related');
    await phone.page.click('.rel-head .tabs[aria-label="Related view"] button >> nth=1');
    await phone.page.waitForSelector('.rel-svg');
    out.phoneThisPr = { nodes: (await nodes(phone.page)).length, fits: await fits(phone.page) };
    await phone.page.click('.rel-head .tabs[aria-label="Which files"] button >> nth=1');
    out.phoneAll = { nodes: (await nodes(phone.page)).length, fits: await fits(phone.page), stray: await strayPaths(phone.page), cut: await phone.page.$$eval('.rel-svg .rg-name', (els) => els.some((e) => e.textContent.endsWith('…'))) };
    await phone.page.click('.rel-svg .rg-link[data-path="lib/log.rb"]');
    await phone.page.waitForSelector('.rvp-bar');
    out.phoneOpened = await relPage(phone.page);
    out.errors = [...wide.errors, ...phone.errors];
    return out;
  },
  async phoneRelation(browser) {
    const relations = [
      { from: { path: 'app.rb', line: 3 }, to: { path: 'lib/log.rb', line: 3 }, kind: 'constant', why: 'Log', sure: true, count: 2 },
      { from: { path: 'lib/log.rb', line: 1 }, to: { path: 'app.rb', line: 2 }, kind: 'tests', why: 'LogTest', sure: true, count: 1 },
      { from: { path: 'app.rb', line: 3 }, to: { path: 'Gemfile.lock', line: 2 }, kind: 'method', why: 'charge', sure: false, basis: 'guess', count: 1 },
    ];
    const data = (d) => ({ ...d, relations, relations_source: { source: 'xref', walk_errors: 0 } });
    const hash = (page) => page.evaluate(() => location.hash);
    const store = (page) => page.evaluate(() => ['review-page:file-tab', 'review-page:related-graph'].map((k) => localStorage.getItem(k)));
    const hist = (page) => page.evaluate(() => history.length);
    const selected = (page) => page.$$eval('.ptab', (els) => els.filter((e) => e.getAttribute('aria-selected') === 'true').map((e) => e.id));
    const view = (page) => page.$$eval('.rel-head .tabs button', (els) => els.map((e) => `${e.textContent.trim()}:${e.getAttribute('aria-pressed')}`));
    const out = {};
    const { page, errors } = await open(browser, 390, 844, { data });
    await page.goto(`${PAGE}#commit-1/file-1`);
    await page.waitForFunction(() => location.hash.includes('tab=file'));
    out.entered = await hash(page);
    const seed = await open(browser, 390, 844, { data });
    await seed.page.addInitScript(() => { localStorage.setItem('review-page:file-tab', 'related'); localStorage.setItem('review-page:related-graph', '1'); });
    await seed.page.goto(`${PAGE}#commit-1/file-1`);
    await seed.page.waitForFunction(() => location.hash.includes('scope=this'));
    out.seeded = { hash: await hash(seed.page), tab: await selected(seed.page), view: await view(seed.page) };
    await page.click('#ftab-related');
    await page.waitForFunction(() => location.hash.includes('scope=this'));
    out.related = { hash: await hash(page), tab: await selected(page) };
    await page.click('.rel-head .tabs[aria-label="Related view"] button >> nth=1');
    await page.waitForSelector('.rel-svg .rg-node');
    out.graph = { hash: await hash(page), view: await view(page), stored: await store(page) };
    const before = await hist(page);
    await page.click('.rel-svg .rg-link[data-path="lib/log.rb"]');
    await page.waitForSelector('.rvp-bar');
    await focusShown(page);
    out.opened = { ...(await relPage(page)), grew: (await hist(page)) - before, from: await page.evaluate(() => history.state?.from), stored: await store(page),
      bar: await page.$eval('.rvp-bar', (e) => { const r = e.getBoundingClientRect(); return [Math.round(r.top), getComputedStyle(e).position]; }),
      buttons: await page.$$eval('.rvp-bar button', (els) => els.map((e) => `${e.id}:${e.getAttribute('aria-label')}:${e.disabled}`)), sideways: await page.evaluate(() => [document.documentElement.scrollWidth, innerWidth]) };
    const first = await hash(page);
    await page.click('#rvp-next');
    await page.waitForFunction(() => document.querySelector('.rvp-t2').textContent === 'Relation 2 of 2');
    await focusShown(page);
    out.down = { ...(await relPage(page)), same: (await hist(page)) === before + 1, changed: (await hash(page)) !== first,
      buttons: await page.$$eval('.rvp-bar button', (els) => els.map((e) => `${e.id}:${e.disabled}`)) };
    await page.click('#rvp-prev');
    await page.waitForFunction(() => document.querySelector('.rvp-t2').textContent === 'Relation 1 of 2');
    out.up = { hash: await hash(page), same: (await hist(page)) === before + 1 };
    await page.click('#rvp-back');
    await page.waitForSelector('.rel-svg .rg-node');
    out.back = { hash: await hash(page), view: await view(page), svg: await page.$('.rvp-bar').then((e) => !e), tab: await selected(page) };
    await page.click('.rel-svg .rg-link[data-path="lib/log.rb"]');
    await page.waitForSelector('.rvp-bar');
    const address = await page.evaluate(() => location.href);
    const fresh = await open(browser, 390, 844, { data });
    await fresh.page.goto(address);
    await fresh.page.waitForSelector('.rvp-bar');
    await focusShown(fresh.page);
    const freshHist = await hist(fresh.page);
    out.fresh = { ...(await relPage(fresh.page)), stored: await store(fresh.page), keys: await fresh.page.evaluate(() => Object.keys(localStorage).filter((k) => k.startsWith('review-page:'))) };
    await fresh.page.click('#rvp-back');
    await fresh.page.waitForSelector('.rel-pane');
    out.freshBack = { hash: await hash(fresh.page), same: (await hist(fresh.page)) === freshHist, bar: await fresh.page.$('.rvp-bar').then(Boolean), svg: await fresh.page.$('.rel-svg').then(Boolean) };
    await fresh.page.goto(`${PAGE}#commit-1/file-1?tab=related&view=list&scope=this&rel=nope%2Fnothing.rb`);
    await fresh.page.waitForSelector('.rel-pane');
    out.stale = { bar: await fresh.page.$('.rvp-bar').then(Boolean), tab: await selected(fresh.page), tabs: await fresh.page.$('.fp-tabs').then(Boolean) };
    await fresh.page.goto(`${PAGE}#commit-1/file-1?tab=related&view=list&scope=this`);
    await fresh.page.waitForSelector('.rel-list');
    await fresh.page.click('.rel-row >> nth=0');
    await fresh.page.waitForSelector('.rvp-bar');
    await focusShown(fresh.page);
    out.listRow = await relPage(fresh.page);
    out.errors = [...errors, ...fresh.errors, ...seed.errors];
    return out;
  },
  async commitAddress(browser) {
    const relations = [
      { from: { path: 'app.rb', line: 3 }, to: { path: 'lib/log.rb', line: 3 }, kind: 'constant', why: 'Log', sure: true, count: 2 },
      { from: { path: 'lib/log.rb', line: 1 }, to: { path: 'app.rb', line: 2 }, kind: 'tests', why: 'LogTest', sure: true, count: 1 },
    ];
    const data = (d) => {
      d.commits[0].files.push({ path: 'lib/log.rb', status: 'added', patch: '@@ -0,0 +1 @@\n+x', blob: null });
      return { ...d, relations, relations_source: { source: 'xref', walk_errors: 0 } };
    };
    const extra = [{ collection: 'pushes', id: 'log', version: 1, data: { pushes: [{ at: '2026-01-02T00:00:00Z', before: 'h0', head: 'c2', kind: 'force_push', n: 2, source: 'timeline', commits: [{ sha: 'c1', title: 'Charge once' }, { sha: 'c2', title: 'Log the charge' }],
      changes: [{ sha: 'c1', from: 'c0', kind: 'rewritten', plus: 1, minus: 0, title: 'Charge once' }, { sha: 'c2', from: 'c2', kind: 'unchanged', plus: 0, minus: 0, title: 'Log the charge' }] }] } }];
    const state = (page) => page.evaluate(() => ({ hash: location.hash, history: history.length,
      file: document.getElementById('c-panel-h')?.textContent.trim() ?? null,
      seg: [...document.querySelectorAll('[aria-label="Diff to show"] [aria-selected=true]')].map((e) => e.textContent.trim()),
      panel: [...document.querySelectorAll('.ptab[aria-selected=true]')].map((e) => e.id),
      pressed: [...document.querySelectorAll('.rel-head .tabs button[aria-pressed=true]')].map((e) => e.textContent.trim()),
      keys: Object.keys(localStorage).filter((k) => k.startsWith('review-page:')).sort() }));
    const run = async (width) => {
      const out = {};
      const { page, errors } = await open(browser, width, 900, { data, extra });
      await go(page, 'commit-1');
      await page.waitForFunction(() => location.hash.includes('tab=file'));
      out.start = await state(page);
      await page.click('#cf-2');
      await page.waitForFunction(() => location.hash.includes('file-3'));
      out.file = await state(page);
      await page.click('#ftab-related');
      await page.waitForFunction(() => location.hash.includes('scope=this'));
      out.related = await state(page);
      await page.click('.rel-head .tabs[aria-label="Which files"] button >> nth=1');
      await page.waitForFunction(() => location.hash.includes('scope=all'));
      out.all = await state(page);
      const graph = await page.$('.rel-head .tabs[aria-label="Related view"]');
      out.hasGraph = !!graph;
      if (graph) {
        await page.click('.rel-head .tabs[aria-label="Related view"] button >> nth=1');
        await page.waitForSelector('.rel-svg .rg-node');
        out.graph = await state(page);
        out.nodes = await page.$$eval('.rel-svg .rg-link', (els) => els.map((e) => e.dataset.path));
      }
      out.address = await page.evaluate(() => location.hash);
      const cold = await open(browser, width, 900, { data, extra });
      await go(cold.page, out.address.slice(1));
      await cold.page.waitForSelector('.rel-pane');
      out.cold = await state(cold.page);
      out.coldGraph = !!(await cold.page.$('.rel-svg .rg-node'));
      await page.click('[aria-label="Diff to show"] button >> nth=1');
      await page.waitForFunction(() => location.hash.includes('push=2'));
      out.push = await state(page);
      const pushed = await open(browser, width, 900, { data, extra });
      await go(pushed.page, out.push.hash.slice(1));
      await pushed.page.waitForSelector('[aria-label="Diff to show"]');
      out.pushCold = await state(pushed.page);
      await pushed.page.click('[aria-label="Diff to show"] button >> nth=0');
      await pushed.page.waitForFunction(() => !location.hash.includes('push='));
      out.whole = await state(pushed.page);
      out.errors = [...errors, ...cold.errors, ...pushed.errors];
      return out;
    };
    return { wide: await run(1440), tablet: await run(820), narrow: await run(680) };
  },
  async lineAddress(browser) {
    const lines = Array.from({ length: 40 }, (_, i) => `l${i + 1}`);
    const nextText = [...lines.slice(0, 9), 'changed10', ...lines.slice(10, 30), 'target', ...lines.slice(30)];
    const patch = ['@@ -7,7 +7,7 @@', ' l7', ' l8', ' l9', '-l10', '+changed10', ' l11', ' l12', ' l13', '@@ -27,7 +27,8 @@', ' l27', ' l28', ' l29', ' l30', '+target', ' l31', ' l32', ' l33'].join('\n');
    const data = (d) => {
      d.blobs['blob-c1'] = `${nextText.join('\n')}\n`;
      d.commits[0].files[0].patch = patch;
      d.commits[0].files.push({ path: 'lib/log.rb', status: 'added', patch: '@@ -0,0 +1 @@\n+x', blob: null });
      return d;
    };
    const ESC = 'cc1-app\\.rb';
    const state = (page) => page.evaluate(() => ({ hash: location.hash, history: history.length,
      selected: [...document.querySelectorAll('tr.sel, tr:has(td.sel)')].map((tr) => (tr.querySelector('td.sel button[data-line-sel]') ?? tr.querySelector('button[data-line-sel]'))?.id),
      bar: !!document.querySelector('.selbar'),
      focus: document.activeElement?.id ?? null,
      folds: [...document.querySelectorAll('button[data-skip-from]')].map((b) => +b.dataset.skipFrom),
      keys: Object.keys(localStorage).filter((k) => k.startsWith('review-page:')) }));
    const out = { errors: [] };
    const cold = async (width, hash, label) => {
      const { page, errors } = await open(browser, width, 900, { data });
      await page.goto(`${PAGE}#${hash}`);
      await page.waitForSelector('.shell');
      await page.waitForSelector('.rpbody td.src, .code-card td.src');
      await page.waitForTimeout(250);
      out.errors.push(...errors);
      out[label] = await state(page);
      return page;
    };
    const wide = await cold(1440, 'commit-1/file-1?sel=R16-20', 'wideCold');
    await wide.evaluate(() => document.activeElement.blur());
    await wide.click(`#dv-${ESC}-whole`);
    await wide.waitForSelector(`#dv-${ESC}-whole[aria-pressed=true]`);
    out.wideRerender = await state(wide);
    await wide.click(`#dv-${ESC}-changes`);
    await wide.waitForSelector(`#dv-${ESC}-changes[aria-pressed=true]`);
    await wide.click('.selbar button:has-text("Clear")');
    await wide.waitForFunction(() => !document.querySelector('.selbar'));
    out.wideClear = await state(wide);
    await wide.click(`#ln-${ESC}-8`);
    await wide.waitForSelector('.selbar');
    out.wideClick = await state(wide);
    await wide.click(`#ln-${ESC}-12`, { modifiers: ['Shift'] });
    await wide.waitForFunction(() => document.querySelectorAll('tr.sel').length === 5);
    out.wideShift = await state(wide);
    await wide.click(`#ln-${ESC}-12`, { modifiers: ['Shift'] });
    await wide.click(`#ln-${ESC}-8`);
    await wide.waitForFunction(() => document.querySelectorAll('tr.sel').length === 1);
    await wide.click(`#ln-${ESC}-8`);
    await wide.waitForFunction(() => !document.querySelector('.selbar'));
    out.wideSame = await state(wide);
    await wide.click(`#ln-${ESC}-8`);
    await wide.waitForSelector('.selbar');
    await wide.click('#cf-2');
    await wide.waitForTimeout(200);
    out.widePick = await state(wide);
    const hashed = await open(browser, 1440, 900, { data });
    await hashed.page.goto(`${PAGE}#commit-1/file-1?sel=R16-20`);
    await hashed.page.waitForSelector('tr.sel');
    await hashed.page.evaluate(() => { location.hash = '#commit-1/file-1?sel=R8-9'; });
    await hashed.page.waitForFunction(() => document.querySelectorAll('tr.sel').length === 2);
    out.hashChange = await state(hashed.page);
    await hashed.page.evaluate(() => { location.hash = '#commit-1/file-1'; });
    await hashed.page.waitForFunction(() => !document.querySelector('.selbar'));
    out.hashCleared = await state(hashed.page);
    out.errors.push(...hashed.errors);
    out.wideOld = await (async () => {
      const page = await cold(1440, 'commit-1/file-1?sel=L10', 'oldCold');
      await page.click(`#lo-${ESC}-10`);
      await page.waitForFunction(() => !document.querySelector('.selbar'));
      const cleared = await state(page);
      await page.click(`#lo-${ESC}-10`);
      await page.waitForSelector('.selbar');
      return { cleared, picked: await state(page) };
    })();
    await cold(1440, 'commit-1/file-1?sel=R900', 'outside');
    await cold(1440, 'commit-1/file-1?sel=nonsense', 'nonsense');
    const phone = await cold(390, 'commit-1/file-1?sel=R16-20', 'phoneCold');
    await phone.click(`#ln-${ESC}-8`);
    await phone.waitForFunction(() => document.querySelectorAll('tr.sel').length === 1);
    out.phoneClick = await state(phone);
    await phone.click(`#ln-${ESC}-12`, { modifiers: ['Shift'] });
    await phone.waitForFunction(() => document.querySelectorAll('tr.sel').length === 5);
    out.phoneShift = await state(phone);
    await phone.click('.selbar button:has-text("Clear")');
    await phone.waitForFunction(() => !document.querySelector('.selbar'));
    out.phoneClear = await state(phone);
    const files = await cold(1440, 'commit-1/file-1/full?sel=R16-20', 'filesCold');
    out.filesPre = await files.evaluate(() => location.hash);
    return out;
  },
  async diffAddress(browser) {
    const extra = [{ collection: 'pushes', id: 'log', version: 1, data: { pushes: [{ at: '2026-01-02T00:00:00Z', before: 'h0', head: 'c2', kind: 'force_push', n: 2, source: 'timeline', commits: [{ sha: 'c1', title: 'Charge once' }, { sha: 'c2', title: 'Log the charge' }],
      changes: [{ sha: 'c1', from: 'c0', kind: 'rewritten', plus: 1, minus: 0, title: 'Charge once' }, { sha: 'c2', from: 'c2', kind: 'unchanged', plus: 0, minus: 0, title: 'Log the charge' }] }] } }];
    extra.push({ collection: 'pcommit', id: 'c0', version: 1, data: { sha: 'c0', title: 'Charge once', files: [{ path: 'app.rb', status: 'modified', patch: '@@ -1,3 +1,4 @@\n a\n b\n+old target\n c', blob: null }] } });
    const ESC = 'cc1-app\\.rb';
    const state = (page) => page.evaluate(() => ({ hash: location.hash, history: history.length,
      pressed: [...document.querySelectorAll('[aria-label="Diff view"] button[aria-pressed=true]')].map((b) => b.textContent.trim()),
      keys: Object.keys(localStorage).filter((k) => k.startsWith('review-page:')) }));
    const out = { errors: [] };
    const data = (d) => {
      d.commits[0].files.push({ path: 'lib/log.rb', status: 'added', patch: '@@ -0,0 +1 @@\n+x', blob: null });
      return d;
    };
    const { page, errors } = await open(browser, 1440, 900, { extra, data });
    await go(page, 'commit-1/file-1');
    out.start = await state(page);
    await page.click(`#dv-${ESC}-whole`);
    await page.waitForSelector(`#dv-${ESC}-whole[aria-pressed=true]`);
    out.whole = await state(page);
    const fresh = await open(browser, 1440, 900, { extra, data });
    await go(fresh.page, 'commit-1/file-1?diff=whole');
    out.cold = await state(fresh.page);
    await fresh.page.click(`#dv-${ESC}-changes`);
    await fresh.page.waitForSelector(`#dv-${ESC}-changes[aria-pressed=true]`);
    out.changes = await state(fresh.page);
    const pushed = await open(browser, 1440, 900, { extra, data });
    await go(pushed.page, 'commit-1?push=2');
    await pushed.page.waitForSelector('[id^="dv-rg-"][id$="-whole"]');
    out.pushStart = await state(pushed.page);
    await pushed.page.click('[id^="dv-rg-"][id$="-whole"]');
    await pushed.page.waitForSelector('[id^="dv-rg-"][id$="-whole"][aria-pressed=true]');
    out.push = await state(pushed.page);
    const finding = await open(browser, 1440, 900, {});
    await go(finding.page, 'finding-f1');
    await finding.page.waitForSelector('#dv-d-f1-whole');
    out.findingStart = await state(finding.page);
    await finding.page.click('#dv-d-f1-whole');
    await finding.page.waitForSelector('#dv-d-f1-whole[aria-pressed=true]');
    out.finding = await state(finding.page);
    const findingCold = await open(browser, 1440, 900, {});
    await go(findingCold.page, 'finding-f1?diff=whole');
    await findingCold.page.waitForSelector('#dv-d-f1-whole');
    out.findingCold = await state(findingCold.page);
    await findingCold.page.click('#dv-d-f1-changes');
    await findingCold.page.waitForSelector('#dv-d-f1-changes[aria-pressed=true]');
    out.findingChanges = await state(findingCold.page);
    out.errors = [...errors, ...fresh.errors, ...pushed.errors, ...finding.errors, ...findingCold.errors];
    return out;
  },
  async layoutAddress(browser) {
    const patch = ['@@ -1,3 +1,3 @@', ' a', '-b', '+c', ' d'].join('\n');
    const data = (d) => {
      d.commits[0].files[0].patch = patch;
      d.commits[0].files.push({ path: 'lib/log.rb', status: 'added', patch: '@@ -0,0 +1 @@\n+x', blob: null });
      return d;
    };
    const state = (page) => page.evaluate(() => ({ hash: location.hash, history: history.length, split: !!document.querySelector('table.split'),
      pressed: [...document.querySelectorAll('[aria-label="Diff layout"] button[aria-pressed=true]')].map((b) => b.id),
      stored: localStorage.getItem('review-page:layout') }));
    const visit = async (saved, hash) => {
      const { page, errors } = await open(browser, 1440, 900, { data });
      if (saved) await page.addInitScript((v) => localStorage.setItem('review-page:layout', v), saved);
      await page.goto(`${PAGE}#${hash}`);
      await page.waitForSelector('.shell.fx');
      await page.waitForSelector('.fx-main table');
      return { page, errors };
    };
    const out = { errors: [] };
    const linked = await visit('split', 'commit-1/file-1/full?layout=unified');
    out.linked = await state(linked.page);
    const seeded = await visit('unified', 'commit-1/file-1/full');
    out.seeded = await state(seeded.page);
    const dflt = await visit(null, 'commit-1/file-1/full');
    out.dflt = await state(dflt.page);
    await dflt.page.click('#layout-unified');
    await dflt.page.waitForFunction(() => !document.querySelector('table.split'));
    out.clicked = await state(dflt.page);
    await dflt.page.click('#layout-split');
    await dflt.page.waitForSelector('table.split');
    out.back = await state(dflt.page);
    const docked = await open(browser, 1440, 900, { data });
    await go(docked.page, 'commit-1/file-1');
    out.docked = await state(docked.page);
    const picked = await visit('split', 'commit-1/file-1/full?layout=unified');
    await picked.page.click('#cf-2');
    await picked.page.waitForFunction(() => location.hash.includes('file-3'));
    out.picked = await state(picked.page);
    out.errors = [...linked.errors, ...seeded.errors, ...dflt.errors, ...docked.errors, ...picked.errors];
    return out;
  },
  async relatedSource(browser) {
    const relations = [
      { from: { path: 'app.rb', line: 1 }, to: { path: 'config/app.yml', line: null }, kind: 'config', why: 'app.yml', sure: true, count: 1 },
      { from: { path: 'app.rb', line: 3 }, to: { path: 'lib/log.rb', line: 3 }, kind: 'constant', why: 'Log', sure: true, count: 1 },
    ];
    const sources = { regex: { source: 'regex', reason: 'review-page relations was not run for this review' }, partial: { source: 'xref', walk_errors: 3 }, clean: { source: 'xref', walk_errors: 0 }, none: undefined, empty: { source: 'xref', walk_errors: 0 } };
    const out = {};
    for (const [name, relations_source] of Object.entries(sources)) {
      const { page, errors } = await open(browser, 1440, 900, { data: (d) => ({ ...d, relations: name === 'empty' ? [] : relations, relations_source }) });
      await go(page, 'commit-1');
      out[name] = await page.$('#ftab-related').then((e) => (e ? e.innerText().then((t) => t.replace(/\s+/g, ' ').trim()) : null));
      out[`${name}Bar`] = await page.$('.ptablist').then(Boolean);
      out[`${name}Fold`] = await page.$('.rel, .rel-pane').then(Boolean);
      if (relations_source?.source === 'xref') {
        await page.click('#ftab-related');
        out[`${name}Pane`] = (await page.textContent('.rel-pane')).replace(/\s+/g, ' ').trim();
      }
      if (name === 'clean') {
        await page.click('.rel-head .tabs[aria-label="Which files"] button >> nth=1');
        out.rows = await page.$$eval('.rel-row', (els) => els.map((e) => ({ tag: e.tagName, text: e.innerText.replace(/\s+/g, ' ').trim() })));
      }
      out[`${name}Errors`] = errors;
    }
    return out;
  },
  async relatedGaps(browser) {
    const relations = [{ from: { path: 'app.rb', line: 3 }, to: { path: 'lib/log.rb', line: 3 }, kind: 'constant', why: 'Log', sure: true, count: 1 }];
    const gaps = [
      { id: 'calls-over-cap', groups: ['Calls', 'Called from'], ext: ['.rb', '.erb'], text: 'Calls whose method name matches more than five definitions are left out.', fix: 'https://github.com/Shopify/rubydex/pull/959', state: 'planned upstream' },
      { id: 'erb-route-helpers', groups: ['Routes to'], ext: ['.erb'], text: 'Route helpers called from ERB get no answer.', fix: 'https://github.com/Shopify/ruby-lsp-rails/issues/685', state: 'none found' },
      { id: 'git-gem-targets', groups: ['Calls', 'Uses'], ext: ['.rb'], text: 'Answers that land in a gem installed from git are left out.', fix: null, state: 'ours to fix' },
    ];
    const out = {};
    for (const [name, source] of [['notes', { source: 'xref', walk_errors: 0, gaps }], ['none', { source: 'xref', walk_errors: 0 }]]) {
      const { page, errors } = await open(browser, 390, 844, { mobile: true, data: (d) => ({ ...d, relations, relations_source: source }) });
      await page.goto(`${PAGE}#commit-1/file-1`);
      await page.waitForSelector('.fp-tabs');
      await page.click('#ftab-related');
      out[name] = await page.$('.rel-gaps').then((e) => (e ? e.evaluate((el) => ({ heading: el.querySelector('h3').textContent, items: [...el.querySelectorAll('li')].map((li) => li.innerText.replace(/\s+/g, ' ').trim()),
        links: [...el.querySelectorAll('a')].map((a) => [a.textContent, a.getAttribute('href'), a.getAttribute('target')]), afterRows: !!el.previousElementSibling?.matches('.rel-group') })) : null));
      out[`${name}Overflow`] = await page.evaluate(() => document.documentElement.scrollWidth > innerWidth);
      out[`${name}Errors`] = errors;
    }
    return out;
  },
  async relatedJsFailed(browser) {
    const relations = [{ from: { path: 'app.rb', line: 3 }, to: { path: 'lib/log.rb', line: 3 }, kind: 'constant', why: 'Log', sure: true, count: 1 }];
    const out = {};
    for (const [name, js] of [['failed', { source: 'failed', reason: 'timed out after 120 s' }], ['ok', { source: 'js-xref', edges: 3 }]]) {
      const { page, errors } = await open(browser, 390, 844, { mobile: true, data: (d) => ({ ...d, relations, relations_source: { source: 'xref', walk_errors: 0, js } }) });
      await page.goto(`${PAGE}#commit-1/file-1`);
      await page.waitForSelector('.fp-tabs');
      await page.click('#ftab-related');
      const note = await page.$('.rel-head .rel-tag');
      out[name] = note && { text: await note.innerText(), expanded: await note.getAttribute('aria-expanded'), tall: (await note.boundingBox()).height >= 32 };
      if (note) {
        out[`${name}Before`] = await page.$('#rel-js-why').then(Boolean);
        await note.tap();
        out[`${name}Detail`] = await page.textContent('#rel-js-why');
        out[`${name}After`] = await page.getAttribute('.rel-head .rel-tag', 'aria-expanded');
        await page.click('.rel-head .rel-tag');
        out[`${name}Closed`] = await page.$('#rel-js-why').then(Boolean);
      }
      out[`${name}Overflow`] = await page.evaluate(() => document.documentElement.scrollWidth > innerWidth);
      out[`${name}Errors`] = errors;
    }
    return out;
  },
  async relationOrder(browser) {
    const relations = [
      { from: { path: 'app.rb', line: 3 }, to: { path: 'Gemfile.lock', line: 2 }, kind: 'constant', why: 'Lock', sure: true, count: 3 },
      { from: { path: 'lib/log.rb', line: 1 }, to: { path: 'app.rb', line: 2 }, kind: 'tests', why: 'LogTest', sure: true, count: 1 },
    ];
    const data = (d) => ({ ...d, relations, relations_source: { source: 'xref', walk_errors: 0 } });
    const out = {};
    const wide = await open(browser, 1440, 900, { data });
    await go(wide.page, 'commit-1');
    await wide.page.click('#ftab-related');
    await wide.page.click('#open-graph');
    await wide.page.waitForSelector('.rel-svg .rg-node');
    out.drawn = await wide.page.$$eval('.rel-svg .rg-node:not(.focus)', (els) => els.map((e) => [e.getBoundingClientRect().top, e.dataset.path]).sort((a, b) => a[0] - b[0]).map((x) => x[1]));
    await wide.page.click('.rel-head .tabs[aria-label="Related view"] button >> nth=0');
    await wide.page.click('.rel-head .tabs[aria-label="Related view"] button >> nth=1');
    out.first = await wide.page.evaluate(() => new URLSearchParams(location.hash.split('?')[1]).get('rel'));
    const phone = await open(browser, 390, 844, { data });
    await phone.page.goto(`${PAGE}#commit-1/file-1?tab=related&view=graph&scope=this`);
    await phone.page.waitForSelector('.rel-svg .rg-node');
    await phone.page.click('.rel-svg .rg-link[data-path="Gemfile.lock"]');
    await phone.page.waitForSelector('.rvp-bar');
    out.phoneCount = await phone.page.$eval('.rvp-t2', (e) => e.textContent);
    out.errors = [...wide.errors, ...phone.errors];
    return out;
  },
  async relatedFar(browser) {
    const relations = [{ from: { path: 'app.rb', line: 1 }, to: { path: 'lib/log.rb', line: 150 }, kind: 'constant', why: 'Log', sure: true, count: 1 }];
    const text = `${[...Array(200)].map((_, n) => `x${n}`).join('\n')}\n`;
    const data = (d) => {
      for (const f of [...d.head.files, ...d.commits.flatMap((c) => c.files)]) {
        if (f.path !== 'lib/log.rb') continue;
        d.blobs[f.blob] = text;
        if (d.commits.some((c) => c.files.includes(f))) f.patch = '@@ -0,0 +1,2 @@\n+x0\n+x1';
      }
      return { ...d, relations, relations_source: { source: 'xref', walk_errors: 0 } };
    };
    const probe = () => ({ focused: document.activeElement.id, top: Math.round(document.activeElement.getBoundingClientRect().top), height: innerHeight });
    const out = {};
    const wide = await open(browser, 1440, 900, { data });
    await go(wide.page, 'commit-1');
    await wide.page.click('#ftab-related');
    await wide.page.click('.rel-row');
    await wide.page.waitForFunction(() => document.activeElement.id === 'ln-cc2-lib/log.rb-150');
    out.wide = await wide.page.evaluate(probe);
    const phone = await open(browser, 390, 844, { data });
    await phone.page.goto(`${PAGE}#commit-1/file-1`);
    await phone.page.waitForSelector('.fp-tabs');
    await phone.page.click('#ftab-related');
    await phone.page.click('.rel-row');
    await focusShown(phone.page, '.rv-right .rv-body');
    out.phone = await relPage(phone.page);
    out.errors = [...wide.errors, ...phone.errors];
    return out;
  },
  async reproductions(browser) {
    const f1 = docs.find((d) => d.collection === 'findings' && d.id === 'f1');
    const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    const f4 = { ...f1, id: 'f4', data: { ...f1.data, id: 'f4' } };
    const extra = [f4,
      { collection: 'reproduction', id: 'f4-app', version: 1, data: { finding: 'f4', name: 'app', title: 'Walked the checkout on the review app', verdict: 'reproduced',
        summary: 'The order total doubled.', command: 'open the cart, pay', links: [{ label: 'Order', url: 'https://shop.example.com/orders/1' }, { label: 'Bad', url: 'javascript:void(0)' }],
        runs: [{ label: 'review app', url: 'https://shop.example.com/cart', result: 'fail', note: 'charged twice', screenshots: ['f4-app-1-1'] }] } },
      { collection: 'reproduction', id: 'f4-spec', version: 1, data: { finding: 'f4', name: 'spec', title: 'Request spec', verdict: 'not_attempted', reason: 'no test database' } },
      { collection: 'reproduction', id: 'f4-unit', version: 1, data: { finding: 'f4', name: 'unit', title: 'Unit test', verdict: 'reproduced', command: 'make test',
        files: [{ path: 'test/charge_test.c', text: 'assert(total == 1);' }],
        runs: [{ label: 'head', commit: 'abcdef1234567', expected: 'pass', result: 'fail', log: 'expected 1, got 2' }, { label: 'base', commit: '1234567abcdef', expected: 'pass', result: 'pass' }] } },
      { collection: 'walk', id: 'f4-app-1-1', version: 1, data: { finding: 'f4', reproduction: 'f4-app', n: 1, data_url: png } }];
    const { page, errors } = await open(browser, 1440, 900, { extra });
    await go(page, 'finding-f4');
    await page.click('#ptab-repro');
    await page.waitForSelector('#f-reproductions');
    for (const s of await page.$$('#f-reproductions > details > summary')) await s.click();
    await page.click('#f-reproductions button[aria-expanded="false"]');
    return {
      cards: await page.$$eval('#f-reproductions > details', (els) => els.map((e) => ({
        summary: e.querySelector('summary').textContent,
        rows: [...e.querySelectorAll('.run')].map((row) => [...row.children].filter((c) => !c.hidden).map((c) => c.textContent)),
        pres: [...e.querySelectorAll('pre')].filter((p) => !p.hidden).map((p) => p.textContent),
        links: [...e.querySelectorAll('a')].map((a) => a.href),
        shots: e.querySelectorAll('.walk-shot img').length,
        text: e.textContent }))),
      errors };
  },
  async transcriptOnPhone(browser) {
    const f1 = docs.find((d) => d.collection === 'findings' && d.id === 'f1');
    const log = `$ curl -sS -X PUT https://shop-pr-7.example.com/api/states/3 -H "Content-Type: application/json" -H "Accept: application/json" -d 3\nHTTP/1.1 400 Bad Request`;
    const extra = [{ collection: 'reproduction', id: 'f1-walk', version: 1, data: { finding: 'f1', name: 'walk', title: 'Walked the reproduction steps on the review app', verdict: 'reproduced',
      runs: [{ label: 'review app', expected: 'pass', result: 'fail', log }] } }];
    const { page, errors } = await open(browser, 390, 844, { extra, mobile: true });
    await go(page, `finding-${f1.id}`);
    await page.click('.frow-tog:has-text("Reproduction")');
    const card = page.locator('details:has(summary:has-text("Walked the reproduction steps"))').first();
    if (!(await card.evaluate((d) => d.open))) await card.locator('summary').first().click();
    await page.getByRole('button', { name: 'View log' }).first().click();
    return { log: await page.locator('pre.note').first().textContent(), fits: await page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth), errors };
  },
  async commitMessage(browser) {
    const message = 'Charge once\n\nThis body was hard wrapped at about seventy two columns so that\nthe last word of a line is alone on the next line of the\ncolumn that is narrower than that.\n\n- a list item\n  kept\n\nCo-authored-by: A <a@x>';
    const data = (d) => ({ ...d, commits: d.commits.map((c, k) => (k === 0 ? { ...c, message } : c)) });
    const { page, errors } = await open(browser, 1440, 900, { data });
    await go(page, 'commit-1');
    const out = { text: await page.$eval('details pre', (e) => e.textContent), errors };
    return out;
  },
  async foldAddress(browser) {
    const f1 = docs.find((d) => d.collection === 'findings' && d.id === 'f1');
    const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    const msgs = (q) => [{ who: 'me', text: q, at: '2026-11-20T10:00:00Z' }, { who: 'claude', text: `Answer to ${q}`, at: '2026-11-20T10:05:00Z' }];
    const thread = (id, q) => ({ collection: 'threads', id, version: 1, data: { id, anchor: { kind: 'finding', finding_id: 'f4', commit: 'c1', path: 'app.rb', start: 3, end: 3 }, status: 'answered', messages: msgs(q) } });
    const f4 = { ...f1, id: 'f4', data: { ...f1.data, id: 'f4', root_cause: 'The charge runs twice. It is called from two places.', steps_walk: { result: 'seen', head: 'c2', at: '2026-11-20T10:00:00Z', screenshots: ['walk/s1'] } } };
    const f5 = { ...f1, id: 'f5', data: { ...f1.data, id: 'f5', decision: 'dropped', commit: null, reason: 'a spec already covers it' } };
    const oddReason = 'odd, 100% reason';
    const extra = [f4, f5, thread('tq1', 'first question'), thread('tq2', 'second question'),
      { collection: 'reproduction', id: 'f4-runner', version: 1, data: { finding: 'f4', name: 'runner', title: 'spec/charge_spec.rb', verdict: 'reproduced', files: [{ path: 'spec/charge_spec.rb', text: 'it { }' }], runs: [{ label: 'the commit under test', result: 'fail' }], runner: { level: 'unit', spec_paths: ['spec/charge_spec.rb'], runs: {}, change_id: 'abc123def456' } } },
      { collection: 'walk', id: 's1', version: 1, data: { data_url: png } },
      { collection: 'github', id: 'snapshot', version: 1, data: { viewer: 'me', problems: [`f1: ${oddReason}`] } }];
    const st = (page) => page.evaluate(() => ({ hash: location.hash, history: history.length }));
    const waitFor = (page, part) => page.waitForFunction((k) => decodeURIComponent(location.hash).includes(k), part);
    const out = {};
    const { page, errors } = await open(browser, 1440, 900, { extra });
    await go(page, 'finding-f4');
    out.start = await st(page);
    await page.click('.fdetails > summary');
    await waitFor(page, 'open=details');
    out.details = await st(page);
    await page.click('.frow-tog[aria-controls="f-row-cause"]');
    await waitFor(page, 'row:cause');
    out.row = await st(page);
    await page.click('#ptab-repro');
    await page.waitForSelector('details.card');
    await page.click('.walk-shot > summary');
    await waitFor(page, 'shot:walk/s1');
    out.shot = await st(page);
    await page.locator('details', { hasText: 'Reproduction ·' }).locator('summary').first().click();
    await waitFor(page, 'details,repro');
    out.repro = await st(page);
    await page.click('#ptab-ask');
    await page.click('#ask-before-f4');
    await waitFor(page, 'asked');
    out.asked = await st(page);
    const coldHash = out.asked.hash;
    const cold = async (hash, read) => {
      const c = await open(browser, 1440, 900, { extra });
      await go(c.page, hash.replace(/^#/, ''));
      const value = await read(c.page);
      await c.page.close();
      return value;
    };
    out.coldMain = await cold(coldHash.replace('panel=ask&', ''), async (p) => ({
      details: await p.$eval('.fdetails', (e) => e.open),
      row: await p.$eval('.frow-tog[aria-controls="f-row-cause"]', (b) => ({ expanded: b.getAttribute('aria-expanded'), hidden: document.getElementById('f-row-cause').hidden })) }));
    out.coldRepro = await cold(coldHash.replace('panel=ask', 'panel=repro'), async (p) => ({
      repro: await p.$$eval('details', (els) => els.filter((e) => /^Reproduction ·/.test(e.querySelector('summary').textContent)).map((e) => e.open)),
      shot: await p.$eval('.walk-shot', (e) => e.open) }));
    out.coldAsk = await cold(coldHash, (p) => p.$eval('#ask-before-f4', (b) => ({ expanded: b.getAttribute('aria-expanded'), hidden: document.getElementById('ask-list-f4').hidden })));
    await page.click('#ask-before-f4');
    await page.waitForFunction(() => !location.hash.includes('asked'));
    out.askedShut = await st(page);

    await go(page, 'review');
    out.review = await st(page);
    await page.locator('details.card', { hasText: 'Ruled out by Claude' }).locator('summary').click();
    await waitFor(page, 'open=ruled');
    out.ruled = await st(page);
    await page.click('.warn > summary');
    await waitFor(page, 'warn:');
    out.warn = await st(page);
    out.coldReview = await cold(out.warn.hash, (p) => p.evaluate(() => ({
      ruled: [...document.querySelectorAll('details')].filter((e) => /^Ruled out/.test(e.querySelector('summary').textContent)).map((e) => e.open),
      warn: [...document.querySelectorAll('.warn')].map((e) => ({ open: e.open, reason: e.querySelector('.warn-why').textContent })) })));
    await page.evaluate(() => { location.hash = '#finding-f4'; });
    await page.waitForSelector('#f-rows');
    await page.evaluate(() => { location.hash = '#review'; });
    await page.waitForSelector('.warn');
    out.closedAfterRoute = await page.$$eval('details', (els) => els.map((e) => e.open));

    await go(page, 'commit-1');
    await page.click('details > summary:has-text("Commit message")');
    await waitFor(page, 'shut=msg');
    out.shut = await st(page);
    out.coldShut = await cold(out.shut.hash, (p) => p.$eval('details pre', (e) => e.closest('details').open));
    await page.click('details > summary:has-text("Commit message")');
    await page.waitForFunction(() => !location.hash.includes('shut'));
    out.unshut = await st(page);
    out.errors = errors;
    return out;
  },
  async foldAddressMain(browser) {
    const commits = [{ sha: 'c1', title: 'Charge once' }, { sha: 'c2', title: 'Log the charge' }];
    const log = { pushes: [
      { at: '2026-01-01T00:00:00Z', before: null, head: 'a1a1a1a1a1a1', kind: 'opened', n: 1, source: 'timeline', commits },
      { at: '2026-01-02T00:00:00Z', before: 'a1a1a1a1a1a1', head: 'b2b2b2b2b2b2', kind: 'force_push', n: 2, source: 'timeline', commits,
        changes: [{ sha: 'c1', from: 'c0', kind: 'rewritten', plus: 1, minus: 0, title: 'Charge once' }, { sha: 'c2', from: 'c2', kind: 'unchanged', plus: 0, minus: 0, title: 'Log the charge' }] }] };
    const extra = [{ collection: 'pushes', id: 'log', version: 1, data: log }];
    const st = (page) => page.evaluate(() => ({ hash: location.hash, history: history.length, hidden: !document.body.innerText.includes('compare also lists') }));
    const { page, errors } = await open(browser, 1440, 900, { extra });
    const out = {};
    await page.goto(`${PAGE}#changes-a1a1a1a1a1..b2b2b2b2b2`);
    await page.waitForSelector('input[aria-label="Link to these changes"]');
    out.start = await st(page);
    await page.click('label:has-text("Hide what came in from main") input');
    await page.waitForFunction(() => location.hash.includes('main=show'));
    out.shown = await st(page);
    const cold = await open(browser, 1440, 900, { extra });
    await cold.page.goto(`${PAGE}${out.shown.hash}`);
    await cold.page.waitForSelector('input[aria-label="Link to these changes"]');
    out.cold = { ...(await st(cold.page)), checked: await cold.page.$eval('label:has-text("Hide what came in from main") input', (e) => e.checked) };
    await page.click('label:has-text("Hide what came in from main") input');
    await page.waitForFunction(() => !location.hash.includes('main='));
    out.hiddenAgain = await st(page);
    out.errors = errors;
    return out;
  },
  async foldAddressRelated(browser) {
    const relations = [
      { from: { path: 'app.rb', line: 3 }, to: { path: 'lib/odd,100%.rb', line: 2 }, kind: 'method', why: 'charge', sure: false, basis: 'guess', count: 1 },
      { from: { path: 'app.rb', line: 3 }, to: { path: 'lib/log.rb', line: 3 }, kind: 'constant', why: 'Log', sure: true, count: 1 },
    ];
    const data = (d) => ({ ...d, relations, relations_source: { source: 'xref', walk_errors: 0, js: { source: 'failed', reason: 'timed out' }, gems: { source: 'failed', reason: 'no gems' } } });
    const st = (page) => page.evaluate(() => ({ hash: location.hash, history: history.length }));
    const { page, errors } = await open(browser, 1440, 900, { data });
    const out = {};
    await go(page, 'commit-1');
    await page.click('#ftab-related');
    await page.click('.rel-head .tabs[aria-label="Which files"] button >> nth=1');
    await page.waitForSelector('.rel-li.maybe .rel-tag');
    out.start = await st(page);
    await page.click('.rel-li.maybe .rel-tag');
    await page.waitForFunction(() => location.hash.includes('open='));
    out.why = await st(page);
    await page.click('.rel-head .rel-tag:has-text("JavaScript")');
    await page.waitForFunction(() => location.hash.includes('why-js'));
    out.js = await st(page);
    await page.click('.rel-head .rel-tag:has-text("Gem code")');
    await page.waitForFunction(() => location.hash.includes('why-gems'));
    out.gems = await st(page);
    const cold = await open(browser, 1440, 900, { data });
    await go(cold.page, out.gems.hash.replace(/^#/, ''));
    await cold.page.waitForSelector('.rel-li.maybe .rel-tag');
    out.cold = await cold.page.evaluate(() => ({ hash: location.hash, why: !!document.querySelector('.rel-li.maybe .rel-detail'), expanded: document.querySelector('.rel-li.maybe .rel-tag').getAttribute('aria-expanded'),
      js: !!document.getElementById('rel-js-why'), gems: !!document.getElementById('rel-gems-why') }));
    await page.click('.rel-li.maybe .rel-tag');
    await page.waitForFunction(() => !location.hash.includes('%25') && !location.hash.includes('odd'));
    out.whyShut = await st(page);
    out.errors = errors;
    return out;
  },
  async foldAddressFind(browser) {
    const more = ['app/models/order.rb', 'app/models/line_item.rb', 'app/views/orders/show.html.erb', 'spec/models/order_spec.rb', 'config/routes.rb', 'lib/tasks/orders.rake'];
    const data = (d) => {
      d.commits[0].files.push(...more.map((p) => ({ path: p, status: 'added', patch: '@@ -0,0 +1 @@\n+x', blob: null })));
      return d;
    };
    const { page, errors } = await open(browser, 1440, 900, { data });
    const out = {};
    const probe = (sel) => page.evaluate((s) => ({ hash: location.hash, history: history.length, focused: document.activeElement.id || document.activeElement.className, caretAtEnd: document.activeElement.selectionStart === document.activeElement.value.length, value: document.activeElement.value, rows: document.querySelectorAll(s).length }), sel);
    await go(page, 'commit-1');
    await page.click('.ov-find');
    out.hashes = [];
    for (const ch of 'ordsh') {
      await page.keyboard.type(ch);
      await page.waitForFunction((v) => location.hash.endsWith(`q=${v}`), await page.inputValue('.ov-find'));
      out.hashes.push(await probe('.ov-row[id^="cf-"]'));
    }
    out.coldHash = out.hashes.at(-1).hash;
    const cold = await open(browser, 1440, 900, { data });
    await go(cold.page, out.coldHash.replace(/^#/, ''));
    out.cold = await cold.page.evaluate(() => ({ value: document.querySelector('.ov-find').value, rows: document.querySelectorAll('.ov-row[id^="cf-"]').length, side: document.querySelectorAll('#side input').length + [...document.querySelectorAll('#side .side-sec')].filter((e) => e.textContent === 'Files').length }));
    await page.fill('.ov-find', '');
    await page.waitForFunction(() => !location.hash.includes('q='));
    out.cleared = await probe('.ov-row[id^="cf-"]');
    out.errors = errors;
    return out;
  },
  async foldAddressPhone(browser) {
    const f1 = docs.find((d) => d.collection === 'findings' && d.id === 'f1');
    const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    const msgs = (q) => [{ who: 'me', text: q, at: '2026-11-20T10:00:00Z' }, { who: 'claude', text: `Answer to ${q}`, at: '2026-11-20T10:05:00Z' }];
    const thread = (id, q) => ({ collection: 'threads', id, version: 1, data: { id, anchor: { kind: 'finding', finding_id: 'f4', commit: 'c1', path: 'app.rb', start: 3, end: 3 }, status: 'answered', messages: msgs(q) } });
    const f4 = { ...f1, id: 'f4', data: { ...f1.data, id: 'f4', root_cause: 'The charge runs twice. It is called from two places.', steps_walk: { result: 'seen', head: 'c2', at: '2026-11-20T10:00:00Z', screenshots: ['walk/s1'] } } };
    const f5 = { ...f1, id: 'f5', data: { ...f1.data, id: 'f5', decision: 'dropped', commit: null, reason: 'a spec already covers it' } };
    const extra = [f4, f5, thread('tq1', 'first question'), thread('tq2', 'second question'),
      { collection: 'reproduction', id: 'f4-runner', version: 1, data: { finding: 'f4', name: 'runner', title: 'spec/charge_spec.rb', verdict: 'reproduced', files: [{ path: 'spec/charge_spec.rb', text: 'it { }' }], runs: [{ label: 'the commit under test', expected: 'pass', result: 'fail' }], runner: { level: 'unit', spec_paths: ['spec/charge_spec.rb'], expect: { subject: 'fail' }, runs: { subject: { status: 'failed' } }, change_id: 'abc123def456' }, at: '2026-11-20T10:00:00Z' } },
      { collection: 'walk', id: 's1', version: 1, data: { data_url: png } },
      { collection: 'github', id: 'snapshot', version: 1, data: { viewer: 'me', problems: ['f1: odd, 100% reason'] } }];
    const relations = [
      { from: { path: 'app.rb', line: 3 }, to: { path: 'lib/odd,100%.rb', line: 2 }, kind: 'method', why: 'charge', sure: false, basis: 'guess', count: 1 },
      { from: { path: 'app.rb', line: 3 }, to: { path: 'lib/log.rb', line: 3 }, kind: 'constant', why: 'Log', sure: true, count: 1 }];
    const data = (d) => ({ ...d, relations, relations_source: { source: 'xref', walk_errors: 0, js: { source: 'failed', reason: 'timed out' }, gems: { source: 'failed', reason: 'no gems' } } });
    const st = (page) => page.evaluate(() => ({ hash: location.hash, history: history.length }));
    const waitFor = (page, part) => page.waitForFunction((k) => location.hash.includes(k), part);
    const land = async (page, hash, sel) => { await page.goto(`${PAGE}#${hash}`); await page.waitForSelector(sel); };
    const cold = async (hash, sel, read) => {
      const c = await open(browser, 390, 844, { extra, data });
      await land(c.page, hash.replace(/^#/, ''), sel);
      const value = { hash: await c.page.evaluate(() => location.hash), ...(await c.page.evaluate(read)) };
      out.errors.push(...c.errors);
      await c.page.close();
      return value;
    };
    const { page, errors } = await open(browser, 390, 844, { extra, data });
    const out = { errors };

    await land(page, 'finding-f4', '#f-rows');
    out.start = await st(page);
    await page.click('.fdetails > summary');
    await waitFor(page, 'open=details');
    out.details = await st(page);
    await page.click('.frow-tog[aria-controls="f-row-cause"]');
    await waitFor(page, 'row:cause');
    out.cause = await st(page);
    await page.click('.frow-tog[aria-controls="f-row-repro"]');
    await waitFor(page, 'row:repro');
    out.repro = await st(page);
    await page.click('#f-row-repro .walk-shot > summary');
    await waitFor(page, 'shot:walk/s1');
    out.shot = await st(page);
    await page.locator('#f-row-repro details', { hasText: 'Reproduction ·' }).locator('summary').first().click();
    await waitFor(page, 'details,repro');
    out.spec = await st(page);
    out.coldFinding = await cold(out.spec.hash, '#f-rows', () => ({
      details: document.querySelector('.fdetails').open,
      rows: Object.fromEntries([...document.querySelectorAll('.frow-tog')].map((b) => [b.getAttribute('aria-controls'), [b.getAttribute('aria-expanded'), document.getElementById(b.getAttribute('aria-controls')).hidden]])),
      inner: [...document.querySelectorAll('#f-row-repro details')].map((e) => e.open) }));

    await page.click('nav.abar >> role=button[name="Ask"]');
    await page.waitForSelector('#ask-before-f4');
    out.ask = await st(page);
    await page.click('#ask-before-f4');
    await waitFor(page, 'open=asked');
    out.asked = await st(page);
    out.coldAsk = await cold(out.asked.hash, '#ask-before-f4', () => ({
      title: document.querySelector('.tb-ph .tb-t1').textContent, expanded: document.getElementById('ask-before-f4').getAttribute('aria-expanded'), hidden: document.getElementById('ask-list-f4').hidden }));

    await land(page, 'review', '.warn');
    out.review = await st(page);
    await page.locator('details.card', { hasText: 'Ruled out by Claude' }).locator('summary').click();
    await waitFor(page, 'open=ruled');
    await page.click('.warn > summary');
    await waitFor(page, 'warn:');
    out.warn = await st(page);
    out.coldReview = await cold(out.warn.hash, '.warn', () => ({
      ruled: [...document.querySelectorAll('details.card')].filter((e) => /^Ruled out/.test(e.querySelector('summary').textContent)).map((e) => e.open),
      warn: [...document.querySelectorAll('.warn')].map((e) => e.open) }));

    await land(page, 'commit-1', 'details > summary');
    out.commit = await st(page);
    await page.click('details > summary:has-text("Commit message")');
    await waitFor(page, 'shut=msg');
    out.shut = await st(page);
    out.coldShut = await cold(out.shut.hash, 'details > summary', () => ({ open: document.querySelector('details pre').closest('details').open }));

    await land(page, 'commit-1/file-1?tab=related&scope=all', '.rel-li.maybe .rel-tag');
    out.file = await st(page);
    await page.click('.rel-li.maybe .rel-tag');
    await waitFor(page, 'open=why:');
    out.why = await st(page);
    await page.click('.rel-tag:has-text("JavaScript")');
    await waitFor(page, 'why-js');
    await page.click('.rel-tag:has-text("Gem code")');
    await waitFor(page, 'why-gems');
    out.gems = await st(page);
    out.coldFile = await cold(out.gems.hash, '.rel-li.maybe .rel-tag', () => ({
      tags: Object.fromEntries([...document.querySelectorAll('.rel-tag')].map((b) => [b.textContent, b.getAttribute('aria-expanded')])),
      notes: document.querySelectorAll('.rel-detail').length }));
    return out;
  },
  async problems(browser) {
    const f1 = docs.find((d) => d.collection === 'findings' && d.id === 'f1');
    const reason = 'steps do not link the review app https://qa.example/';
    const clone = (id) => ({ ...f1, id, data: { ...f1.data, id } });
    const extra = [clone('f2'), clone('f3'),
      { collection: 'github', id: 'snapshot', version: 1, data: { viewer: 'me', problems: [`f1: ${reason}`, `f2: ${reason}`, `f3: ${reason}`, 'pushes: rate limited'] } }];
    const { page, errors } = await open(browser, 1440, 900, { extra });
    const out = {};
    const banners = () => page.$$eval('.banner', (els) => els.map((e) => e.textContent));
    await go(page, 'review');
    await page.waitForSelector('.warn');
    out.rows = await page.$$eval('.warn', (els) => els.map((e) => ({ open: e.open, summary: e.querySelector('summary').textContent.trim(), ids: [...e.querySelectorAll('.warn-ids a')].map((a) => a.getAttribute('href')) })));
    out.overviewBanners = await banners();
    await page.click('.warn > summary');
    out.opened = await page.$eval('.warn', (e) => e.open);
    await page.evaluate(() => { location.hash = '#finding-f2'; });
    await page.waitForSelector('.banner');
    out.finding = { warn: await page.$$eval('.warn', (e) => e.length), banners: await banners() };
    await page.evaluate(() => { location.hash = '#review'; });
    await page.waitForSelector('.warn');
    out.reopened = await page.$eval('.warn', (e) => e.open);
    out.errors = errors;
    return out;
  },
  async phoneDevice(browser) {
    const { page, errors } = await open(browser, 390, 844, { mobile: true });
    await go(page, 'review');
    const out = await page.evaluate(() => ({ mode: document.compatMode, width: document.documentElement.clientWidth, drawer: getComputedStyle(document.getElementById('side')).position, textSize: getComputedStyle(document.documentElement).webkitTextSizeAdjust }));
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
