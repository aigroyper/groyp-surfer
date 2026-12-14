// Parallax Notes: the library (folder tree), saving, syncing with disk,
// export, find. Talks to parallax_notes_ui.cc with chrome.send; replies come
// back through window.pxNotes.reply(id, value), pushes through
// window.pxNotes.event(name, value).
'use strict';

const $ = (id) => document.getElementById(id);
const PANEL = new URLSearchParams(location.search).get('panel') === '1';
document.body.classList.toggle('panel', PANEL);

// ---------- icons (Lucide, ISC) ----------

const FILE = '<path d="M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7Z"/><path d="M14 2v4a2 2 0 0 0 2 2h4"/>';
const FOLDER = '<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>';
const ICONS = {
  'file-plus': FILE + '<path d="M9 15h6"/><path d="M12 18v-6"/>',
  'file-text': FILE + '<path d="M10 9H8"/><path d="M16 13H8"/><path d="M16 17H8"/>',
  'file-down': FILE + '<path d="M12 18v-6"/><path d="m9 15 3 3 3-3"/>',
  'folder-plus': '<path d="M12 10v6"/><path d="M9 13h6"/>' + FOLDER,
  folder: FOLDER,
  'folder-open': '<path d="m6 14 1.5-2.9A2 2 0 0 1 9.24 10H20a2 2 0 0 1 1.94 2.5l-1.54 6a2 2 0 0 1-1.95 1.5H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H18a2 2 0 0 1 2 2v2"/>',
  more: '<circle cx="12" cy="12" r="1"/><circle cx="19" cy="12" r="1"/><circle cx="5" cy="12" r="1"/>',
  search: '<circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/>',
  x: '<path d="M18 6 6 18"/><path d="m6 6 12 12"/>',
  'chevron-right': '<path d="m9 18 6-6-6-6"/>',
  'chevron-up': '<path d="m18 15-6-6-6 6"/>',
  'chevron-down': '<path d="m6 9 6 6 6-6"/>',
  'panel-left': '<rect width="18" height="18" x="3" y="3" rx="2"/><path d="M9 3v18"/>',
  share: '<path d="M4 12v8a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-8"/><polyline points="16 6 12 2 8 6"/><line x1="12" x2="12" y1="2" y2="15"/>',
  'maximize-2': '<polyline points="15 3 21 3 21 9"/><polyline points="9 21 3 21 3 15"/><line x1="21" x2="14" y1="3" y2="10"/><line x1="3" x2="10" y1="21" y2="14"/>',
  bold: '<path d="M6 12h9a4 4 0 0 1 0 8H7a1 1 0 0 1-1-1V5a1 1 0 0 1 1-1h7a4 4 0 0 1 0 8"/>',
  italic: '<line x1="19" x2="10" y1="4" y2="4"/><line x1="14" x2="5" y1="20" y2="20"/><line x1="15" x2="9" y1="4" y2="20"/>',
  strikethrough: '<path d="M16 4H9a3 3 0 0 0-2.83 4"/><path d="M14 12a4 4 0 0 1 0 8H6"/><line x1="4" x2="20" y1="12" y2="12"/>',
  code: '<polyline points="16 18 22 12 16 6"/><polyline points="8 6 2 12 8 18"/>',
  link: '<path d="M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71"/><path d="M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71"/>',
  list: '<path d="M3 12h.01"/><path d="M3 18h.01"/><path d="M3 6h.01"/><path d="M8 12h13"/><path d="M8 18h13"/><path d="M8 6h13"/>',
  'list-ordered': '<path d="M10 12h11"/><path d="M10 18h11"/><path d="M10 6h11"/><path d="M4 10h2"/><path d="M4 6h1v4"/><path d="M6 18H4c0-1 2-2 2-3s-1-1.5-2-1"/>',
  'list-todo': '<rect x="3" y="5" width="6" height="6" rx="1"/><path d="m3 17 2 2 4-4"/><path d="M13 6h8"/><path d="M13 12h8"/><path d="M13 18h8"/>',
  quote: '<path d="M16 3a2 2 0 0 0-2 2v6a2 2 0 0 0 2 2 1 1 0 0 1 1 1v1a2 2 0 0 1-2 2 1 1 0 0 0-1 1v2a1 1 0 0 0 1 1 6 6 0 0 0 6-6V5a2 2 0 0 0-2-2z"/><path d="M5 3a2 2 0 0 0-2 2v6a2 2 0 0 0 2 2 1 1 0 0 1 1 1v1a2 2 0 0 1-2 2 1 1 0 0 0-1 1v2a1 1 0 0 0 1 1 6 6 0 0 0 6-6V5a2 2 0 0 0-2-2z"/>',
  'square-code': '<path d="m10 9-3 3 3 3"/><path d="m14 15 3-3-3-3"/><rect x="3" y="3" width="18" height="18" rx="2"/>',
  table: '<path d="M12 3v18"/><rect width="18" height="18" x="3" y="3" rx="2"/><path d="M3 9h18"/><path d="M3 15h18"/>',
  image: '<rect width="18" height="18" x="3" y="3" rx="2" ry="2"/><circle cx="9" cy="9" r="2"/><path d="m21 15-3.086-3.086a2 2 0 0 0-2.828 0L6 21"/>',
  minus: '<path d="M5 12h14"/>',
  'trash-2': '<path d="M3 6h18"/><path d="M19 6v14c0 1-1 2-2 2H7c-1 0-2-1-2-2V6"/><path d="M8 6V4c0-1 1-2 2-2h4c1 0 2 1 2 2v2"/><line x1="10" x2="10" y1="11" y2="17"/><line x1="14" x2="14" y1="11" y2="17"/>',
  pencil: '<path d="M21.174 6.812a1 1 0 0 0-3.986-3.987L3.842 16.174a2 2 0 0 0-.5.83l-1.321 4.352a.5.5 0 0 0 .623.622l4.353-1.32a2 2 0 0 0 .83-.497z"/><path d="m15 5 4 4"/>',
  'external-link': '<path d="M15 3h6v6"/><path d="M10 14 21 3"/><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/>',
  refresh: '<path d="M3 12a9 9 0 0 1 9-9 9.75 9.75 0 0 1 6.74 2.74L21 8"/><path d="M21 3v5h-5"/><path d="M21 12a9 9 0 0 1-9 9 9.75 9.75 0 0 1-6.74-2.74L3 16"/><path d="M8 16H3v5"/>',
  'rows-plus': '<path d="M3 12h18"/><rect width="18" height="18" x="3" y="3" rx="2"/><path d="M12 15v4"/><path d="M10 17h4"/>',
  'columns-plus': '<path d="M12 3v18"/><rect width="18" height="18" x="3" y="3" rx="2"/><path d="M15 12h4"/><path d="M17 10v4"/>',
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

// ---------- browser messages ----------

let nextId = 1;
const pending = new Map();
function call(name, ...args) {
  return new Promise((resolve) => {
    const id = nextId++;
    pending.set(id, resolve);
    chrome.send(name, [id, ...args]);
  });
}
const handlers = {};
window.pxNotes = {
  reply(id, value) {
    const resolve = pending.get(id);
    if (resolve) { pending.delete(id); resolve(value); }
  },
  event(name, value) {
    if (handlers[name]) handlers[name](value);
  },
};

// ---------- paths ----------

const baseName = (rel) => rel.split('/').pop();
const dirName = (rel) => rel.includes('/') ? rel.slice(0, rel.lastIndexOf('/')) : '';
const join = (dir, name) => dir ? `${dir}/${name}` : name;
const stem = (name) => name.replace(/\.(md|markdown)$/i, '');
const isNote = (name) => /\.(md|markdown)$/i.test(name);

// `href` (relative to the note `from`) as a path from the notes folder, or
// null if it climbs out of it.
function resolveRel(from, href) {
  let path = href.split('#')[0].split('?')[0];
  try { path = decodeURI(path); } catch (e) { /* keep as typed */ }
  const parts = path.startsWith('/') ? [] : dirName(from).split('/').filter(Boolean);
  for (const p of path.split('/')) {
    if (!p || p === '.') continue;
    if (p === '..') { if (!parts.length) return null; parts.pop(); continue; }
    parts.push(p);
  }
  return parts.join('/');
}

// Path from the note `from` to `rel` (both from the notes folder).
function relativeTo(from, rel) {
  const a = dirName(from).split('/').filter(Boolean);
  const b = rel.split('/');
  let i = 0;
  while (i < a.length && i < b.length - 1 && a[i] === b[i]) i++;
  return [...Array(a.length - i).fill('..'), ...b.slice(i)].join('/');
}

function cleanName(name) {
  return name.replace(/[\/\\:\u0000-\u001f]/g, ' ').replace(/\s+/g, ' ').trim().replace(/^\.+/, '').slice(0, 80).trim();
}

// ---------- state ----------

const S = {
  root: '',
  entries: [],          // [{path, dir, mtime}]
  current: null,        // open note, relative to the notes folder
  mtime: 0,             // its mtime when last read or written
  saved: null,          // Markdown last read or written
  saving: false,
  again: false,         // another save was asked for while saving
  conflict: false,
  missing: false,
  fresh: new Set(),     // notes made this session, still named from their first line
  expanded: new Set(JSON.parse(localStorage.getItem('notes.expanded') || '[]')),
};

const editor = new NotesEditor($('doc'), $('toolbar'), {
  onChange: () => { scheduleSave(); updateWords(); if (!$('find').hidden) runFind(false); },
  saveImages,
  loadImages,
  openLink,
  editLink,
  pickImage: () => { rememberSelection(); $('image-input').click(); },
});

// ---------- status, toast ----------

function status(text, error) {
  $('status').textContent = text;
  $('status').classList.toggle('error', !!error);
}

let toastTimer = 0;
function toast(text, action, fn) {
  $('toast-text').textContent = text;
  $('toast-action').hidden = !action;
  $('toast-action').textContent = action || '';
  $('toast-action').onclick = () => { $('toast').hidden = true; fn && fn(); };
  $('toast').hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { $('toast').hidden = true; }, action ? 7000 : 4000);
}

function updateWords() {
  if (!S.current) { $('words').textContent = ''; return; }
  const text = $('doc').innerText || '';
  const words = (text.match(/[\p{L}\p{N}'’-]+/gu) || []).length;
  const minutes = Math.max(1, Math.round(words / 230));
  $('words').textContent = `${words.toLocaleString()} word${words === 1 ? '' : 's'} · ${minutes} min read`;
}

// ---------- tree ----------

function sortEntries(list) {
  return list.sort((a, b) => (b.dir - a.dir) ||
    baseName(a.path).localeCompare(baseName(b.path), undefined, {numeric: true, sensitivity: 'base'}));
}

function renderTree() {
  const tree = $('tree');
  const filter = $('filter').value.trim().toLowerCase();
  tree.textContent = '';
  const byParent = new Map();
  for (const e of S.entries) {
    const parent = dirName(e.path);
    if (!byParent.has(parent)) byParent.set(parent, []);
    byParent.get(parent).push(e);
  }
  for (const list of byParent.values()) sortEntries(list);

  // With a filter: matching notes and the folders that hold them.
  let keep = null;
  if (filter) {
    keep = new Set();
    for (const e of S.entries) {
      if (!e.dir && stem(baseName(e.path)).toLowerCase().includes(filter)) {
        let p = e.path;
        while (p) { keep.add(p); p = dirName(p); }
      }
    }
  }

  const add = (parent, depth) => {
    for (const e of byParent.get(parent) || []) {
      if (keep && !keep.has(e.path)) continue;
      const row = document.createElement('div');
      row.className = 'row';
      row.dataset.path = e.path;
      row.dataset.dir = e.dir ? '1' : '';
      row.style.paddingLeft = `${8 + depth * 14}px`;
      row.setAttribute('role', 'treeitem');
      row.draggable = true;
      const open = e.dir && (keep || S.expanded.has(e.path));
      if (e.dir) {
        row.appendChild(iconEl('chevron-right', 'icon chev'));
        row.classList.toggle('open', !!open);
        row.appendChild(iconEl(open ? 'folder-open' : 'folder'));
      } else {
        row.appendChild(Object.assign(document.createElement('span'), {className: 'spacer-chev'}));
        row.appendChild(iconEl('file-text'));
      }
      const name = document.createElement('span');
      name.className = 'name';
      name.textContent = e.dir ? baseName(e.path) : stem(baseName(e.path));
      row.appendChild(name);
      row.title = e.path;
      if (e.path === S.current) row.classList.add('current');
      tree.appendChild(row);
      if (open) add(e.path, depth + 1);
    }
  };
  add('', 0);
  if (!tree.firstChild) {
    tree.appendChild(Object.assign(document.createElement('div'), {
      className: 'tree-empty',
      textContent: filter ? 'No notes match.' : 'No notes yet.',
    }));
  }
}

async function refreshTree() {
  const r = await call('list');
  if (!r || !r.ok) { status(r ? r.error : 'Notes folder unavailable', true); return; }
  S.root = r.root;
  S.entries = r.entries;
  $('root-path').textContent = r.root.replace(/^\/Users\/[^/]+/, '~');
  renderTree();
}

function toggleFolder(path) {
  if (S.expanded.has(path)) S.expanded.delete(path); else S.expanded.add(path);
  localStorage.setItem('notes.expanded', JSON.stringify([...S.expanded]));
  renderTree();
}

function revealIn(path) {
  let p = dirName(path);
  while (p) { S.expanded.add(p); p = dirName(p); }
  localStorage.setItem('notes.expanded', JSON.stringify([...S.expanded]));
}

$('tree').addEventListener('click', (e) => {
  const row = e.target.closest('.row');
  if (!row || row.querySelector('input.rename')) return;
  if (row.dataset.dir) toggleFolder(row.dataset.path);
  else openNote(row.dataset.path);
});
$('tree').addEventListener('dblclick', (e) => {
  const row = e.target.closest('.row');
  if (row && !row.dataset.dir) startRename(row.dataset.path);
});
$('tree').addEventListener('contextmenu', (e) => {
  e.preventDefault();
  const row = e.target.closest('.row');
  if (!row) { folderMenu(e.clientX, e.clientY); return; }
  rowMenu(row.dataset.path, !!row.dataset.dir, e.clientX, e.clientY);
});
$('filter').addEventListener('input', renderTree);

// Drag a row onto a folder (or the empty part of the list) to move it.
let dragging = null;
$('tree').addEventListener('dragstart', (e) => {
  const row = e.target.closest('.row');
  if (!row) return;
  dragging = row.dataset.path;
  e.dataTransfer.effectAllowed = 'move';
  e.dataTransfer.setData('text/plain', row.dataset.path);
});
$('tree').addEventListener('dragend', () => { dragging = null; clearDrop(); });
function clearDrop() {
  for (const r of document.querySelectorAll('.row.drop')) r.classList.remove('drop');
  $('tree').classList.remove('drop-root');
}
function dropTarget(e) {
  const row = e.target.closest('.row');
  if (!row) return '';
  return row.dataset.dir ? row.dataset.path : dirName(row.dataset.path);
}
$('tree').addEventListener('dragover', (e) => {
  if (!dragging) return;
  const target = dropTarget(e);
  if (target === dirName(dragging) || target === dragging || target.startsWith(dragging + '/')) return;
  e.preventDefault();
  clearDrop();
  const row = target && document.querySelector(`.row[data-path="${CSS.escape(target)}"]`);
  if (row) row.classList.add('drop'); else $('tree').classList.add('drop-root');
});
$('tree').addEventListener('drop', async (e) => {
  if (!dragging) return;
  e.preventDefault();
  const from = dragging;
  const target = dropTarget(e);
  clearDrop();
  dragging = null;
  await moveEntry(from, join(target, baseName(from)));
  if (target) { S.expanded.add(target); }
});

async function moveEntry(from, to) {
  if (from === S.current || (S.current && S.current.startsWith(from + '/'))) await flush();
  const r = await call('move', from, to);
  if (!r.ok) { toast(r.error); return null; }
  if (S.current === from) {
    S.current = r.path;
    if (S.fresh.delete(from)) S.fresh.add(r.path);
    showNoteName();
    rememberLast();
  } else if (S.current && S.current.startsWith(from + '/')) {
    S.current = r.path + S.current.slice(from.length);
    showNoteName();
    rememberLast();
  }
  await refreshTree();
  return r.path;
}

function startRename(path) {
  const row = document.querySelector(`.row[data-path="${CSS.escape(path)}"]`);
  if (!row) return;
  const name = row.querySelector('.name');
  const isDir = !!row.dataset.dir;
  const input = document.createElement('input');
  input.className = 'rename';
  input.value = isDir ? baseName(path) : stem(baseName(path));
  name.replaceWith(input);
  row.draggable = false;
  input.focus();
  input.select();
  let done = false;
  const finish = async (commit) => {
    if (done) return;
    done = true;
    const value = cleanName(input.value);
    if (!commit || !value || value === (isDir ? baseName(path) : stem(baseName(path)))) {
      renderTree();
      return;
    }
    S.fresh.delete(path);
    await moveEntry(path, join(dirName(path), isDir ? value : value + '.md'));
  };
  input.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') { e.preventDefault(); finish(true); }
    if (e.key === 'Escape') { e.preventDefault(); finish(false); }
  });
  input.addEventListener('blur', () => finish(true));
}

// ---------- menus ----------

function showMenu(items, x, y) {
  const menu = $('menu');
  menu.textContent = '';
  for (const item of items) {
    if (item === '-') { menu.appendChild(document.createElement('hr')); continue; }
    const b = document.createElement('button');
    b.type = 'button';
    if (item.danger) b.className = 'danger';
    if (item.icon) b.appendChild(iconEl(item.icon));
    b.appendChild(document.createTextNode(item.label));
    b.addEventListener('click', () => { hideMenu(); item.run(); });
    menu.appendChild(b);
  }
  menu.hidden = false;
  const r = menu.getBoundingClientRect();
  menu.style.left = `${Math.max(6, Math.min(x, innerWidth - r.width - 6))}px`;
  menu.style.top = `${Math.max(6, Math.min(y, innerHeight - r.height - 6))}px`;
  menu.querySelector('button')?.focus();
}
function hideMenu() { $('menu').hidden = true; }
document.addEventListener('mousedown', (e) => {
  if (!$('menu').hidden && !e.target.closest('#menu')) hideMenu();
  if (!$('popover').hidden && !e.target.closest('#popover')) $('popover').hidden = true;
});
function menuAt(button, items) {
  const r = button.getBoundingClientRect();
  showMenu(items, r.left, r.bottom + 4);
}

function rowMenu(path, isDir, x, y) {
  const items = [];
  if (isDir) {
    items.push({label: 'New Note Here', icon: 'file-plus', run: () => newNote(path)});
    items.push({label: 'New Folder Here', icon: 'folder-plus', run: () => newFolder(path)});
    items.push('-');
  } else {
    items.push({label: 'Open', icon: 'file-text', run: () => openNote(path)});
    if (!PANEL) items.push({label: 'Open in New Tab', icon: 'external-link', run: () => call('expand', path)});
    items.push('-');
  }
  items.push({label: 'Rename', icon: 'pencil', run: () => startRename(path)});
  items.push({label: 'Show in Finder', icon: 'folder', run: () => call('reveal', path)});
  items.push('-');
  items.push({label: 'Move to Trash', icon: 'trash-2', danger: true, run: () => trash(path)});
  showMenu(items, x, y);
}

function folderMenu(x, y) {
  showMenu([
    {label: 'New Note', icon: 'file-plus', run: () => newNote('')},
    {label: 'New Folder', icon: 'folder-plus', run: () => newFolder('')},
    '-',
    {label: 'Show Notes Folder in Finder', icon: 'folder', run: () => call('reveal', '')},
    {label: 'Change Notes Folder…', icon: 'folder-open', run: chooseFolder},
    {label: 'Refresh', icon: 'refresh', run: refreshTree},
  ], x, y);
}

$('folder-menu').addEventListener('click', (e) => {
  const r = e.currentTarget.getBoundingClientRect();
  folderMenu(r.left, r.bottom + 4);
});
$('side-foot').addEventListener('click', () => call('reveal', ''));

async function chooseFolder() {
  await flush();
  const r = await call('chooseFolder');
  if (r && !r.ok && !r.canceled) toast(r.error);
}

handlers.root = async () => {
  S.current = null;
  S.expanded.clear();
  localStorage.setItem('notes.expanded', '[]');
  await refreshTree();
  showEmpty();
  const first = mostRecent();
  if (first) openNote(first);
};

// ---------- notes ----------

function mostRecent() {
  const notes = S.entries.filter((e) => !e.dir).sort((a, b) => b.mtime - a.mtime);
  return notes.length ? notes[0].path : null;
}

function showEmpty() {
  $('doc').hidden = true;
  $('empty').hidden = false;
  $('toolbar').hidden = true;
  $('title').value = '';
  $('title').disabled = true;
  $('crumb').textContent = '';
  $('export').hidden = true;
  $('expand').hidden = true;
  $('words').textContent = '';
  status('');
}

function showNoteName() {
  $('title').value = stem(baseName(S.current));
  $('title').disabled = false;
  $('crumb').textContent = dirName(S.current).split('/').filter(Boolean).join(' › ');
  document.title = stem(baseName(S.current)) + ' – Notes';
  if (!PANEL) history.replaceState(null, '', '#' + encodeURIComponent(S.current));
  for (const r of document.querySelectorAll('.row.current')) r.classList.remove('current');
  document.querySelector(`.row[data-path="${CSS.escape(S.current)}"]`)?.classList.add('current');
}

function rememberLast() { call('setLast', S.current || ''); }

async function openNote(rel, opts = {}) {
  if (rel === S.current && !opts.reload) { closeDrawer(); return true; }
  await flush();
  const r = await call('read', rel);
  if (!r.ok) {
    toast(r.error === 'missing' ? `“${stem(baseName(rel))}” isn't there any more.` : r.error);
    return false;
  }
  if (S.current !== rel) S.fresh.forEach((p) => p !== rel && S.fresh.delete(p));
  S.current = rel;
  S.mtime = r.mtime;
  S.saved = r.text;
  S.conflict = false;
  S.missing = false;
  $('conflict').hidden = true;
  $('empty').hidden = true;
  $('doc').hidden = false;
  $('toolbar').hidden = false;
  $('export').hidden = false;
  $('expand').hidden = !PANEL;
  editor.setReadOnly(false);
  editor.load(r.text);
  revealIn(rel);
  renderTree();
  showNoteName();
  rememberLast();
  updateWords();
  status('');
  $('scroller').scrollTop = 0;
  closeDrawer();
  if (!$('find').hidden) runFind(false);
  return true;
}

async function newNote(folder) {
  await flush();
  if (folder === undefined) folder = S.current ? dirName(S.current) : '';
  const r = await call('create', folder, 'Untitled', false, '');
  if (!r.ok) { toast(r.error); return; }
  S.fresh.add(r.path);
  await refreshTree();
  if (await openNote(r.path)) editor.focus(true);
}

async function newFolder(parent) {
  const r = await call('create', parent || '', 'New Folder', true, '');
  if (!r.ok) { toast(r.error); return; }
  if (parent) S.expanded.add(parent);
  await refreshTree();
  startRename(r.path);
}

async function trash(path) {
  const isCurrent = S.current === path || (S.current && S.current.startsWith(path + '/'));
  if (isCurrent) { await flush(); }
  const r = await call('trash', path);
  if (!r.ok) { toast(r.error); return; }
  toast(`Moved “${stem(baseName(path))}” to the Trash.`);
  if (isCurrent) {
    S.current = null;
    rememberLast();
  }
  await refreshTree();
  if (isCurrent) {
    const next = mostRecent();
    if (next) openNote(next); else showEmpty();
  }
}

$('new-note').addEventListener('click', () => newNote());
$('new-folder').addEventListener('click', () => newFolder(S.current ? dirName(S.current) : ''));
$('empty-new').addEventListener('click', () => newNote(''));

// Title field: renames the file.
$('title').addEventListener('keydown', (e) => {
  if (e.key === 'Enter') { e.preventDefault(); $('doc').focus(); }
  if (e.key === 'Escape') { $('title').value = stem(baseName(S.current || '')); $('doc').focus(); }
});
$('title').addEventListener('change', async () => {
  if (!S.current) return;
  const value = cleanName($('title').value);
  if (!value) { $('title').value = stem(baseName(S.current)); return; }
  if (value === stem(baseName(S.current))) return;
  S.fresh.delete(S.current);
  const done = await moveEntry(S.current, join(dirName(S.current), value + '.md'));
  if (!done) $('title').value = stem(baseName(S.current));
});

// ---------- saving ----------

let saveTimer = 0;
function scheduleSave() {
  if (!S.current || S.conflict) return;
  status('Edited');
  clearTimeout(saveTimer);
  saveTimer = setTimeout(save, 600);
}

async function save(force) {
  clearTimeout(saveTimer);
  if (!S.current || (S.conflict && !force)) return;
  if (S.saving) { S.again = true; return; }
  const rel = S.current;
  const md = editor.markdown();
  if (md === S.saved && !force) { status(S.missing ? '' : 'Saved'); return; }
  S.saving = true;
  status('Saving…');
  const r = await call('write', rel, md, S.mtime, !!force);
  S.saving = false;
  if (rel !== S.current) return;
  if (r.ok) {
    S.mtime = r.mtime;
    S.saved = md;
    S.missing = false;
    status('Saved');
    if (S.fresh.has(rel)) await nameFromFirstLine(rel);
  } else if (r.conflict) {
    showConflict();
  } else {
    status(r.error, true);
  }
  if (S.again) { S.again = false; save(); }
}

// Saves now (before switching notes, exporting, closing).
async function flush() {
  if (!S.current || S.conflict) return;
  while (S.saving) await new Promise((r) => setTimeout(r, 30));
  if (editor.markdown() !== S.saved) await save();
}

// A new note is named after its first line until it's renamed by hand.
async function nameFromFirstLine(rel) {
  const title = cleanName(NotesMarkdown.titleOf($('doc'))).slice(0, 60).trim();
  if (!title || title === stem(baseName(rel))) return;
  const r = await call('move', rel, join(dirName(rel), title + '.md'));
  if (!r.ok || S.current !== rel) return;
  S.fresh.delete(rel);
  S.fresh.add(r.path);
  S.current = r.path;
  showNoteName();
  rememberLast();
  // The watcher refreshes the list too, but not instantly.
  refreshTree();
}

document.addEventListener('visibilitychange', () => { if (document.hidden) flush(); });
window.addEventListener('beforeunload', () => {
  if (S.current && !S.conflict && editor.markdown() !== S.saved) {
    // No reply will come; the write still happens.
    chrome.send('write', [0, S.current, editor.markdown(), S.mtime, false]);
  }
});

// ---------- changes on disk ----------

handlers.changed = async () => {
  await refreshTree();
  if (!S.current || S.saving) return;
  const rel = S.current;
  const r = await call('read', rel);
  if (rel !== S.current) return;
  if (!r.ok) {
    if (r.error === 'missing' && !S.missing) {
      S.missing = true;
      status('Moved or deleted outside Groyp Surfer', true);
    }
    return;
  }
  S.missing = false;
  if (r.mtime === S.mtime || r.text === S.saved) { S.mtime = r.mtime; return; }
  if (editor.markdown() === S.saved) {
    // Not edited here: take the new version quietly.
    const top = $('scroller').scrollTop;
    S.mtime = r.mtime;
    S.saved = r.text;
    editor.load(r.text);
    $('scroller').scrollTop = top;
    updateWords();
    status('Updated from disk');
  } else {
    showConflict();
  }
};

function showConflict() {
  S.conflict = true;
  clearTimeout(saveTimer);
  $('conflict').hidden = false;
  status('');
}
$('conflict-reload').addEventListener('click', async () => {
  S.conflict = false;
  $('conflict').hidden = true;
  await openNote(S.current, {reload: true});
});
$('conflict-keep').addEventListener('click', async () => {
  S.conflict = false;
  $('conflict').hidden = true;
  await save(true);
});

// ---------- images & links ----------

const imageCache = new Map();
function loadImages(root) {
  for (const img of root.querySelectorAll('img[data-src]')) {
    if (img.getAttribute('src')) continue;
    const src = img.dataset.src;
    if (/^https:/i.test(src)) { img.src = src; continue; }
    if (/^[a-z][a-z0-9+.-]*:/i.test(src) || !S.current) continue;
    const rel = resolveRel(S.current, src);
    if (rel === null) continue;
    if (imageCache.has(rel)) { img.src = imageCache.get(rel); continue; }
    call('image', rel).then((r) => {
      if (!r.ok) { img.title = img.title || `Missing image: ${src}`; return; }
      imageCache.set(rel, r.url);
      img.src = r.url;
    });
  }
}

function readBase64(file) {
  return new Promise((resolve) => {
    const reader = new FileReader();
    reader.onload = () => resolve(String(reader.result).replace(/^data:[^,]*,/, ''));
    reader.onerror = () => resolve(null);
    reader.readAsDataURL(file);
  });
}

// Saves images into Attachments; returns paths relative to the open note.
async function saveImages(files) {
  if (!S.current) return [];
  const out = [];
  for (const file of files) {
    const data = await readBase64(file);
    if (!data) continue;
    const ext = (file.type.split('/')[1] || 'png').replace('jpeg', 'jpg').replace(/\+.*$/, '');
    const name = file.name && file.name !== 'image.png'
      ? file.name : `Pasted ${new Date().toISOString().slice(0, 19).replace(/[T:]/g, '-')}.${ext}`;
    const r = await call('saveImage', name, data);
    if (!r.ok) { toast(r.error); continue; }
    out.push(relativeTo(S.current, r.path));
  }
  return out;
}

let savedRange = null;
function rememberSelection() {
  const sel = getSelection();
  savedRange = sel.rangeCount && $('doc').contains(sel.anchorNode) ? sel.getRangeAt(0).cloneRange() : null;
}
function restoreSelection() {
  $('doc').focus();
  if (!savedRange) return;
  getSelection().removeAllRanges();
  getSelection().addRange(savedRange);
}

$('image-input').addEventListener('change', async () => {
  const files = [...$('image-input').files];
  $('image-input').value = '';
  if (!files.length) return;
  const rels = await saveImages(files);
  restoreSelection();
  if (rels.length) editor.insertImages(rels);
});

async function openLink(href) {
  if (!href || href.startsWith('#')) return;
  if (/^(https?:|mailto:)/i.test(href)) { call('openLink', href); return; }
  if (/^[a-z][a-z0-9+.-]*:/i.test(href) || !S.current) return;
  const rel = resolveRel(S.current, href);
  if (rel && isNote(rel)) openNote(rel);
}

function editLink() {
  rememberSelection();
  const sel = getSelection();
  if (!sel.rangeCount) return;
  const a = editor.inside('a');
  const rect = (a || sel.getRangeAt(0)).getBoundingClientRect();
  const pop = $('popover');
  $('link-url').value = a ? a.getAttribute('href') : '';
  $('link-remove').hidden = !a;
  pop.hidden = false;
  const w = pop.getBoundingClientRect().width;
  pop.style.left = `${Math.max(6, Math.min(rect.left, innerWidth - w - 6))}px`;
  pop.style.top = `${Math.min(rect.bottom + 6, innerHeight - 50)}px`;
  $('link-url').focus();
  $('link-url').select();
}
function applyLink() {
  const url = $('link-url').value.trim();
  $('popover').hidden = true;
  restoreSelection();
  if (!url) return;
  const href = NotesMarkdown.safeHref(url) === null ? null :
    (/^[\w.-]+\.[a-z]{2,}(\/|$)/i.test(url) && !isNote(url) ? 'https://' + url : url);
  if (!href) { toast('Only web, mail and note links.'); return; }
  const sel = getSelection();
  const a = editor.inside('a');
  if (a) { a.setAttribute('href', href); editor.changed(); return; }
  if (sel.isCollapsed) {
    document.execCommand('insertHTML', false,
      `<a href="${NotesMarkdown.escapeHtml(href)}">${NotesMarkdown.escapeHtml(url)}</a>\u200b`);
    editor.changed();
  } else {
    editor.setLink(href);
  }
}
$('link-ok').addEventListener('click', applyLink);
$('link-url').addEventListener('keydown', (e) => {
  if (e.key === 'Enter') { e.preventDefault(); applyLink(); }
  if (e.key === 'Escape') { e.preventDefault(); $('popover').hidden = true; restoreSelection(); }
});
$('link-remove').addEventListener('click', () => {
  $('popover').hidden = true;
  restoreSelection();
  const a = editor.inside('a');
  if (a) { a.replaceWith(...a.childNodes); editor.changed(); }
});

// Right-click in a table: add a row or column.
$('doc').addEventListener('contextmenu', (e) => {
  if (!e.target.closest('td, th')) return;
  e.preventDefault();
  showMenu([
    {label: 'Add Row', icon: 'rows-plus', run: () => editor.tableAdd('row')},
    {label: 'Add Column', icon: 'columns-plus', run: () => editor.tableAdd('column')},
  ], e.clientX, e.clientY);
});

// ---------- export ----------

async function exportAs(kind) {
  if (!S.current) return;
  await flush();
  if (S.conflict) { toast('Settle the conflict first.'); return; }
  const name = stem(baseName(S.current));
  let r;
  if (kind === 'pdf') {
    status('Exporting…');
    r = await call('exportPdf', S.current, name + '.pdf');
    status('');
  } else if (kind === 'md') {
    r = await call('saveAs', name + '.md', editor.markdown());
  } else {
    r = await call('saveAs', name + '.html', await standaloneHtml(name));
  }
  if (r.canceled) return;
  if (!r.ok) { toast(r.error); return; }
  toast(`Exported ${r.file.split('/').pop()}`, 'Show in Finder', () => call('revealExport'));
}

// The note as one HTML file: print styles inline, images as data: URLs.
async function standaloneHtml(title) {
  const css = await (await fetch('print.css')).text();
  const box = document.createElement('div');
  box.innerHTML = NotesMarkdown.toHtml(editor.markdown());
  for (const raw of box.querySelectorAll('.raw')) raw.remove();
  for (const img of box.querySelectorAll('img[data-src]')) {
    const src = img.dataset.src;
    img.removeAttribute('data-src');
    if (/^https:/i.test(src)) { img.src = src; continue; }
    const rel = resolveRel(S.current, src);
    const r = rel !== null ? (imageCache.has(rel) ? {ok: true, url: imageCache.get(rel)} : await call('image', rel)) : null;
    if (r && r.ok) img.src = r.url; else img.remove();
  }
  const esc = NotesMarkdown.escapeHtml;
  return `<!doctype html>\n<html lang="en">\n<head>\n<meta charset="utf-8">\n` +
    `<meta name="viewport" content="width=device-width, initial-scale=1">\n` +
    `<title>${esc(title)}</title>\n<style>\n${css}\n</style>\n</head>\n<body>\n` +
    `<article class="note">\n${box.innerHTML}\n</article>\n</body>\n</html>\n`;
}

$('export').addEventListener('click', (e) => menuAt(e.currentTarget, [
  {label: 'Export as PDF…', icon: 'file-down', run: () => exportAs('pdf')},
  {label: 'Export as HTML…', icon: 'code', run: () => exportAs('html')},
  {label: 'Export Markdown…', icon: 'file-text', run: () => exportAs('md')},
  '-',
  {label: 'Show in Finder', icon: 'folder', run: () => call('reveal', S.current)},
  {label: 'Move to Trash', icon: 'trash-2', danger: true, run: () => trash(S.current)},
]));

// ---------- panel ----------

function closeDrawer() { document.body.classList.remove('drawer'); }
$('toggle-list').addEventListener('click', () => document.body.classList.toggle('drawer'));
$('drawer-scrim').addEventListener('click', closeDrawer);
$('expand').addEventListener('click', async () => {
  await flush();
  if (S.current) call('expand', S.current);
});
$('close').addEventListener('click', async () => {
  await flush();
  chrome.send('close', [0]);
});

// ---------- find ----------

const find = {ranges: [], index: 0};
function openFind() {
  $('find').hidden = false;
  const sel = getSelection().toString();
  if (sel && sel.length < 80 && !sel.includes('\n')) $('find-input').value = sel;
  $('find-input').focus();
  $('find-input').select();
  runFind(true);
}
function closeFind() {
  $('find').hidden = true;
  CSS.highlights.delete('find');
  CSS.highlights.delete('find-current');
  find.ranges = [];
  $('doc').focus();
}
function runFind(scroll) {
  const q = $('find-input').value.toLowerCase();
  find.ranges = [];
  if (q) {
    const walker = document.createTreeWalker($('doc'), NodeFilter.SHOW_TEXT);
    let node;
    while ((node = walker.nextNode())) {
      const text = node.textContent.toLowerCase();
      let i = text.indexOf(q);
      while (i >= 0) {
        const r = new Range();
        r.setStart(node, i);
        r.setEnd(node, i + q.length);
        find.ranges.push(r);
        i = text.indexOf(q, i + q.length);
      }
    }
  }
  find.index = Math.min(find.index, Math.max(0, find.ranges.length - 1));
  paintFind(scroll);
}
function paintFind(scroll) {
  CSS.highlights.set('find', new Highlight(...find.ranges));
  const cur = find.ranges[find.index];
  if (cur) CSS.highlights.set('find-current', new Highlight(cur)); else CSS.highlights.delete('find-current');
  $('find-count').textContent = $('find-input').value
    ? (find.ranges.length ? `${find.index + 1} of ${find.ranges.length}` : 'None') : '';
  if (scroll && cur) {
    const rect = cur.getBoundingClientRect();
    const box = $('scroller').getBoundingClientRect();
    if (rect.top < box.top + 20 || rect.bottom > box.bottom - 20) {
      $('scroller').scrollTop += rect.top - box.top - box.height / 3;
    }
  }
}
function stepFind(d) {
  if (!find.ranges.length) return;
  find.index = (find.index + d + find.ranges.length) % find.ranges.length;
  paintFind(true);
}
$('find-input').addEventListener('input', () => { find.index = 0; runFind(true); });
$('find-input').addEventListener('keydown', (e) => {
  if (e.key === 'Enter') { e.preventDefault(); stepFind(e.shiftKey ? -1 : 1); }
  if (e.key === 'Escape') { e.preventDefault(); closeFind(); }
});
$('find-next').addEventListener('click', () => stepFind(1));
$('find-prev').addEventListener('click', () => stepFind(-1));
$('find-close').addEventListener('click', closeFind);

// ---------- keys ----------

document.addEventListener('keydown', (e) => {
  const mod = e.metaKey || e.ctrlKey;
  const key = e.key.toLowerCase();
  if (mod && key === 'f' && !e.shiftKey && S.current) { e.preventDefault(); openFind(); return; }
  if (mod && key === 'g' && !$('find').hidden) { e.preventDefault(); stepFind(e.shiftKey ? -1 : 1); return; }
  if (mod && key === 's') { e.preventDefault(); flush().then(() => status(S.conflict ? '' : 'Saved')); return; }
  if (mod && e.altKey && key === 'n') { e.preventDefault(); newNote(); return; }
  if (e.key === 'Escape') {
    if (!$('menu').hidden) { hideMenu(); return; }
    if (document.body.classList.contains('drawer')) { closeDrawer(); return; }
  }
}, true);

// ---------- start ----------

(async () => {
  showEmpty();
  const r = await call('ready');
  if (!r || !r.ok) {
    status(r ? r.error : 'Notes folder unavailable', true);
    return;
  }
  S.root = r.root;
  S.entries = r.entries;
  $('root-path').textContent = r.root.replace(/^\/Users\/[^/]+/, '~');
  renderTree();
  const has = (p) => p && S.entries.some((e) => !e.dir && e.path === p);
  let want = '';
  try { want = decodeURIComponent(location.hash.slice(1)); } catch (e) { /* ignore */ }
  const pick = has(want) ? want : has(r.last) ? r.last : mostRecent();
  if (pick) await openNote(pick);
})();

window.addEventListener('hashchange', () => {
  let want = '';
  try { want = decodeURIComponent(location.hash.slice(1)); } catch (e) { return; }
  if (want && want !== S.current) openNote(want);
});
