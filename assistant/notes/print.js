// Parallax Notes: the hidden page Export as PDF prints. Lays out the saved
// note (?job=N#<path>) with print.css, waits for its images, then tells the
// browser it's ready to print.
'use strict';

let nextId = 1;
const pending = new Map();
function call(name, ...args) {
  return new Promise((resolve) => {
    const id = nextId++;
    pending.set(id, resolve);
    chrome.send(name, [id, ...args]);
  });
}
window.pxNotes = {
  reply(id, value) {
    const resolve = pending.get(id);
    if (resolve) { pending.delete(id); resolve(value); }
  },
  event() {},
};

function resolveRel(from, href) {
  let path = href.split('#')[0].split('?')[0];
  try { path = decodeURI(path); } catch (e) { /* keep */ }
  const parts = from.includes('/') ? from.slice(0, from.lastIndexOf('/')).split('/') : [];
  for (const p of path.split('/')) {
    if (!p || p === '.') continue;
    if (p === '..') { if (!parts.length) return null; parts.pop(); continue; }
    parts.push(p);
  }
  return parts.join('/');
}

(async () => {
  const job = Number(new URLSearchParams(location.search).get('job'));
  let rel = '';
  try { rel = decodeURIComponent(location.hash.slice(1)); } catch (e) { /* none */ }
  await call('ready');
  const r = await call('read', rel);
  const note = document.getElementById('note');
  note.innerHTML = r.ok ? NotesMarkdown.toHtml(r.text) : '';
  document.title = rel.split('/').pop().replace(/\.(md|markdown)$/i, '');
  // Front matter and raw HTML are source, not content.
  for (const raw of note.querySelectorAll('.raw')) raw.remove();
  for (const li of note.querySelectorAll('li.task')) {
    const box = document.createElement('span');
    box.className = 'box';
    li.prepend(box);
  }
  const loads = [];
  for (const img of note.querySelectorAll('img[data-src]')) {
    const src = img.dataset.src;
    if (/^https:/i.test(src)) {
      img.src = src;
    } else {
      const path = resolveRel(rel, src);
      const res = path === null ? null : await call('image', path);
      if (res && res.ok) img.src = res.url; else { img.remove(); continue; }
    }
    loads.push(img.decode().catch(() => img.remove()));
  }
  await Promise.all(loads);
  await document.fonts.ready;
  chrome.send('printReady', [job]);
})();
