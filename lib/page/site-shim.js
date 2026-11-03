(() => {
if (window.claude) return;
const match = location.pathname.match(/^\/r\/([^/]+)\/([^/]+)\/([^/]+)(?:\/|$)/);
if (!match) return;
const base = `/api/${match[1]}/${match[2]}/${match[3]}`;
const POLL_MS = 2000;
const HIDDEN_POLL_MS = 60000;
const GONE_AFTER = 2;
const RESTART_COMMAND = 'generate-review-artifact serve start';
const PAGE = 1000;
const cache = {};
const collectionListeners = {};
const docListeners = {};
let seq = 0;
let loaded = false;
let failed = null;
let started = false;
let busy = false;
let timer = null;
let misses = 0;
let banner = null;

function fail(code, message) {
  const e = new Error(message || code);
  e.code = code;
  return e;
}

async function request(method, path, body) {
  let res;
  try {
    res = await fetch(base + path, {
      method,
      headers: method === 'GET' ? {} : { 'Content-Type': 'application/json', 'X-Review-Site': '1' },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
  } catch (e) {
    throw fail('network', e?.message);
  }
  let json = null;
  try { json = await res.json(); } catch (e) { json = null; }
  if (!res.ok) {
    const err = json?.error || {};
    const e = fail(err.code || `http_${res.status}`, err.message);
    if (err.current !== undefined) e.current = err.current;
    throw e;
  }
  return json;
}

function entries(collection) { return (cache[collection] ||= new Map()); }

function put(collection, id, data, version) {
  const known = entries(collection).get(id);
  if (known && known.version > version) return false;
  if (known && known.version === version && JSON.stringify(known.data) === JSON.stringify(data)) return false;
  entries(collection).set(id, { data, version });
  return true;
}

function remove(collection, id, version) {
  const known = entries(collection).get(id);
  if (!known) return false;
  if (known.version > version) return false;
  entries(collection).delete(id);
  return true;
}

function collectionSnapshot(collection) {
  const docs = [...entries(collection)].map(([id, entry]) => ({ id, exists: true, data: () => entry.data }));
  return { docs, size: docs.length, empty: docs.length === 0 };
}

function docSnapshot(collection, id) {
  const entry = entries(collection).get(id);
  return { id, exists: !!entry, data: () => (entry ? entry.data : undefined) };
}

function notify(touched) {
  for (const collection of touched) {
    for (const l of [...(collectionListeners[collection] || [])]) l.cb(collectionSnapshot(collection));
    for (const [id, set] of Object.entries(docListeners[collection] || {})) {
      for (const l of [...set]) l.cb(docSnapshot(collection, id));
    }
  }
}

function notifyAll() {
  const names = new Set([...Object.keys(collectionListeners), ...Object.keys(docListeners)]);
  notify(names);
}

function reportError(e) {
  for (const set of Object.values(collectionListeners)) for (const l of [...set]) l.onErr?.(e);
  for (const byId of Object.values(docListeners)) for (const set of Object.values(byId)) for (const l of [...set]) l.onErr?.(e);
}

async function load() {
  const body = await request('GET', '/docs');
  for (const d of body.docs) put(d.collection, d.id, d.data, d.version);
  if (typeof body.seq === 'number') seq = body.seq;
  loaded = true;
  failed = null;
  notifyAll();
}

async function poll() {
  for (;;) {
    const body = await request('GET', `/changes?since=${seq}`);
    const touched = new Set();
    for (const c of body.changes) {
      const changed = c.deleted ? remove(c.collection, c.id, c.version) : put(c.collection, c.id, c.data, c.version);
      if (changed) touched.add(c.collection);
      if (c.seq > seq) seq = c.seq;
    }
    if (typeof body.seq === 'number' && body.changes.length < PAGE && body.seq > seq) seq = body.seq;
    notify(touched);
    if (body.changes.length < PAGE) return;
  }
}

function showGone() {
  if (banner) return;
  banner = document.createElement('div');
  banner.setAttribute('role', 'alert');
  banner.dataset.serverGone = '1';
  banner.style.cssText = 'position:fixed;left:0;right:0;bottom:0;z-index:2147483647;padding:10px 16px;background:#7a1f1f;color:#fff;font:14px/1.4 system-ui,sans-serif;text-align:center';
  const text = document.createElement('span');
  text.textContent = 'The review server has stopped, so this page is no longer updating or saving. Restart it with: ';
  const code = document.createElement('code');
  code.textContent = RESTART_COMMAND;
  code.style.cssText = 'background:rgba(0,0,0,.35);padding:2px 6px;border-radius:4px;user-select:all';
  banner.append(text, code);
  document.body.appendChild(banner);
}

function hideGone() {
  if (!banner) return;
  banner.remove();
  banner = null;
}

function noteResult(e) {
  if (!e) { misses = 0; hideGone(); return; }
  if (e.code !== 'network') return;
  misses += 1;
  if (misses >= GONE_AFTER) showGone();
}

async function tick() {
  if (busy) return;
  busy = true;
  try {
    if (!loaded) await load(); else await poll();
    noteResult(null);
  } catch (e) {
    noteResult(e);
    if (!loaded && !failed) reportError(e);
    if (!loaded) failed = e;
  } finally {
    busy = false;
  }
}

function schedule() {
  clearTimeout(timer);
  timer = setTimeout(async () => {
    await tick();
    schedule();
  }, document.hidden ? HIDDEN_POLL_MS : POLL_MS);
}

function start() {
  if (started) return;
  started = true;
  document.addEventListener('visibilitychange', () => { if (!document.hidden) tick(); schedule(); });
  tick();
  schedule();
}

function split(path) {
  const i = path.indexOf('/');
  return [path.slice(0, i), path.slice(i + 1)];
}

async function send(op) {
  const body = await request('POST', '/write', { ops: [op] });
  const result = body.results?.[0];
  const touched = new Set();
  if (result) {
    if (result.deleted) {
      if (remove(result.collection, result.id, result.version)) touched.add(result.collection);
    } else {
      const known = entries(result.collection).get(result.id);
      const data = op.op === 'update' ? { ...(known?.data || {}), ...op.data } : op.data;
      if (put(result.collection, result.id, data, result.version)) touched.add(result.collection);
    }
  }
  notify(touched);
}

function docRef(path) {
  const [collection, id] = split(path);
  const op = (name, data, opts) => {
    const o = { op: name, collection, id };
    if (data !== undefined && data !== null) o.data = data;
    if (opts && opts.ifVersion !== undefined && opts.ifVersion !== null) o.if_version = opts.ifVersion;
    return send(o);
  };
  return {
    set: (data, opts) => op('set', data, opts),
    update: (data, opts) => op('update', data, opts),
    delete: (opts) => op('delete', undefined, opts),
    version: () => entries(collection).get(id)?.version || 0,
    onSnapshot(cb, onErr) {
      const byId = (docListeners[collection] ||= {});
      const listener = { cb, onErr };
      (byId[id] ||= new Set()).add(listener);
      if (loaded) queueMicrotask(() => cb(docSnapshot(collection, id)));
      else if (failed) queueMicrotask(() => onErr?.(failed));
      start();
      return () => byId[id].delete(listener);
    },
  };
}

const db = {
  doc: docRef,
  collection(collection) {
    return {
      onSnapshot(cb, onErr) {
        const set = (collectionListeners[collection] ||= new Set());
        const listener = { cb, onErr };
        set.add(listener);
        if (loaded) queueMicrotask(() => cb(collectionSnapshot(collection)));
        else if (failed) queueMicrotask(() => onErr?.(failed));
        start();
        return () => set.delete(listener);
      },
    };
  },
};

const user = { canEdit: async () => true };

window.claude = {
  use: async (name) => (name === 'db' ? db : name === 'user' ? user : null),
};
})();
