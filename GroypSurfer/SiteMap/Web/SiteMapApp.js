// Site Map: the pages of the site in the selected tab as a folder tree of paths. Three sources:
//   sitemap  robots.txt "Sitemap:" lines (or /sitemap.xml, /sitemap_index.xml), sitemap
//            indexes followed, .gz unpacked
//   page     the links on the page in the tab, all frames (read in an isolated content world)
//   scan     a small crawl on request: fetches pages of the site without cookies, follows
//            their links, keeps to robots.txt
// Ported unchanged from the Chromium build (assistant/sitemap/app.js). It talks to SiteMapController.swift
// with chrome.send, which SiteMapBridge.js stands in for; replies come back through
// window.pxSiteMap.reply(id, value), and the selected tab through window.pxSiteMap.tab(...).
'use strict';

const {parseRobots, robotsAllows, parseSitemap} = window.SiteMapParse;
const $ = (id) => document.getElementById(id);

// Lucide (ISC) icons.
const ICONS = {
  'chevron-right': '<path d="m9 18 6-6-6-6"/>',
  folder: '<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>',
  file: '<path d="M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7Z"/><path d="M14 2v4a2 2 0 0 0 2 2h4"/>',
  x: '<path d="M18 6 6 18"/><path d="m6 6 12 12"/>',
  refresh: '<path d="M3 12a9 9 0 0 1 9-9 9.75 9.75 0 0 1 6.74 2.74L21 8"/><path d="M21 3v5h-5"/><path d="M21 12a9 9 0 0 1-9 9 9.75 9.75 0 0 1-6.74-2.74L3 16"/><path d="M8 16H3v5"/>',
  copy: '<rect width="14" height="14" x="8" y="8" rx="2" ry="2"/><path d="M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2"/>',
  search: '<circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/>',
  radar: '<path d="M19.07 4.93A10 10 0 0 0 6.99 3.34"/><path d="M4 6h.01"/><path d="M2.29 9.62A10 10 0 1 0 21.31 8.35"/><path d="M16.24 7.76A6 6 0 1 0 8.23 16.67"/><path d="M12 18h.01"/><path d="M17.99 11.66A6 6 0 0 1 15.77 16.67"/><circle cx="12" cy="12" r="2"/><path d="m13.41 10.59 5.66-5.66"/>',
  square: '<rect width="14" height="14" x="5" y="5" rx="1"/>',
  'external-link': '<path d="M15 3h6v6"/><path d="M10 14 21 3"/><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/>',
};
function svg(name) {
  return `<svg viewBox="0 0 24 24" aria-hidden="true">${ICONS[name] || ''}</svg>`;
}
function iconEl(name, cls) {
  const span = document.createElement('span');
  span.className = cls || 'icon';
  span.innerHTML = svg(name);
  return span;
}
for (const el of document.querySelectorAll('[data-icon]')) el.innerHTML = svg(el.dataset.icon);

// --- Browser messages ---

let nextId = 1;
const pending = new Map();
function call(name, ...args) {
  return new Promise((resolve) => {
    const id = nextId++;
    pending.set(id, resolve);
    chrome.send(name, [id, ...args]);
  });
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function gunzip(base64) {
  const bytes = Uint8Array.from(atob(base64), (c) => c.charCodeAt(0));
  const stream = new Blob([bytes]).stream().pipeThrough(new DecompressionStream('gzip'));
  return await new Response(stream).text();
}

// GET without cookies, through the browser. {ok, status, url, type, text, error}
async function fetchUrl(url) {
  for (let tries = 0; ; tries++) {
    const r = await call('fetch', url);
    if (!r.ok && r.error === 'busy' && tries < 50) {
      await sleep(200);
      continue;
    }
    if (r.gzip) {
      try {
        r.text = await gunzip(r.gzip);
      } catch (e) {
        r.ok = false;
        r.error = 'bad gzip';
      }
      delete r.gzip;
    } else {
      r.text = r.body || '';
      delete r.body;
    }
    return r;
  }
}

function open(url, how) {
  chrome.send('open', [url, how]);
}

// --- Sites ---

const MAX_PAGES = 100000;
const MAX_SITEMAP_FILES = 300;
const SCAN_CAP = 500;
const SCAN_DEPTH = 5;
const SCAN_WORKERS = 4;
const SCAN_GAP_MS = 150;
const MAX_QUERY_VARIANTS = 5;
// Listed but never fetched by Scan: files, and links that change state.
const NOT_A_PAGE = /\.(jpe?g|png|gif|webp|avif|svg|ico|bmp|tiff?|css|m?js|json|xml|rss|atom|txt|pdf|zip|gz|tgz|bz2|7z|rar|dmg|pkg|exe|msi|apk|mp[34]|m4[av]|mov|avi|webm|mkv|ogg|wav|flac|woff2?|ttf|otf|eot|csv|xlsx?|docx?|pptx?)$/i;
const STATEFUL = /(^|[/?&=_-])(log-?out|log-?off|sign-?out|unsubscribe|delete|remove|destroy|cancel)([/?&=_.-]|$)/i;

const sites = new Map();
let site = null;
let tab = {url: '', title: '', loading: false};
let filterText = '';
let sourceFilter = '';

const familyHost = (host) => host.replace(/^www\./, '');

function newSite(u) {
  return {
    key: familyHost(u.hostname),
    origin: u.origin,
    pages: new Map(),
    robots: {sitemaps: [], rules: []},
    sitemap: {state: 'idle', files: 0, failed: 0},
    scan: null,
    expanded: new Set(['/']),
    generation: 0,
    variants: new Map(),
  };
}

function sameSite(s, u) {
  return (u.protocol === 'https:' || u.protocol === 'http:') && familyHost(u.hostname) === s.key;
}

// Adds (or updates) a page. Returns the page record, or null when it isn't on the site.
function addPage(s, href, source, extra) {
  let u;
  try {
    u = new URL(href, s.origin);
  } catch (e) {
    return null;
  }
  if (!sameSite(s, u)) return null;
  u.hash = '';
  const key = u.pathname + u.search;
  let p = s.pages.get(key);
  if (!p) {
    if (s.pages.size >= MAX_PAGES) return null;
    p = {key, path: u.pathname, search: u.search, sources: new Set(), title: '', label: '', status: 0,
      redirect: '', lastmod: ''};
    s.pages.set(key, p);
  }
  if (!p.sources.has(source)) p.sources.add(source);
  if (extra) {
    if (extra.title) p.title = extra.title;
    // Link text that is just the address says nothing new.
    if (extra.label && !p.label && !/^(https?:\/\/|\/)\S*$/i.test(extra.label)) p.label = extra.label;
    if (extra.lastmod && !p.lastmod) p.lastmod = extra.lastmod;
  }
  if (s === site) scheduleRender();
  return p;
}

function urlOf(s, key) {
  return s.origin + key;
}

// --- Sources ---

let linksTimer = 0;
function scheduleLinks() {
  clearTimeout(linksTimer);
  linksTimer = setTimeout(() => site && readLinks(site), 400);
}

async function readLinks(s) {
  const answers = await call('links');
  for (const json of answers || []) {
    let list;
    try {
      list = JSON.parse(json);
    } catch (e) {
      continue;
    }
    for (const [href, text] of list) addPage(s, href, 'page', {label: text});
  }
}

async function readSitemaps(s) {
  const gen = s.generation;
  s.sitemap = {state: 'running', files: 0, failed: 0};
  renderStatus();
  const robots = await fetchUrl(s.origin + '/robots.txt');
  if (gen !== s.generation) return;
  if (robots.ok && robots.status === 200 && !/html/i.test(robots.type)) s.robots = parseRobots(robots.text);

  const queue = s.robots.sitemaps.length ? [...s.robots.sitemaps]
                                         : [s.origin + '/sitemap.xml', s.origin + '/sitemap_index.xml'];
  const seen = new Set(queue);
  let active = 0;
  const worker = async () => {
    while (gen === s.generation) {
      if (!queue.length) {
        if (!active) return;
        await sleep(100);
        continue;
      }
      if (s.sitemap.files + s.sitemap.failed >= MAX_SITEMAP_FILES) return;
      const url = queue.shift();
      active++;
      const r = await fetchUrl(url);
      active--;
      if (gen !== s.generation) return;
      const parsed = r.ok && r.status < 400 && !/html/i.test(r.type) ? parseSitemap(r.text) : null;
      if (!parsed || parsed.kind === 'unknown') {
        s.sitemap.failed++;
      } else {
        s.sitemap.files++;
        if (parsed.kind === 'index') {
          for (const {loc} of parsed.urls) {
            if (!seen.has(loc)) {
              seen.add(loc);
              queue.push(loc);
            }
          }
        } else {
          for (const {loc, lastmod} of parsed.urls) addPage(s, loc, 'sitemap', {lastmod});
        }
      }
      if (s === site) renderStatus();
    }
  };
  await Promise.all([worker(), worker(), worker()]);
  if (gen !== s.generation) return;
  s.sitemap.state = 'done';
  if (s === site) {
    renderStatus();
    scheduleRender();
  }
}

function discover(s) {
  addPage(s, tab.url, 'page', {title: tab.title});
  readLinks(s);
  readSitemaps(s);
}

function canScan(s, p) {
  if (NOT_A_PAGE.test(p.path) || STATEFUL.test(p.key)) return false;
  if (!robotsAllows(s.robots.rules, p.key)) return false;
  return true;
}

function toggleScan(s) {
  if (s.scan && s.scan.running) {
    s.scan.running = false;
    renderStatus();
    return;
  }
  runScan(s);
}

async function runScan(s) {
  const gen = s.generation;
  const sc = s.scan = {running: true, fetched: 0, errors: 0, skipped: 0, cap: SCAN_CAP, queue: [],
    seen: new Set(s.scan ? s.scan.seen : []), active: 0};
  const push = (p, depth) => {
    if (!p || sc.seen.has(p.key)) return;
    sc.seen.add(p.key);
    if (p.search) {
      const n = (s.variants.get(p.path) || 0) + 1;
      s.variants.set(p.path, n);
      if (n > MAX_QUERY_VARIANTS) return;
    }
    if (!canScan(s, p)) {
      sc.skipped++;
      return;
    }
    sc.queue.push({p, depth});
  };
  // Breadth first from the home page and the page in the tab, then what's
  // already known (the page's links, then the sitemap's pages).
  push(addPage(s, s.origin + '/', 'scan'), 0);
  if (tab.url) {
    try {
      if (sameSite(s, new URL(tab.url))) push(s.pages.get(new URL(tab.url).pathname + new URL(tab.url).search), 0);
    } catch (e) {}
  }
  const known = [...s.pages.values()];
  for (const p of known) if (p.sources.has('page')) push(p, 1);
  for (const p of known) if (!p.sources.has('page')) push(p, 2);
  renderStatus();

  const live = () => sc.running && gen === s.generation;
  const worker = async () => {
    while (live() && sc.fetched < sc.cap) {
      if (!sc.queue.length) {
        if (!sc.active) return;
        await sleep(100);
        continue;
      }
      const {p, depth} = sc.queue.shift();
      sc.active++;
      const r = await fetchUrl(urlOf(s, p.key));
      sc.active--;
      if (gen !== s.generation) return;
      sc.fetched++;
      p.sources.add('scan');
      p.status = r.status || 0;
      if (!r.ok || r.status >= 400) sc.errors++;
      let finalUrl = null;
      try {
        finalUrl = new URL(r.url);
      } catch (e) {}
      if (finalUrl && finalUrl.pathname + finalUrl.search !== p.key) {
        p.redirect = sameSite(s, finalUrl) ? finalUrl.pathname + finalUrl.search : finalUrl.href;
        const target = addPage(s, finalUrl.href, 'scan');
        if (target) push(target, depth);
      }
      if (r.ok && r.status < 400 && /html/i.test(r.type) && r.text) {
        const doc = new DOMParser().parseFromString(r.text, 'text/html');
        const title = (doc.title || '').trim();
        const target = finalUrl && sameSite(s, finalUrl) ? s.pages.get(finalUrl.pathname + finalUrl.search) : p;
        if (target && title) target.title = title;
        let base = r.url;
        const baseEl = doc.querySelector('base[href]');
        if (baseEl) {
          try {
            base = new URL(baseEl.getAttribute('href'), r.url).href;
          } catch (e) {}
        }
        const links = doc.querySelectorAll(
            'a[href], area[href], link[rel~="canonical"][href], link[rel~="alternate"][href], ' +
            'link[rel~="next"][href], link[rel~="prev"][href]');
        for (const a of links) {
          let href;
          try {
            href = new URL(a.getAttribute('href'), base).href;
          } catch (e) {
            continue;
          }
          const label = (a.textContent || a.getAttribute('aria-label') || '').replace(/\s+/g, ' ').trim()
              .slice(0, 120);
          const found = addPage(s, href, 'scan', {label});
          if (found && depth + 1 <= SCAN_DEPTH) push(found, depth + 1);
        }
      }
      if (s === site) {
        renderStatus();
        scheduleRender();
      }
      await sleep(SCAN_GAP_MS);
    }
  };
  await Promise.all(Array.from({length: SCAN_WORKERS}, worker));
  sc.running = false;
  if (s === site) {
    renderStatus();
    scheduleRender();
  }
}

// --- The active tab ---

window.pxSiteMap = {
  reply(id, value) {
    const resolve = pending.get(id);
    if (resolve) {
      pending.delete(id);
      resolve(value);
    }
  },
  tab(t) {
    tab = {url: t.url || '', title: t.title || '', loading: !!t.loading};
    let u = null;
    try {
      u = new URL(tab.url);
    } catch (e) {}
    if (!u || (u.protocol !== 'https:' && u.protocol !== 'http:')) {
      site = null;
      renderAll();
      return;
    }
    const key = familyHost(u.hostname);
    let s = sites.get(key);
    const fresh = !s;
    if (fresh) {
      s = newSite(u);
      sites.set(key, s);
    }
    const changed = site !== s;
    site = s;
    if (fresh) discover(s);
    else addPage(s, tab.url, 'page', {title: tab.title});
    if (!tab.loading) scheduleLinks();
    revealCurrent();
    if (changed) renderAll();
    else scheduleRender();
  },
};

function currentKey() {
  try {
    const u = new URL(tab.url);
    return site && sameSite(site, u) ? u.pathname + u.search : '';
  } catch (e) {
    return '';
  }
}

// Expands the folders down to the page in the tab.
function revealCurrent() {
  const key = currentKey();
  if (!key) return;
  const parts = key.split('?')[0].split('/').filter(Boolean);
  let path = '/';
  site.expanded.add(path);
  for (let i = 0; i < parts.length - 1; i++) {
    path += parts[i] + '/';
    site.expanded.add(path);
  }
}

// --- Tree ---

function visiblePages() {
  const out = [];
  for (const p of site.pages.values()) {
    if (sourceFilter && !p.sources.has(sourceFilter)) continue;
    out.push(p);
  }
  return out;
}

function decode(s) {
  try {
    return decodeURIComponent(s);
  } catch (e) {
    return s;
  }
}

// Node: {name, path ("/a/b/"), children: Map, page, variants: [], total}
function buildTree(pages) {
  const root = {name: '', path: '/', children: new Map(), page: null, variants: [], total: 0};
  for (const p of pages) {
    const parts = p.path.split('/').filter(Boolean);
    let node = root;
    node.total++;
    let path = '/';
    for (const part of parts) {
      path += part + '/';
      let next = node.children.get(part);
      if (!next) {
        next = {name: part, path, children: new Map(), page: null, variants: [], total: 0};
        node.children.set(part, next);
      }
      next.total++;
      node = next;
    }
    if (p.search) node.variants.push(p);
    // "/blog" and "/blog/" are one node; the first one found stands for it.
    else if (!node.page) node.page = p;
  }
  return root;
}

const collator = new Intl.Collator(undefined, {numeric: true, sensitivity: 'base'});
const CHILD_LIMIT = 500;
const FLAT_LIMIT = 2000;
const showAll = new Set();

function pageRow(p, label, depth, opts) {
  const row = document.createElement('div');
  row.className = 'row page';
  row.setAttribute('role', 'treeitem');
  row.tabIndex = 0;
  row.style.paddingLeft = 4 + depth * 14 + 'px';
  row.dataset.key = p.key;
  if (p.key === currentKey()) row.classList.add('current');
  if (opts && opts.twisty) row.appendChild(opts.twisty);
  row.appendChild(iconEl(opts && opts.folder ? 'folder' : 'file', 'kind'));
  const name = document.createElement('span');
  name.className = 'name';
  name.textContent = label;
  name.title = urlOf(site, p.key);
  row.appendChild(name);
  const title = p.title || p.label;
  if (title) {
    const t = document.createElement('span');
    t.className = 'title';
    t.textContent = title;
    t.title = title;
    row.appendChild(t);
  }
  if (p.status >= 400) {
    const code = document.createElement('span');
    code.className = 'code';
    code.textContent = String(p.status);
    row.appendChild(code);
  } else if (p.redirect) {
    const code = document.createElement('span');
    code.className = 'code redirect';
    code.textContent = '→';
    code.title = 'Redirects to ' + p.redirect;
    row.appendChild(code);
  }
  if (opts && opts.count) row.appendChild(opts.count);
  const dots = document.createElement('span');
  dots.className = 'dots';
  const found = [];
  for (const src of ['sitemap', 'page', 'scan']) {
    if (p.sources.has(src)) {
      const d = document.createElement('span');
      d.className = 'dot ' + src;
      dots.appendChild(d);
      found.push(src);
    }
  }
  dots.title = 'Found by: ' + found.join(', ') + (p.lastmod ? '\nLast modified: ' + p.lastmod : '');
  row.appendChild(dots);
  const tabButton = document.createElement('button');
  tabButton.type = 'button';
  tabButton.className = 'icon-button open-tab';
  tabButton.title = 'Open in new tab';
  tabButton.tabIndex = -1;
  tabButton.innerHTML = svg('external-link');
  tabButton.dataset.action = 'tab';
  row.appendChild(tabButton);
  return row;
}

function folderRow(node, depth, open) {
  const twisty = iconEl('chevron-right', 'twisty' + (open ? ' open' : ''));
  twisty.dataset.action = 'toggle';
  const count = document.createElement('span');
  count.className = 'count';
  count.textContent = node.total.toLocaleString();
  if (node.page) {
    const row = pageRow(node.page, decode(node.name) || '/', depth, {twisty, folder: true, count});
    row.dataset.folder = node.path;
    row.setAttribute('aria-expanded', String(open));
    return row;
  }
  const row = document.createElement('div');
  row.className = 'row folder-only';
  row.setAttribute('role', 'treeitem');
  row.setAttribute('aria-expanded', String(open));
  row.tabIndex = 0;
  row.style.paddingLeft = 4 + depth * 14 + 'px';
  row.dataset.folder = node.path;
  row.appendChild(twisty);
  row.appendChild(iconEl('folder', 'kind'));
  const name = document.createElement('span');
  name.className = 'name';
  name.textContent = decode(node.name) || '/';
  name.title = 'No page at ' + node.path + ' was found';
  row.appendChild(name);
  row.appendChild(count);
  return row;
}

function renderNode(node, depth, out) {
  const hasKids = node.children.size > 0 || node.variants.length > 0;
  const open = site.expanded.has(node.path);
  if (hasKids) {
    out.appendChild(folderRow(node, depth, open));
  } else if (node.page) {
    out.appendChild(pageRow(node.page, decode(node.name) || '/', depth,
                            {twisty: iconEl('chevron-right', 'twisty none')}));
    return;
  }
  if (!hasKids || !open) return;
  const kids = [...node.children.values()].sort((a, b) => collator.compare(a.name, b.name));
  const limit = showAll.has(node.path) ? Infinity : CHILD_LIMIT;
  let shown = 0;
  for (const v of node.variants.sort((a, b) => collator.compare(a.search, b.search))) {
    if (shown++ >= limit) break;
    out.appendChild(pageRow(v, decode(v.search), depth + 1, {twisty: iconEl('chevron-right', 'twisty none')}));
  }
  for (const kid of kids) {
    if (shown++ >= limit) break;
    renderNode(kid, depth + 1, out);
  }
  const total = node.variants.length + kids.length;
  if (total > limit) {
    const more = document.createElement('div');
    more.className = 'row folder-only';
    more.style.paddingLeft = 4 + (depth + 1) * 14 + 'px';
    more.dataset.more = node.path;
    more.tabIndex = 0;
    const name = document.createElement('span');
    name.className = 'name';
    name.textContent = `Show all ${total.toLocaleString()}`;
    more.appendChild(name);
    out.appendChild(more);
  }
}

function renderFlat(pages, out) {
  const needle = filterText.toLowerCase();
  const hits = pages.filter((p) => decode(p.key).toLowerCase().includes(needle) ||
                                   (p.title || p.label).toLowerCase().includes(needle));
  hits.sort((a, b) => collator.compare(a.key, b.key));
  for (const p of hits.slice(0, FLAT_LIMIT)) out.appendChild(pageRow(p, decode(p.key), 0));
  if (hits.length > FLAT_LIMIT) {
    const more = document.createElement('div');
    more.id = 'empty';
    more.textContent = `${(hits.length - FLAT_LIMIT).toLocaleString()} more. Narrow the filter.`;
    out.appendChild(more);
  }
  return hits.length;
}

let renderQueued = false;
let lastRender = 0;
function scheduleRender() {
  if (renderQueued) return;
  renderQueued = true;
  // At most four times a second while sources are still coming in.
  const wait = Math.max(0, 250 - (performance.now() - lastRender));
  setTimeout(() => requestAnimationFrame(() => {
    renderQueued = false;
    lastRender = performance.now();
    renderAll();
  }), wait);
}

function renderAll() {
  renderHeader();
  renderStatus();
  const tree = $('tree');
  const empty = $('empty');
  const scrollTop = tree.scrollTop;
  const focusedKey = document.activeElement && document.activeElement.closest &&
      document.activeElement.closest('.row') && (document.activeElement.dataset.folder ||
                                                 document.activeElement.dataset.key);
  tree.textContent = '';
  if (!site) {
    empty.hidden = false;
    empty.textContent = 'Open a website to see its pages.';
    return;
  }
  const pages = visiblePages();
  const out = document.createDocumentFragment();
  let count = pages.length;
  if (filterText) {
    count = renderFlat(pages, out);
    tree.classList.add('flat');
  } else {
    tree.classList.remove('flat');
    if (pages.length) renderNode(buildTree(pages), 0, out);
  }
  tree.appendChild(out);
  tree.scrollTop = scrollTop;
  if (focusedKey) {
    const again = tree.querySelector(`[data-folder="${CSS.escape(focusedKey)}"], [data-key="${CSS.escape(focusedKey)}"]`);
    if (again) again.focus({preventScroll: true});
  }
  empty.hidden = count > 0;
  if (!count) {
    empty.textContent = filterText ? 'No paths match.'
        : sourceFilter ? 'Nothing found this way yet.'
        : 'Looking for pages…';
  }
}

function renderHeader() {
  $('site-host').textContent = site ? site.key : 'Site Map';
  const counts = {sitemap: 0, page: 0, scan: 0};
  if (site) {
    for (const p of site.pages.values()) for (const src of p.sources) counts[src]++;
  }
  $('site-summary').textContent = site
      ? `${site.pages.size.toLocaleString()} page${site.pages.size === 1 ? '' : 's'}` : '';
  for (const seg of document.querySelectorAll('.seg')) {
    const src = seg.dataset.source;
    const label = {'': 'All', sitemap: 'Sitemap', page: 'Page', scan: 'Scan'}[src];
    const n = src ? counts[src] : site ? site.pages.size : 0;
    seg.innerHTML = '';
    seg.append(label);
    if (site) {
      const span = document.createElement('span');
      span.className = 'n';
      span.textContent = n.toLocaleString();
      seg.appendChild(span);
    }
    seg.setAttribute('aria-pressed', String(src === sourceFilter));
  }
  for (const id of ['scan', 'refresh', 'copy']) $(id).disabled = !site;
}

function renderStatus() {
  const parts = [];
  if (site) {
    const sm = site.sitemap;
    if (sm.state === 'running') {
      parts.push(`Reading sitemaps… ${sm.files} file${sm.files === 1 ? '' : 's'}`);
    } else if (sm.state === 'done') {
      parts.push(sm.files ? `Sitemap: ${sm.files} file${sm.files === 1 ? '' : 's'}` : 'No sitemap found');
    }
    const sc = site.scan;
    if (sc) {
      const extra = (sc.errors ? `, ${sc.errors} error${sc.errors === 1 ? '' : 's'}` : '') +
          (sc.skipped ? `, ${sc.skipped} skipped (robots.txt or files)` : '');
      parts.push(sc.running ? `Scanning… ${sc.fetched} of up to ${sc.cap}${extra}`
                            : `Scanned ${sc.fetched} page${sc.fetched === 1 ? '' : 's'}${extra}`);
    }
  }
  $('status').textContent = parts.join(' · ');
  const running = !!(site && site.scan && site.scan.running);
  $('scan').classList.toggle('running', running);
  $('scan-label').textContent = running ? 'Stop' : site && site.scan ? 'Scan more' : 'Scan';
  $('scan').querySelector('.icon').innerHTML = svg(running ? 'square' : 'radar');
}

// --- Input ---

function howFor(e) {
  // As with links: ⌘-click opens in the background, ⌘⇧-click in front; middle click too.
  if (e.button === 1 || e.metaKey || e.ctrlKey) return e.shiftKey ? 'tab' : 'background';
  return 'current';
}

function toggleFolder(path) {
  if (site.expanded.has(path)) site.expanded.delete(path);
  else site.expanded.add(path);
  renderAll();
}

function activate(row, e, forceHow) {
  if (row.dataset.more) {
    showAll.add(row.dataset.more);
    renderAll();
    return;
  }
  const action = e && e.target.closest('[data-action]');
  if (action && action.dataset.action === 'toggle' && row.dataset.folder) {
    toggleFolder(row.dataset.folder);
    return;
  }
  if (row.dataset.key) {
    const how = forceHow || (action && action.dataset.action === 'tab' ? 'tab' : e ? howFor(e) : 'current');
    open(urlOf(site, row.dataset.key), how);
    return;
  }
  if (row.dataset.folder) toggleFolder(row.dataset.folder);
}

$('tree').addEventListener('click', (e) => {
  const row = e.target.closest('.row');
  if (row && site) activate(row, e);
});
$('tree').addEventListener('auxclick', (e) => {
  const row = e.target.closest('.row');
  if (row && site && e.button === 1 && row.dataset.key) {
    e.preventDefault();
    open(urlOf(site, row.dataset.key), 'background');
  }
});
$('tree').addEventListener('keydown', (e) => {
  const row = e.target.closest('.row');
  if (!row || !site) return;
  const rows = [...$('tree').querySelectorAll('.row')];
  const i = rows.indexOf(row);
  const folder = row.dataset.folder;
  if (e.key === 'ArrowDown' && rows[i + 1]) rows[i + 1].focus();
  else if (e.key === 'ArrowUp' && rows[i - 1]) rows[i - 1].focus();
  else if (e.key === 'ArrowRight' && folder && !site.expanded.has(folder)) toggleFolder(folder);
  else if (e.key === 'ArrowLeft' && folder && site.expanded.has(folder)) toggleFolder(folder);
  else if (e.key === 'Enter') activate(row, null, e.metaKey ? (e.shiftKey ? 'tab' : 'background') : 'current');
  else return;
  e.preventDefault();
});

$('filter').addEventListener('input', (e) => {
  filterText = e.target.value.trim();
  renderAll();
});
$('filter').addEventListener('keydown', (e) => {
  if (e.key === 'ArrowDown') {
    const first = $('tree').querySelector('.row');
    if (first) {
      first.focus();
      e.preventDefault();
    }
  }
});
$('sources').addEventListener('click', (e) => {
  const seg = e.target.closest('.seg');
  if (!seg) return;
  sourceFilter = seg.dataset.source;
  renderAll();
});
$('scan').addEventListener('click', () => site && toggleScan(site));
$('refresh').addEventListener('click', () => {
  if (!site) return;
  const s = site;
  if (s.scan) s.scan.running = false;
  sites.delete(s.key);
  const u = new URL(s.origin);
  const fresh = newSite(u);
  fresh.generation = s.generation + 1;
  s.generation++;
  sites.set(fresh.key, fresh);
  site = fresh;
  showAll.clear();
  discover(fresh);
  revealCurrent();
  renderAll();
});
$('copy').addEventListener('click', async () => {
  if (!site) return;
  const pages = visiblePages().filter((p) => !filterText || decode(p.key).toLowerCase()
      .includes(filterText.toLowerCase()) || (p.title || p.label).toLowerCase().includes(filterText.toLowerCase()));
  pages.sort((a, b) => collator.compare(a.key, b.key));
  const text = pages.map((p) => urlOf(site, p.key)).join('\n');
  try {
    await navigator.clipboard.writeText(text);
  } catch (e) {
    const area = document.createElement('textarea');
    area.value = text;
    document.body.appendChild(area);
    area.select();
    document.execCommand('copy');
    area.remove();
  }
  $('status').textContent = `Copied ${pages.length.toLocaleString()} URL${pages.length === 1 ? '' : 's'}`;
  setTimeout(renderStatus, 2500);
});
$('close').addEventListener('click', () => chrome.send('close', []));
document.addEventListener('keydown', (e) => {
  if (e.key === 'Escape' && document.activeElement === $('filter') && $('filter').value) {
    $('filter').value = '';
    filterText = '';
    renderAll();
  } else if ((e.metaKey || e.ctrlKey) && e.key === 'f') {
    $('filter').focus();
    $('filter').select();
    e.preventDefault();
  }
});

renderAll();
chrome.send('ready', []);
