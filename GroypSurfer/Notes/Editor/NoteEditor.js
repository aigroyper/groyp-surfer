// The Notes editor: one continuous rich-text document, written to and read from plain Markdown
// (NoteMarkdown.js does the reading). No blocks: you write as in any document, with a formatting
// toolbar and Markdown shortcuts as you type. Talks to Groyp Surfer through webkit.messageHandlers.notes
// and the `notes` object below. Menus and link boxes are drawn in the page, never as system pop-ups.
(function () {
  'use strict';
  const M = window.NoteMarkdown;
  const LIST = M.LIST;

  // Lucide icons (ISC, lucide-static 1.73.0), the same set the rest of Groyp Surfer uses.
  const ICON_PATHS = {
   "bold": "<path d=\"M6 12h9a4 4 0 010 8H7a1 1 0 01-1-1V5a1 1 0 011-1h7a4 4 0 010 8\" />",
   "italic": "<line x1=\"19\" x2=\"10\" y1=\"4\" y2=\"4\" /> <line x1=\"14\" x2=\"5\" y1=\"20\" y2=\"20\" /> <line x1=\"15\" x2=\"9\" y1=\"4\" y2=\"20\" />",
   "strikethrough": "<path d=\"M16 4H9a3 3 0 0 0-2.83 4\" /> <path d=\"M14 12a4 4 0 0 1 0 8H6\" /> <line x1=\"4\" x2=\"20\" y1=\"12\" y2=\"12\" />",
   "code": "<path d=\"m16 18 6-6-6-6\" /> <path d=\"m8 6-6 6 6 6\" />",
   "link": "<path d=\"M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71\" /> <path d=\"M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71\" />",
   "list": "<path d=\"M3 5h.01\" /> <path d=\"M3 12h.01\" /> <path d=\"M3 19h.01\" /> <path d=\"M8 5h13\" /> <path d=\"M8 12h13\" /> <path d=\"M8 19h13\" />",
   "list-ordered": "<path d=\"M11 5h10\" /> <path d=\"M11 12h10\" /> <path d=\"M11 19h10\" /> <path d=\"M4 4h1v5\" /> <path d=\"M4 9h2\" /> <path d=\"M6.5 20H3.4c0-1 2.6-1.925 2.6-3.5a1.5 1.5 0 0 0-2.6-1.02\" />",
   "list-todo": "<path d=\"M13 5h8\" /> <path d=\"M13 12h8\" /> <path d=\"M13 19h8\" /> <path d=\"m3 17 2 2 4-4\" /> <rect x=\"3\" y=\"4\" width=\"6\" height=\"6\" rx=\"1\" />",
   "text-quote": "<path d=\"M17 5H3\" /> <path d=\"M21 12H8\" /> <path d=\"M21 19H8\" /> <path d=\"M3 12v7\" />",
   "square-code": "<path d=\"m10 9-3 3 3 3\" /> <path d=\"m14 15 3-3-3-3\" /> <rect x=\"3\" y=\"3\" width=\"18\" height=\"18\" rx=\"2\" />",
   "table": "<path d=\"M12 3v18\" /> <rect width=\"18\" height=\"18\" x=\"3\" y=\"3\" rx=\"2\" /> <path d=\"M3 9h18\" /> <path d=\"M3 15h18\" />",
   "minus": "<path d=\"M5 12h14\" />",
   "image": "<rect width=\"18\" height=\"18\" x=\"3\" y=\"3\" rx=\"2\" ry=\"2\" /> <circle cx=\"9\" cy=\"9\" r=\"2\" /> <path d=\"m21 15-3.086-3.086a2 2 0 0 0-2.828 0L6 21\" />",
   "rows-3": "<rect width=\"18\" height=\"18\" x=\"3\" y=\"3\" rx=\"2\" /> <path d=\"M21 9H3\" /> <path d=\"M21 15H3\" />",
   "columns-3": "<rect width=\"18\" height=\"18\" x=\"3\" y=\"3\" rx=\"2\" /> <path d=\"M9 3v18\" /> <path d=\"M15 3v18\" />",
   "x": "<path d=\"M18 6 6 18\" /> <path d=\"m6 6 12 12\" />",
   "search": "<path d=\"m21 21-4.34-4.34\" /> <circle cx=\"11\" cy=\"11\" r=\"8\" />",
   "replace": "<path d=\"M14 4a1 1 0 0 1 1-1\" /> <path d=\"M15 10a1 1 0 0 1-1-1\" /> <path d=\"M21 4a1 1 0 0 0-1-1\" /> <path d=\"M21 9a1 1 0 0 1-1 1\" /> <path d=\"m3 7 3 3 3-3\" /> <path d=\"M6 10V5a2 2 0 0 1 2-2h2\" /> <rect x=\"3\" y=\"14\" width=\"7\" height=\"7\" rx=\"1\" />",
   "replace-all": "<path d=\"M14 14a1 1 0 0 1 1 1v5a1 1 0 0 1-1 1\" /> <path d=\"M14 4a1 1 0 0 1 1-1\" /> <path d=\"M15 10a1 1 0 0 1-1-1\" /> <path d=\"M19 14a1 1 0 0 1 1 1v5a1 1 0 0 1-1 1\" /> <path d=\"M21 4a1 1 0 0 0-1-1\" /> <path d=\"M21 9a1 1 0 0 1-1 1\" /> <path d=\"m3 7 3 3 3-3\" /> <path d=\"M6 10V5a2 2 0 0 1 2-2h2\" /> <rect x=\"3\" y=\"14\" width=\"7\" height=\"7\" rx=\"1\" />",
   "case-sensitive": "<path d=\"m2 16 4.039-9.69a.5.5 0 0 1 .923 0L11 16\" /> <path d=\"M22 9v7\" /> <path d=\"M3.304 13h6.392\" /> <circle cx=\"18.5\" cy=\"12.5\" r=\"3.5\" />",
   "chevron-up": "<path d=\"m18 15-6-6-6 6\" />",
   "whole-word": "<circle cx=\"7\" cy=\"12\" r=\"3\" /> <path d=\"M10 9v6\" /> <circle cx=\"17\" cy=\"12\" r=\"3\" /> <path d=\"M14 7v8\" /> <path d=\"M22 17v1c0 .5-.5 1-1 1H3c-.5 0-1-.5-1-1v-1\" />",
   "download": "<path d=\"M12 15V3\" /> <path d=\"M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4\" /> <path d=\"m7 10 5 5 5-5\" />",
   "chevron-down": "<path d=\"m6 9 6 6 6-6\" />"
  };

  const icon = (name) => '<svg viewBox="0 0 24 24">' + (ICON_PATHS[name] || '') + '</svg>';

  const $doc = document.getElementById('doc');
  const $title = document.getElementById('title');
  const $tail = document.getElementById('tail');
  const $bar = document.getElementById('toolbar');

  let docId = null;
  let base = '';
  let lastSent = null;
  let saveTimer = null;
  let titleEditable = false;
  let titleTimer = null;
  let lastTitle = '';
  let savedRange = null;
  // Each top-level element read from the file remembers its Markdown, the blank lines before it,
  // and how it looked. If it still looks the same when saving, its Markdown is written back as it was.
  let original = new WeakMap();

  const post = (msg) => {
    try { window.webkit.messageHandlers.notes.postMessage(Object.assign({ docId }, msg)); } catch (e) { /* not in Groyp Surfer */ }
  };
  const escapeHTML = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
  const cmd = (name, value) => {
    const done = document.execCommand(name, false, value === undefined ? null : value);
    if (/List|formatBlock|indent|outdent|insertHTML/.test(name) && typeof normalize === 'function') normalize();
    return done;
  };

  function resolve(src) {
    if (!src) return '';
    if (/^(https?|data):/i.test(src)) return src;
    if (/^file:\/\//i.test(src)) return 'groyp-notes://file' + src.replace(/^file:\/\//i, '');
    if (/^[a-z][a-z0-9+.-]*:/i.test(src)) return '';
    try { return new URL(src, base || 'groyp-notes://file/').href; } catch (e) { return ''; }
  }

  // Inline images keep their Markdown address in data-src and show through the notes scheme.
  function fixMedia(root) {
    root.querySelectorAll('img').forEach((img) => {
      if (!img.hasAttribute('data-src')) img.setAttribute('data-src', img.getAttribute('src') || '');
      img.src = resolve(img.getAttribute('data-src'));
      img.draggable = false;
    });
  }

  // ------------------------------------------------------------------------------------------------
  // Markdown -> document

  const family = (b) => (b.type === 'number' ? 'ol' : 'ul');

  function joinSrc(list) {
    return list.map((b, i) => (i ? '\n'.repeat(b.gap + 1) : '') + b.src).join('');
  }

  function el(tag, html, cls) {
    const e = document.createElement(tag);
    if (html !== undefined) e.innerHTML = html;
    if (cls) e.className = cls;
    return e;
  }

  function buildList(items) {
    let root = null;
    const stack = [];
    for (const it of items) {
      const tag = family(it);
      const lvl = Math.min(it.indent || 0, stack.length);
      while (stack.length > lvl + 1) stack.pop();
      if (stack.length === lvl + 1 && stack[lvl].tag !== tag) {
        const sibling = el(tag);
        stack[lvl].list.after(sibling);
        stack[lvl] = { list: sibling, tag, li: null };
      }
      if (stack.length === lvl) {
        const list = el(tag);
        if (lvl === 0) root = list; else stack[lvl - 1].li.appendChild(list);
        stack.push({ list, tag, li: null });
      }
      const frame = stack[lvl];
      if (tag === 'ol' && !frame.list.children.length && it.start && it.start !== 1) frame.list.setAttribute('start', it.start);
      const li = el('li', it.html || '');
      if (it.type === 'todo') { li.className = 'task'; li.dataset.checked = it.checked ? 'true' : 'false'; }
      frame.list.appendChild(li);
      frame.li = li;
    }
    return root;
  }

  function blockToElement(b) {
    switch (b.type) {
      case 'p': return el('p', b.html);
      case 'h1': case 'h2': case 'h3': case 'h4': case 'h5': case 'h6': return el(b.type, b.html);
      case 'quote': { const q = el('blockquote'); q.appendChild(el('p', b.html)); return q; }
      case 'code': {
        const pre = el('pre');
        pre.dataset.lang = b.lang || '';
        const code = el('code');
        code.textContent = b.html;
        pre.appendChild(code);
        return pre;
      }
      case 'raw': { const pre = el('pre', undefined, 'raw'); pre.textContent = b.html; return pre; }
      case 'divider': return el('hr');
      case 'image': {
        const p = el('p', undefined, 'img');
        const img = el('img');
        img.setAttribute('data-src', b.url || '');
        img.alt = b.alt || '';
        if (b.title) img.title = b.title;
        p.appendChild(img);
        return p;
      }
      case 'table': {
        const table = el('table');
        const thead = el('thead'), tbody = el('tbody');
        b.rows.forEach((row, r) => {
          const tr = el('tr');
          row.forEach((cell, c) => {
            const td = el(r === 0 ? 'th' : 'td', cell || '');
            if (b.aligns && b.aligns[c]) td.style.textAlign = b.aligns[c];
            tr.appendChild(td);
          });
          (r === 0 ? thead : tbody).appendChild(tr);
        });
        table.appendChild(thead);
        table.appendChild(tbody);
        return table;
      }
      default: return el('p', b.html || '');
    }
  }

  // Top-level pieces: each list run becomes one list element so it can be written back whole.
  function pieces(blocks) {
    const out = [];
    for (let i = 0; i < blocks.length;) {
      const b = blocks[i];
      if (LIST.has(b.type)) {
        let j = i + 1;
        while (j < blocks.length && LIST.has(blocks[j].type) && (blocks[j].indent > 0 || family(blocks[j]) === family(b))) j++;
        const run = blocks.slice(i, j);
        out.push({ node: buildList(run), src: joinSrc(run), gap: b.gap });
        i = j;
      } else {
        out.push({ node: blockToElement(b), src: b.src, gap: b.gap });
        i++;
      }
    }
    return out;
  }

  function render(md) {
    original = new WeakMap();
    $doc.textContent = '';
    for (const piece of pieces(M.parse(md || ''))) {
      fixMedia(piece.node);
      $doc.appendChild(piece.node);
      original.set(piece.node, { src: piece.src, gap: piece.gap, html: piece.node.outerHTML });
    }
    ensureParagraph();
  }

  function ensureParagraph() {
    if (!$doc.firstElementChild) $doc.appendChild(el('p', '<br>'));
    updateEmpty();
  }

  // WebKit's list and block commands can leave a list or table inside a paragraph. Lift them out,
  // keeping the caret where it was.
  const BLOCKS = /^(UL|OL|TABLE|PRE|BLOCKQUOTE|HR|H[1-6]|P|DIV)$/;
  function normalize() {
    const sel = selection();
    const keep = sel.rangeCount ? [sel.anchorNode, sel.anchorOffset, sel.focusNode, sel.focusOffset] : null;
    let moved = false;
    $doc.querySelectorAll('p, h1, h2, h3, h4, h5, h6').forEach((p) => {
      if (!Array.from(p.children).some((c) => BLOCKS.test(c.tagName))) return;
      const out = [];
      let run = null;
      for (const c of Array.from(p.childNodes)) {
        if (c.nodeType === 1 && BLOCKS.test(c.tagName)) { run = null; out.push(c); continue; }
        if (!run) { run = el(p.tagName.toLowerCase()); out.push(run); }
        run.appendChild(c);
      }
      const kept = out.filter((n) => !(n.parentNode === null && n.tagName === p.tagName && !n.textContent.trim() && !n.querySelector('img')));
      p.replaceWith(...kept);
      moved = true;
    });
    if (moved && keep && keep[0] && $doc.contains(keep[0])) {
      try { sel.setBaseAndExtent(keep[0], keep[1], keep[2], keep[3]); } catch (e) { /* the node went away */ }
    }
  }

  function updateEmpty() {
    const only = $doc.children.length === 1 && $doc.firstElementChild.tagName === 'P' && !$doc.textContent.trim() && !$doc.querySelector('img');
    $doc.classList.toggle('empty', only);
  }

  // ------------------------------------------------------------------------------------------------
  // Document -> Markdown

  const inline = (node) => M.htmlToInline(node).replace(/​/g, '');

  function listMD(list, depth) {
    const lines = [];
    const ordered = list.tagName === 'OL';
    let n = parseInt(list.getAttribute('start') || '1', 10) || 1;
    const pad = '    '.repeat(depth);
    for (const child of list.children) {
      if (child.tagName === 'UL' || child.tagName === 'OL') { lines.push(listMD(child, depth + 1)); continue; }
      if (child.tagName !== 'LI') { const t = inline(child).trim(); if (t) lines.push(pad + '- ' + t); continue; }
      const clone = child.cloneNode(true);
      const nested = [];
      Array.from(clone.children).forEach((c) => { if (c.tagName === 'UL' || c.tagName === 'OL') { c.remove(); } });
      Array.from(child.children).forEach((c) => { if (c.tagName === 'UL' || c.tagName === 'OL') nested.push(c); });
      const marker = ordered ? (n++) + '.' : '-';
      const box = child.classList.contains('task') ? (child.dataset.checked === 'true' ? '[x] ' : '[ ] ') : '';
      const text = inline(clone).replace(/^\n+/, '');
      const parts = text.split('\n');
      const cont = pad + ' '.repeat(marker.length + 1);
      lines.push(pad + marker + ' ' + box + M.lineStartEscape(parts[0]).replace(/^\s+/, '') + parts.slice(1).map((l) => '\n' + cont + l).join(''));
      for (const sub of nested) lines.push(listMD(sub, depth + 1));
    }
    return lines.join('\n');
  }

  function tableMD(table) {
    const rows = Array.from(table.querySelectorAll('tr')).map((tr) => Array.from(tr.children).map((c) => inline(c).replace(/\n/g, ' ').replace(/\|/g, '\\|').trim()));
    if (!rows.length) return null;
    const width = Math.max(...rows.map((r) => r.length));
    const firstCells = Array.from(table.querySelectorAll('tr')[0].children);
    const aligns = Array.from({ length: width }, (_, k) => (firstCells[k] && firstCells[k].style.textAlign) || '');
    const line = (r) => '| ' + Array.from({ length: width }, (_, k) => r[k] || '').join(' | ') + ' |';
    const sep = '| ' + aligns.map((a) => a === 'center' ? ':---:' : a === 'right' ? '---:' : a === 'left' ? ':---' : '---').join(' | ') + ' |';
    return [line(rows[0]), sep, ...rows.slice(1).map(line)].join('\n');
  }

  function codeMD(pre) {
    const body = (pre.innerText || '').replace(/ /g, ' ').replace(/\n$/, '');
    let fence = '```';
    while (body.includes(fence)) fence += '`';
    return fence + (pre.dataset.lang || '') + '\n' + body + (body ? '\n' : '') + fence;
  }

  function imageOnly(node) {
    const kids = Array.from(node.childNodes).filter((c) => !(c.nodeType === 3 && !c.nodeValue.trim()) && c.nodeName !== 'BR');
    return kids.length === 1 && kids[0].nodeName === 'IMG' ? kids[0] : null;
  }

  function nodeMD(node) {
    if (node.nodeType === 3) { const t = node.nodeValue.trim(); return t ? M.lineStartEscape(M.escapeText(t)) : null; }
    if (node.nodeType !== 1) return null;
    switch (node.tagName) {
      case 'H1': case 'H2': case 'H3': case 'H4': case 'H5': case 'H6': {
        const t = inline(node).replace(/\n/g, ' ').trim();
        return t ? '#'.repeat(+node.tagName[1]) + ' ' + t : null;
      }
      case 'UL': case 'OL': return node.children.length ? listMD(node, 0) : null;
      case 'BLOCKQUOTE': {
        // Inline content directly in the quote is one paragraph; block children are their own.
        const parts = [];
        let run = null;
        for (const c of Array.from(node.childNodes)) {
          if (c.nodeType === 1 && BLOCKS.test(c.tagName)) { run = null; parts.push(c); continue; }
          if (!run) { run = el('p'); parts.push(run); }
          run.appendChild(c.cloneNode(true));
        }
        const inner = parts.map(nodeMD).filter((x) => x !== null).join('\n\n');
        return inner ? inner.split('\n').map((l) => (l ? '> ' + l : '>')).join('\n') : null;
      }
      case 'PRE': return node.classList.contains('raw') ? node.textContent : codeMD(node);
      case 'HR': return '---';
      case 'TABLE': return tableMD(node);
      case 'IMG': return nodeMD(el('p', node.outerHTML));
      default: {
        const img = imageOnly(node);
        if (img) {
          const src = img.getAttribute('data-src') || img.getAttribute('src') || '';
          const target = /[\s()]/.test(src) ? '<' + src + '>' : src;
          return '![' + (img.alt || '').replace(/[\[\]]/g, '\\$&') + '](' + target + (img.title ? ' "' + img.title + '"' : '') + ')';
        }
        const t = inline(node);
        return t.trim() ? M.lineStartEscape(t) : null;
      }
    }
  }

  function markdown() {
    const parts = [];
    let prevTag = null;
    for (const node of $doc.childNodes) {
      const o = node.nodeType === 1 ? original.get(node) : null;
      let md, gap;
      if (o && o.html === node.outerHTML) { md = o.src; gap = o.gap; }
      else { md = nodeMD(node); gap = o ? Math.max(o.gap, 1) : 1; }
      if (md === null || md === undefined) continue;
      const tag = node.nodeType === 1 ? node.tagName : '#text';
      if (gap === 0 && tag === 'P' && prevTag === 'P') gap = 1;
      parts.push((parts.length ? '\n' + '\n'.repeat(gap) : '') + md);
      prevTag = tag;
    }
    const out = parts.join('');
    return out ? out + '\n' : '';
  }

  function changed() {
    updateEmpty();
    scheduleStats();
    if (findOpen()) scheduleFind();
    clearTimeout(saveTimer);
    saveTimer = setTimeout(flush, 300);
  }

  function flush() {
    clearTimeout(saveTimer);
    saveTimer = null;
    if (docId === null || docId < 0) return lastSent;
    const md = markdown();
    if (md !== lastSent) { lastSent = md; post({ type: 'changed', markdown: md }); }
    return md;
  }

  // ------------------------------------------------------------------------------------------------
  // Where the caret is

  const selection = () => getSelection();
  const range = () => (selection().rangeCount ? selection().getRangeAt(0) : null);
  const inDoc = () => { const r = range(); return !!r && $doc.contains(r.commonAncestorContainer); };
  const elementOf = (n) => (n && n.nodeType === 1 ? n : n && n.parentElement);
  const closest = (sel) => { const r = range(); const e = r && elementOf(r.startContainer); return e && $doc.contains(e) ? e.closest(sel) : null; };

  function blockOf(node) {
    let e = elementOf(node);
    while (e && e.parentElement !== $doc) {
      if (e === $doc || !e.parentElement) return null;
      if (/^(LI|TD|TH|P|H[1-6]|PRE)$/.test(e.tagName)) return e;
      e = e.parentElement;
    }
    return e;
  }

  // Text between the start of the caret's block and the caret.
  function textBefore() {
    const r = range();
    if (!r) return '';
    const b = blockOf(r.startContainer);
    if (!b) return '';
    const pre = document.createRange();
    pre.setStart(b, 0);
    pre.setEnd(r.startContainer, r.startOffset);
    const frag = pre.cloneContents();
    frag.querySelectorAll && frag.querySelectorAll('ul,ol').forEach((x) => x.remove());
    return frag.textContent.replace(/ /g, ' ').replace(/​/g, '');
  }

  function atBlockStart() { return range() && range().collapsed && textBefore() === ''; }

  function selectBefore(n) {
    const sel = selection();
    for (let i = 0; i < n; i++) sel.modify('extend', 'backward', 'character');
  }

  function currentStyle() {
    const b = closest('h1,h2,h3,h4,h5,h6,pre,blockquote,li');
    if (!b) return 'p';
    if (b.tagName === 'LI') return b.classList.contains('task') ? 'todo' : b.parentElement.tagName === 'OL' ? 'ol' : 'ul';
    return b.tagName.toLowerCase();
  }

  // ------------------------------------------------------------------------------------------------
  // Formatting

  function setBlock(tag) {
    $doc.focus();
    const cur = currentStyle();
    if (tag === 'pre') {
      if (cur === 'pre') { cmd('formatBlock', 'p'); return; }
      cmd('formatBlock', 'pre');
      const pre = closest('pre');
      if (pre && pre.dataset.lang === undefined) pre.dataset.lang = '';
      return;
    }
    if (tag === 'blockquote') { cmd('formatBlock', cur === 'blockquote' ? 'p' : 'blockquote'); return; }
    if (/^(ul|ol)$/.test(cur)) cmd(cur === 'ul' ? 'insertUnorderedList' : 'insertOrderedList');
    if (cur === 'todo') { cmd('insertUnorderedList'); }
    cmd('formatBlock', cur === tag ? 'p' : tag);
  }

  function toggleList(kind) {
    $doc.focus();
    const cur = currentStyle();
    if (kind === 'todo') {
      if (cur === 'todo') { const li = closest('li'); li.classList.remove('task'); delete li.dataset.checked; changed(); return; }
      if (cur !== 'ul') cmd('insertUnorderedList');
      const li = closest('li');
      if (li) { li.classList.add('task'); li.dataset.checked = 'false'; }
      changed();
      return;
    }
    if (cur === 'todo' && kind === 'ul') { const li = closest('li'); li.classList.remove('task'); delete li.dataset.checked; changed(); return; }
    if (/^h[1-6]$|^blockquote$|^pre$/.test(cur)) cmd('formatBlock', 'p');
    cmd(kind === 'ul' ? 'insertUnorderedList' : 'insertOrderedList');
  }

  function toggleCode() {
    const r = range();
    if (!r) return;
    const inCode = closest('code');
    if (inCode && !closest('pre')) {
      const text = document.createTextNode(inCode.textContent);
      inCode.replaceWith(text);
      const nr = document.createRange(); nr.selectNodeContents(text);
      selection().removeAllRanges(); selection().addRange(nr);
      changed();
      return;
    }
    if (r.collapsed) return;
    cmd('insertHTML', '<code>' + escapeHTML(r.toString()) + '</code>​');
  }

  function insertBlockHTML(html) {
    $doc.focus();
    cmd('insertHTML', html);
    changed();
  }

  function insertTable() {
    const head = '<tr><th><br></th><th><br></th><th><br></th></tr>';
    const row = '<tr><td><br></td><td><br></td><td><br></td></tr>';
    insertBlockHTML('<table><thead>' + head + '</thead><tbody>' + row + row + '</tbody></table><p><br></p>');
  }

  function tableAt() { return closest('table'); }
  function cellAt() { return closest('td,th'); }

  function tableAction(act) {
    const table = tableAt(), cell = cellAt();
    if (!table || !cell) return;
    const tr = cell.parentElement;
    const col = Array.from(tr.children).indexOf(cell);
    const width = tr.children.length;
    if (act === 'row') {
      const nr = el('tr');
      for (let k = 0; k < width; k++) nr.appendChild(el('td', '<br>'));
      const body = table.tBodies[0] || table.appendChild(el('tbody'));
      if (tr.parentElement.tagName === 'THEAD') body.prepend(nr); else tr.after(nr);
      placeIn(nr.children[col]);
    } else if (act === 'col') {
      table.querySelectorAll('tr').forEach((row) => {
        const ref = row.children[col];
        const c = el(row.parentElement.tagName === 'THEAD' ? 'th' : 'td', '<br>');
        if (ref) ref.after(c); else row.appendChild(c);
      });
      placeIn(tr.children[col + 1]);
    } else if (act === 'delrow') {
      if (tr.parentElement.tagName === 'THEAD') return;
      const next = tr.nextElementSibling || tr.previousElementSibling || table.querySelector('thead tr');
      tr.remove();
      if (next) placeIn(next.children[Math.min(col, next.children.length - 1)]);
    } else if (act === 'delcol') {
      if (width <= 1) return;
      table.querySelectorAll('tr').forEach((row) => { if (row.children[col]) row.children[col].remove(); });
      placeIn(tr.children[Math.min(col, tr.children.length - 1)]);
    } else if (act === 'deltable') {
      const p = el('p', '<br>');
      table.replaceWith(p);
      placeIn(p);
    }
    changed();
  }

  function placeIn(node, atStart) {
    if (!node) return;
    const r = document.createRange();
    r.selectNodeContents(node);
    r.collapse(!!atStart);
    selection().removeAllRanges();
    selection().addRange(r);
  }

  // ------------------------------------------------------------------------------------------------
  // Toolbar

  const STYLES = [
    { tag: 'p', label: 'Text', hint: '⌘⌥0' },
    { tag: 'h1', label: 'Heading 1', hint: '#' },
    { tag: 'h2', label: 'Heading 2', hint: '##' },
    { tag: 'h3', label: 'Heading 3', hint: '###' },
  ];

  function buildToolbar() {
    const b = (act, ic, tip, label) => '<button data-act="' + act + '" title="' + tip + '">' + (ic ? icon(ic) : '') + (label || '') + '</button>';
    $bar.innerHTML =
      '<button class="style" data-act="style" title="Text style"><span class="label">Text</span>' + icon('chevron-down') + '</button>' +
      '<span class="sep"></span>' +
      b('bold', 'bold', 'Bold  ⌘B') + b('italic', 'italic', 'Italic  ⌘I') + b('strike', 'strikethrough', 'Strikethrough  ⌘⇧X') +
      b('code', 'code', 'Inline code  ⌘E') + b('link', 'link', 'Link  ⌘K') +
      '<span class="sep"></span>' +
      b('ul', 'list', 'Bulleted list  - ') + b('ol', 'list-ordered', 'Numbered list  1. ') + b('todo', 'list-todo', 'To-do list  [] ') +
      '<span class="sep"></span>' +
      b('blockquote', 'text-quote', 'Quote  > ') + b('pre', 'square-code', 'Code block  ```') +
      b('table', 'table', 'Table') + b('hr', 'minus', 'Divider  ---') + b('image', 'image', 'Image') +
      '<span class="group" data-group="code" hidden><span class="sep"></span><input data-field="lang" placeholder="Language" spellcheck="false"></span>' +
      '<span class="group" data-group="table" hidden><span class="sep"></span>' +
        b('row', 'rows-3', 'Add a row below', 'Row') + b('col', 'columns-3', 'Add a column to the right', 'Column') +
        b('delrow', 'x', 'Delete this row', 'Row') + b('delcol', 'x', 'Delete this column', 'Column') + '</span>' +
      b('find', 'search', 'Find and replace  ⌘F') + b('export', 'download', 'Export as PDF, HTML or Markdown  ⌘⇧E') +
      '<span class="stats" id="stats"></span>';
    $bar.addEventListener('mousedown', (e) => { if (!e.target.closest('input')) e.preventDefault(); });
    $bar.addEventListener('click', (e) => {
      const btn = e.target.closest('button');
      if (!btn || btn.disabled) return;
      runAction(btn.dataset.act, btn);
    });
    const lang = $bar.querySelector('[data-field="lang"]');
    lang.addEventListener('input', () => {
      const pre = langTarget;
      if (pre) { pre.dataset.lang = lang.value.trim().replace(/\s+/g, '-'); changed(); }
    });
    lang.addEventListener('keydown', (e) => {
      if (e.key === 'Enter' || e.key === 'Escape') { e.preventDefault(); if (langTarget) { $doc.focus(); placeIn(langTarget.querySelector('code') || langTarget, true); } }
    });
  }
  let langTarget = null;

  function runAction(act, btn) {
    if (act !== 'style' && act !== 'image' && !inDoc()) { $doc.focus(); if (!inDoc()) placeIn($doc.lastElementChild || $doc); }
    switch (act) {
      case 'style': openStyleMenu(btn); return;
      case 'bold': cmd('bold'); break;
      case 'italic': cmd('italic'); break;
      case 'strike': cmd('strikeThrough'); break;
      case 'code': toggleCode(); break;
      case 'link': openLinkBox(); return;
      case 'ul': case 'ol': case 'todo': toggleList(act); break;
      case 'blockquote': case 'pre': setBlock(act); break;
      case 'table': insertTable(); break;
      case 'hr': insertBlockHTML('<hr><p><br></p>'); break;
      case 'image': savedRange = inDoc() ? range().cloneRange() : null; post({ type: 'pickImage' }); return;
      case 'row': case 'col': case 'delrow': case 'delcol': tableAction(act); return;
      case 'find': openFind(); return;
      case 'export': flush(); post({ type: 'export' }); return;
    }
    changed();
    updateToolbar();
  }

  let menu = null;
  function closeMenu() { if (menu) menu.remove(); menu = null; }

  function openStyleMenu(btn) {
    if (menu) { closeMenu(); return; }
    const cur = currentStyle();
    menu = el('div', '', 'menu');
    for (const s of STYLES) {
      const row = el('div', '<span></span><span class="hint"></span>', 'item' + (cur === s.tag ? ' on' : ''));
      row.children[0].textContent = s.label;
      row.children[1].textContent = s.hint;
      row.addEventListener('mousedown', (e) => e.preventDefault());
      row.addEventListener('click', () => { closeMenu(); setBlock(s.tag); changed(); updateToolbar(); });
      menu.appendChild(row);
    }
    placeAt(menu, btn.getBoundingClientRect());
  }

  function placeAt(node, rect, above) {
    document.body.appendChild(node);
    const w = node.offsetWidth, h = node.offsetHeight;
    let left = rect.left + scrollX;
    let top = above ? rect.top + scrollY - h - 6 : rect.bottom + scrollY + 6;
    if (left + w > scrollX + innerWidth - 8) left = scrollX + innerWidth - w - 8;
    node.style.left = Math.max(scrollX + 8, left) + 'px';
    node.style.top = Math.max(scrollY + 4, top) + 'px';
  }

  function updateToolbar() {
    const here = inDoc();
    const cur = here ? currentStyle() : 'p';
    const label = { p: 'Text', h1: 'Heading 1', h2: 'Heading 2', h3: 'Heading 3', h4: 'Heading 4', h5: 'Heading 5', h6: 'Heading 6',
      blockquote: 'Quote', pre: 'Code', ul: 'Bulleted list', ol: 'Numbered list', todo: 'To-do list' }[cur] || 'Text';
    $bar.querySelector('.style .label').textContent = label;
    const on = (act, v) => { const b = $bar.querySelector('[data-act="' + act + '"]'); if (b) b.classList.toggle('on', !!v); };
    on('bold', here && document.queryCommandState('bold'));
    on('italic', here && document.queryCommandState('italic'));
    on('strike', here && document.queryCommandState('strikeThrough'));
    on('code', here && !!closest('code') && !closest('pre'));
    on('link', here && !!closest('a'));
    on('ul', cur === 'ul'); on('ol', cur === 'ol'); on('todo', cur === 'todo');
    on('blockquote', !!(here && closest('blockquote'))); on('pre', cur === 'pre');
    const pre = here ? closest('pre') : null;
    langTarget = pre && !pre.classList.contains('raw') ? pre : langTarget && document.activeElement === $bar.querySelector('input') ? langTarget : null;
    const codeGroup = $bar.querySelector('[data-group="code"]');
    codeGroup.hidden = !langTarget;
    if (langTarget && document.activeElement !== codeGroup.querySelector('input')) codeGroup.querySelector('input').value = langTarget.dataset.lang || '';
    $bar.querySelector('[data-group="table"]').hidden = !(here && tableAt());
  }

  // ------------------------------------------------------------------------------------------------
  // Links

  let linkBox = null;
  function closeLinkBox() { if (linkBox) linkBox.node.remove(); linkBox = null; }

  function openLinkBox() {
    const r = range();
    if (!r || !inDoc()) return;
    const existing = closest('a');
    if (r.collapsed && !existing) return;
    const saved = r.cloneRange();
    closeLinkBox();
    const node = el('div', '<input type="text" placeholder="Paste or type a link" spellcheck="false"><button>Apply</button>' + (existing ? '<button class="plain" data-act="remove">Remove</button>' : ''), 'linkbox');
    const input = node.querySelector('input');
    input.value = existing ? existing.getAttribute('href') || '' : '';
    placeAt(node, (existing || saved).getBoundingClientRect());
    linkBox = { node, saved, existing };
    input.focus();
    input.select();
    const apply = () => {
      const href = input.value.trim();
      const box = linkBox;
      closeLinkBox();
      $doc.focus();
      selection().removeAllRanges();
      if (box.existing) {
        const rr = document.createRange(); rr.selectNodeContents(box.existing);
        selection().addRange(rr);
        if (href) box.existing.setAttribute('href', href); else cmd('unlink');
      } else {
        selection().addRange(box.saved);
        if (href) cmd('createLink', href);
      }
      changed();
    };
    input.addEventListener('keydown', (e) => {
      if (e.key === 'Enter') { e.preventDefault(); apply(); }
      if (e.key === 'Escape') { e.preventDefault(); const box = linkBox; closeLinkBox(); $doc.focus(); selection().removeAllRanges(); selection().addRange(box.saved); }
    });
    node.querySelector('button').addEventListener('click', apply);
    const rm = node.querySelector('[data-act="remove"]');
    if (rm) rm.addEventListener('click', () => { input.value = ''; apply(); });
  }

  let tip = null;
  function updateLinkTip() {
    const a = range() && range().collapsed && inDoc() ? closest('a') : null;
    if (!a || linkBox) { if (tip) { tip.remove(); tip = null; } return; }
    if (!tip) {
      tip = el('div', '<span class="url"></span><button data-act="open" title="Open link (⌘-click)">Open</button><button data-act="edit">Edit</button>', 'link-tip');
      tip.addEventListener('mousedown', (e) => e.preventDefault());
      tip.addEventListener('click', (e) => {
        const act = e.target.closest('button') && e.target.closest('button').dataset.act;
        const link = tip && tip._a;
        if (!link) return;
        if (act === 'open') post({ type: 'openLink', href: link.getAttribute('href'), background: false });
        if (act === 'edit') { const rr = document.createRange(); rr.selectNodeContents(link); selection().removeAllRanges(); selection().addRange(rr); openLinkBox(); }
      });
    }
    tip._a = a;
    tip.querySelector('.url').textContent = a.getAttribute('href');
    placeAt(tip, a.getBoundingClientRect());
  }

  // ------------------------------------------------------------------------------------------------
  // Markdown as you type

  // Runs before a typed character lands, so the shortcut's text is replaced in one step.
  function blockShortcut(data) {
    if (data !== ' ') return false;
    const r = range();
    if (!r || !r.collapsed) return false;
    const typed = textBefore();
    const before = typed + ' ';
    const block = blockOf(r.startContainer);
    if (!block) return false;
    const inList = block.tagName === 'LI';
    let m;
    const take = (fn) => { if (typed.length) { selectBefore(typed.length); cmd('delete'); } fn(); changed(); updateToolbar(); return true; };
    if (inList) {
      if (/^\[[ xX]?\] $/.test(before) && block.parentElement.tagName === 'UL') {
        return take(() => { const li = closest('li'); li.classList.add('task'); li.dataset.checked = /x/i.test(before) ? 'true' : 'false'; });
      }
      return false;
    }
    if (block.tagName !== 'P' && block.tagName !== 'DIV') return false;
    if ((m = before.match(/^(#{1,6}) $/))) return take(() => cmd('formatBlock', 'h' + m[1].length));
    if (/^[-*+] $/.test(before)) return take(() => cmd('insertUnorderedList'));
    if ((m = before.match(/^(\d{1,3})[.)] $/))) return take(() => {
      cmd('insertOrderedList');
      const ol = closest('ol');
      if (ol && +m[1] !== 1) ol.setAttribute('start', m[1]);
    });
    if (/^\[[ xX]?\] $/.test(before)) return take(() => { toggleList('todo'); if (/x/i.test(before)) closest('li').dataset.checked = 'true'; });
    if (/^> $/.test(before)) return take(() => cmd('formatBlock', 'blockquote'));
    return false;
  }

  function inlineShortcut(data) {
    if (!data || !/[*_`~]/.test(data)) return false;
    const sel = selection();
    if (!sel.rangeCount || !sel.isCollapsed) return false;
    const node = sel.focusNode;
    if (!node || node.nodeType !== 3 || node.parentElement.closest('code, a, pre')) return false;
    const text = node.nodeValue.slice(0, sel.focusOffset) + data;
    const rules = [
      [/\*\*([^*\s](?:[^*]*[^*\s])?)\*\*$/, 'strong'],
      [/~~([^~\s](?:[^~]*[^~\s])?)~~$/, 'del'],
      [/`([^`]+)`$/, 'code'],
      [/(?:^|[^*\w])\*([^*\s](?:[^*]*[^*\s])?)\*$/, 'em'],
      [/(?:^|[^_\w])_([^_\s](?:[^_]*[^_\s])?)_$/, 'em'],
    ];
    for (const [re, tag] of rules) {
      const m = text.match(re);
      if (!m) continue;
      const whole = m[0].replace(/^[^*_`~]/, '');
      selectBefore(whole.length - data.length);
      cmd('insertHTML', '<' + tag + '>' + escapeHTML(m[1]) + '</' + tag + '>​');
      return true;
    }
    return false;
  }

  // ------------------------------------------------------------------------------------------------
  // Keys

  $doc.addEventListener('keydown', (e) => {
    const mod = e.metaKey || e.ctrlKey;
    closeMenu();
    if (mod && !e.shiftKey && !e.altKey && e.key === 'b') { e.preventDefault(); runAction('bold'); return; }
    if (mod && !e.shiftKey && !e.altKey && e.key === 'i') { e.preventDefault(); runAction('italic'); return; }
    if (mod && !e.shiftKey && !e.altKey && e.key === 'u') { e.preventDefault(); return; }
    if (mod && !e.shiftKey && !e.altKey && e.key === 'e') { e.preventDefault(); runAction('code'); return; }
    if (mod && !e.shiftKey && !e.altKey && e.key === 'k') { e.preventDefault(); openLinkBox(); return; }
    if (mod && e.shiftKey && e.key.toLowerCase() === 'x') { e.preventDefault(); runAction('strike'); return; }
    if (mod && e.altKey && /^[0-6]$/.test(e.key)) { e.preventDefault(); setBlock(e.key === '0' ? 'p' : 'h' + e.key); changed(); updateToolbar(); return; }
    if (mod && e.shiftKey && (e.key === '7' || e.key === '&')) { e.preventDefault(); runAction('ol'); return; }
    if (mod && e.shiftKey && (e.key === '8' || e.key === '*')) { e.preventDefault(); runAction('ul'); return; }
    if (mod && e.shiftKey && (e.key === '9' || e.key === '(')) { e.preventDefault(); runAction('todo'); return; }

    const pre = closest('pre');
    const cell = cellAt();
    const li = closest('li');

    if (e.key === 'Enter' && pre) {
      e.preventDefault();
      const text = pre.textContent;
      const atEnd = textBefore().length >= text.replace(/\n$/, '').length;
      if (mod || (atEnd && /\n\n$/.test(textBefore() + '\n') && text.endsWith('\n'))) {
        // ⌘↩, or ↩ on an empty last line, leaves the code block.
        if (!mod && pre.lastChild) { const c = pre.querySelector('code') || pre; c.textContent = c.textContent.replace(/\n+$/, ''); }
        const p = el('p', '<br>');
        pre.after(p);
        placeIn(p, true);
        changed();
        return;
      }
      cmd('insertText', '\n');
      return;
    }
    const quote = closest('blockquote');
    if (e.key === 'Enter' && quote && !li && !e.shiftKey && !mod) {
      e.preventDefault();
      const r = range();
      const after = document.createRange();
      after.setStart(r.endContainer, r.endOffset);
      after.setEnd(quote, quote.childNodes.length);
      const rest = after.toString().replace(/\u200b/g, '');
      if (!quote.textContent.trim() || (!rest.trim() && /(<br>\s*){2}$/i.test(quote.innerHTML))) {
        // ↩ on an empty line leaves the quote.
        quote.innerHTML = quote.innerHTML.replace(/(<br>\s*)+$/i, '');
        const p = el('p', '<br>');
        if (!quote.textContent.trim()) quote.replaceWith(p); else quote.after(p);
        placeIn(p, true);
        changed();
        return;
      }
      cmd('insertLineBreak');
      changed();
      return;
    }
    if (e.key === 'Enter' && cell && !e.shiftKey) {
      e.preventDefault();
      const tr = cell.parentElement, col = Array.from(tr.children).indexOf(cell);
      let next = tr.nextElementSibling || (tr.parentElement.tagName === 'THEAD' && tr.closest('table').tBodies[0] && tr.closest('table').tBodies[0].rows[0]);
      if (!next) { tableAction('row'); return; }
      placeIn(next.children[col]);
      return;
    }
    if (e.key === 'Tab' && cell) {
      e.preventDefault();
      const cells = Array.from(cell.closest('table').querySelectorAll('th,td'));
      const i = cells.indexOf(cell) + (e.shiftKey ? -1 : 1);
      if (i >= cells.length) { tableAction('row'); placeIn(cell.closest('table').querySelector('tr:last-child').children[0]); return; }
      if (i >= 0) placeIn(cells[i]);
      return;
    }
    if (e.key === 'Tab' && li) { e.preventDefault(); cmd(e.shiftKey ? 'outdent' : 'indent'); changed(); return; }
    if (e.key === 'Tab' && pre) { e.preventDefault(); cmd('insertText', '    '); return; }
    if (e.key === 'Tab') { e.preventDefault(); return; }

    if (e.key === 'Enter' && !e.shiftKey && !mod) {
      const block = blockOf(range() && range().startContainer);
      const t = textBefore();
      if (block && block.tagName === 'P' && block.textContent.trim() === t.trim()) {
        const fence = t.match(/^```\s*([\w+#.-]*)\s*$/);
        if (fence) {
          e.preventDefault();
          const pre2 = el('pre');
          pre2.dataset.lang = fence[1] || '';
          pre2.appendChild(el('code', '<br>'));
          block.replaceWith(pre2);
          placeIn(pre2.firstChild, true);
          changed(); updateToolbar();
          return;
        }
        if (/^(---|\*\*\*|___|—-?|–-)\s*$/.test(t)) {  // macOS may turn -- into a dash as you type
          e.preventDefault();
          const hr = el('hr'), p = el('p', '<br>');
          block.replaceWith(hr);
          hr.after(p);
          placeIn(p, true);
          changed();
          return;
        }
      }
      if (li && li.classList.contains('task')) {
        setTimeout(() => { const n = closest('li'); if (n && n !== li && n.classList.contains('task')) n.dataset.checked = 'false'; }, 0);
      }
    }
    if (e.key === 'Enter' && e.shiftKey && !pre) { e.preventDefault(); cmd('insertLineBreak'); return; }

    if (e.key === 'Backspace' && atBlockStart() && !li) {
      const h = closest('h1,h2,h3,h4,h5,h6,blockquote');
      if (h) { e.preventDefault(); cmd('formatBlock', 'p'); changed(); updateToolbar(); return; }
      if (pre && !pre.textContent.replace(/\n/g, '')) { e.preventDefault(); const p = el('p', '<br>'); pre.replaceWith(p); placeIn(p, true); changed(); return; }
    }
    if (e.key === 'ArrowDown' && pre && !e.shiftKey && range().collapsed && !pre.nextElementSibling && textBefore().length >= pre.textContent.replace(/\n$/, '').length) {
      e.preventDefault();
      const p = el('p', '<br>');
      pre.after(p);
      placeIn(p, true);
      changed();
    }
  });

  $doc.addEventListener('beforeinput', (e) => {
    if (e.inputType === 'formatUnderline') { e.preventDefault(); return; }
    if (e.inputType === 'insertText' && !closest('pre') && (blockShortcut(e.data) || inlineShortcut(e.data))) e.preventDefault();
  });

  $doc.addEventListener('input', (e) => {
    normalize();
    // Stray top-level text or line divs become paragraphs.
    for (const n of Array.from($doc.childNodes)) {
      if (n.nodeType === 3 && n.nodeValue.trim()) { const p = el('p'); n.replaceWith(p); p.appendChild(n); placeIn(p); }
      else if (n.nodeType === 1 && n.tagName === 'DIV') { const p = el('p', n.innerHTML); n.replaceWith(p); }
    }
    if (!$doc.firstElementChild) { const p = el('p', '<br>'); $doc.appendChild(p); placeIn(p, true); }
    changed();
  });

  document.addEventListener('selectionchange', () => { updateToolbar(); updateLinkTip(); updateBubble(); scheduleStats(); });

  // ------------------------------------------------------------------------------------------------
  // Word count and reading time

  let statsTimer = null;
  function scheduleStats() { clearTimeout(statsTimer); statsTimer = setTimeout(updateStats, 150); }
  const words = (text) => (text.match(/[\p{L}\p{N}][\p{L}\p{N}'’_-]*/gu) || []).length;
  function updateStats() {
    const node = document.getElementById('stats');
    if (!node) return;
    const total = words($doc.innerText || '');
    const r = range();
    const picked = r && !r.collapsed && inDoc() ? words(r.toString()) : 0;
    const minutes = Math.max(1, Math.round(total / 230));
    const fmt = (n) => n.toLocaleString();
    node.textContent = picked
      ? fmt(picked) + ' of ' + fmt(total) + ' words'
      : fmt(total) + (total === 1 ? ' word' : ' words') + (total ? ' · ' + minutes + ' min read' : '');
  }

  // ------------------------------------------------------------------------------------------------
  // Find and replace (⌘F). Matches are painted with CSS highlights, so the note itself isn't touched.

  const $find = document.getElementById('find');
  const $q = document.getElementById('find-q');
  const $r = document.getElementById('find-r');
  const $count = document.getElementById('find-count');
  let matches = [], current = -1, matchCase = false, findTimer = null;
  const canHighlight = typeof CSS !== 'undefined' && CSS.highlights && typeof Highlight !== 'undefined';
  const findOpen = () => !$find.hidden;

  $find.querySelector('[data-f="case"]').innerHTML = icon('case-sensitive');
  $find.querySelector('[data-f="prev"]').innerHTML = icon('chevron-up');
  $find.querySelector('[data-f="next"]').innerHTML = icon('chevron-down');
  $find.querySelector('[data-f="close"]').innerHTML = icon('x');

  function openFind() {
    const r = range();
    const picked = r && !r.collapsed && inDoc() ? r.toString() : '';
    $find.hidden = false;
    if (picked && !picked.includes('\n')) $q.value = picked;
    $q.focus();
    $q.select();
    runFind(true);
  }

  function closeFind() {
    $find.hidden = true;
    if (canHighlight) { CSS.highlights.delete('find'); CSS.highlights.delete('find-current'); }
    const hit = matches[current];
    matches = []; current = -1;
    $doc.focus();
    if (hit) { selection().removeAllRanges(); selection().addRange(hit); }
  }

  function scheduleFind() { clearTimeout(findTimer); findTimer = setTimeout(() => runFind(false), 120); }

  function runFind(fromCaret) {
    const needle = $q.value;
    matches = [];
    if (needle) {
      const walker = document.createTreeWalker($doc, NodeFilter.SHOW_TEXT);
      const want = matchCase ? needle : needle.toLowerCase();
      for (let n = walker.nextNode(); n; n = walker.nextNode()) {
        const text = matchCase ? n.nodeValue : n.nodeValue.toLowerCase();
        for (let i = text.indexOf(want); i >= 0; i = text.indexOf(want, i + want.length)) {
          const r = document.createRange();
          r.setStart(n, i);
          r.setEnd(n, i + want.length);
          matches.push(r);
        }
      }
    }
    if (current >= matches.length || current < 0 || fromCaret) {
      current = matches.length ? 0 : -1;
      const caret = savedCaret();
      if (caret && fromCaret) {
        const k = matches.findIndex((m) => m.compareBoundaryPoints(Range.START_TO_START, caret) >= 0);
        if (k >= 0) current = k;
      }
    }
    paintFind(false);
  }

  function savedCaret() {
    const r = range();
    return r && $doc.contains(r.startContainer) ? r : null;
  }

  function paintFind(scroll) {
    $count.textContent = $q.value ? (matches.length ? (current + 1) + ' of ' + matches.length : 'No results') : '';
    if (canHighlight) {
      CSS.highlights.set('find', new Highlight(...matches));
      if (matches[current]) CSS.highlights.set('find-current', new Highlight(matches[current]));
      else CSS.highlights.delete('find-current');
    }
    const hit = matches[current];
    if (hit && scroll !== false) {
      const rect = hit.getBoundingClientRect();
      if (rect.top < 120 || rect.bottom > innerHeight - 40) scrollBy({ top: rect.top - innerHeight / 3, behavior: 'smooth' });
    }
  }

  function stepFind(d) {
    if (!matches.length) return;
    current = (current + d + matches.length) % matches.length;
    paintFind(true);
  }

  function replaceOne() {
    const hit = matches[current];
    if (!hit) return;
    $doc.focus();
    selection().removeAllRanges();
    selection().addRange(hit);
    cmd('insertText', $r.value);
    changed();
    const keep = current;
    runFind(false);
    current = Math.min(keep, matches.length - 1);
    paintFind(true);
    $r.focus();
  }

  function replaceAll() {
    if (!matches.length) return;
    const n = matches.length;
    $doc.focus();
    for (let i = matches.length - 1; i >= 0; i--) {
      selection().removeAllRanges();
      selection().addRange(matches[i]);
      cmd('insertText', $r.value);
    }
    changed();
    runFind(false);
    $count.textContent = 'Replaced ' + n;
    $r.focus();
  }

  $q.addEventListener('input', () => runFind(true));
  $q.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') { e.preventDefault(); stepFind(e.shiftKey ? -1 : 1); }
    if (e.key === 'Escape') { e.preventDefault(); closeFind(); }
  });
  $r.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') { e.preventDefault(); if (e.metaKey || e.altKey) replaceAll(); else replaceOne(); }
    if (e.key === 'Escape') { e.preventDefault(); closeFind(); }
  });
  $find.addEventListener('mousedown', (e) => { if (!e.target.closest('input')) e.preventDefault(); });
  $find.addEventListener('click', (e) => {
    const b = e.target.closest('button');
    if (!b) return;
    switch (b.dataset.f) {
      case 'case': matchCase = !matchCase; b.classList.toggle('on', matchCase); runFind(false); break;
      case 'prev': stepFind(-1); break;
      case 'next': stepFind(1); break;
      case 'close': closeFind(); break;
      case 'one': replaceOne(); break;
      case 'all': replaceAll(); break;
    }
  });
  document.addEventListener('keydown', (e) => {
    const mod = e.metaKey || e.ctrlKey;
    if (mod && !e.shiftKey && e.key === 'f') { e.preventDefault(); openFind(); return; }
    if (mod && e.shiftKey && e.key.toLowerCase() === 'e') { e.preventDefault(); flush(); post({ type: 'export' }); return; }
    if (mod && e.altKey && (e.key === 'f' || e.key === 'ƒ')) { e.preventDefault(); openFind(); $r.focus(); return; }
    if (mod && e.key === 'g' && findOpen()) { e.preventDefault(); stepFind(e.shiftKey ? -1 : 1); return; }
    if (e.key === 'Escape' && findOpen() && !e.target.closest('#find')) { closeFind(); }
  }, true);

  // ------------------------------------------------------------------------------------------------
  // Floating format bar over a text selection

  const bubble = el('div', '', 'bubble');
  bubble.hidden = true;
  bubble.innerHTML = [['bold', 'bold', 'Bold  ⌘B'], ['italic', 'italic', 'Italic  ⌘I'], ['strike', 'strikethrough', 'Strikethrough  ⌘⇧X'],
    ['code', 'code', 'Code  ⌘E'], ['sep'], ['link', 'link', 'Link  ⌘K']]
    .map(([act, ic, tip]) => act === 'sep' ? '<span class="sep"></span>' : '<button data-act="' + act + '" title="' + tip + '">' + icon(ic) + '</button>').join('');
  document.body.appendChild(bubble);
  bubble.addEventListener('mousedown', (e) => e.preventDefault());
  bubble.addEventListener('click', (e) => {
    const b = e.target.closest('button');
    if (!b) return;
    if (b.dataset.act === 'link') { bubble.hidden = true; openLinkBox(); return; }
    runAction(b.dataset.act);
    updateBubble();
  });
  let mouseSelecting = false;
  $doc.addEventListener('mousedown', () => { mouseSelecting = true; bubble.hidden = true; });
  document.addEventListener('mouseup', () => { if (mouseSelecting) { mouseSelecting = false; setTimeout(updateBubble, 0); } });

  function updateBubble() {
    const r = range();
    if (mouseSelecting || !r || r.collapsed || !inDoc() || linkBox || closest('pre') || !r.toString().trim()) { bubble.hidden = true; return; }
    const on = (act, v) => bubble.querySelector('[data-act="' + act + '"]').classList.toggle('on', !!v);
    on('bold', document.queryCommandState('bold'));
    on('italic', document.queryCommandState('italic'));
    on('strike', document.queryCommandState('strikeThrough'));
    on('code', !!closest('code'));
    on('link', !!closest('a'));
    bubble.hidden = false;
    const rects = r.getClientRects();
    const first = rects[0] || r.getBoundingClientRect();
    const box = r.getBoundingClientRect();
    const w = bubble.offsetWidth, h = bubble.offsetHeight;
    let left = box.left + box.width / 2 - w / 2 + scrollX;
    left = Math.max(scrollX + 8, Math.min(left, scrollX + innerWidth - w - 8));
    let top = first.top + scrollY - h - 8;
    if (first.top - h - 8 < 52) top = box.bottom + scrollY + 8; // below, when the toolbar would cover it
    bubble.style.left = left + 'px';
    bubble.style.top = top + 'px';
  }

  // To-dos tick from their box; ⌘-click opens a link.
  $doc.addEventListener('mousedown', (e) => {
    const li = e.target.closest && e.target.closest('li.task');
    if (li && e.clientX < li.getBoundingClientRect().left) {
      e.preventDefault();
      li.dataset.checked = li.dataset.checked === 'true' ? 'false' : 'true';
      changed();
    }
  });
  $doc.addEventListener('click', (e) => {
    const a = e.target.closest && e.target.closest('a[href]');
    if (a && (e.metaKey || e.ctrlKey)) { e.preventDefault(); post({ type: 'openLink', href: a.getAttribute('href'), background: !e.shiftKey }); }
  });
  document.addEventListener('mousedown', (e) => {
    if (menu && !menu.contains(e.target) && !e.target.closest('[data-act="style"]')) closeMenu();
    if (linkBox && !linkBox.node.contains(e.target)) closeLinkBox();
  });

  // A click below the last line goes to a paragraph there (added after a list, table or code block).
  // The mouse-down isn't cancelled, so dragging up from the empty space still selects text.
  $doc.addEventListener('mousedown', (e) => {
    const last = $doc.lastElementChild;
    if (!last || e.clientY <= last.getBoundingClientRect().bottom) return;
    if (last.tagName !== 'P' || last.textContent.trim() || last.querySelector('img')) {
      if (e.detail === 1 && !e.shiftKey) $doc.appendChild(el('p', '<br>'));
    }
  });

  // A press in the margins beside or below the text still places the caret and drag-selects,
  // as in a word processor: points outside the text are pulled in to the nearest line.
  function caretNear(x, y) {
    const box = $doc.getBoundingClientRect();
    const cs = getComputedStyle($doc);
    const left = box.left + parseFloat(cs.paddingLeft) + 1, right = box.right - parseFloat(cs.paddingRight) - 1;
    const last = $doc.lastElementChild;
    const bottom = last ? last.getBoundingClientRect().bottom - 2 : box.top + 4;
    const cx = Math.max(left, Math.min(x, right));
    const cy = Math.max(box.top + 2, Math.min(y, bottom));
    const r = document.caretRangeFromPoint(cx, cy);
    return r && $doc.contains(r.startContainer) ? r : null;
  }

  let marginDrag = null;
  document.addEventListener('mousedown', (e) => {
    if (e.button !== 0 || $doc.contains(e.target) || e.target === $title || e.target.closest('#toolbar, #find, .menu, .linkbox, .link-tip, .bubble')) return;
    const r = caretNear(e.clientX, e.clientY);
    if (!r) return;
    e.preventDefault();
    $doc.focus({ preventScroll: true });
    const sel = selection();
    if (e.shiftKey && sel.rangeCount) sel.extend(r.startContainer, r.startOffset);
    else { sel.removeAllRanges(); sel.addRange(r); }
    marginDrag = { node: sel.anchorNode, offset: sel.anchorOffset };
  });
  document.addEventListener('mousemove', (e) => {
    if (!marginDrag || !(e.buttons & 1)) { marginDrag = null; return; }
    const r = caretNear(e.clientX, e.clientY);
    if (r) selection().setBaseAndExtent(marginDrag.node, marginDrag.offset, r.startContainer, r.startOffset);
  });
  document.addEventListener('mouseup', () => { if (marginDrag) { marginDrag = null; setTimeout(updateBubble, 0); } });

  // Paste: images become files in the notes folder, Markdown becomes formatted text, the rest is plain.
  $doc.addEventListener('paste', (e) => {
    const files = Array.from(e.clipboardData.files || []).filter((f) => f.type.startsWith('image/'));
    if (files.length) { e.preventDefault(); saveFiles(files); return; }
    const text = e.clipboardData.getData('text/plain');
    e.preventDefault();
    if (!text) return;
    if (closest('pre')) { cmd('insertText', text); return; }
    if (cellAt()) { cmd('insertText', text.replace(/\s*\n\s*/g, ' ')); return; }
    const r = range();
    if (/^(https?:\/\/|mailto:)\S+$/.test(text.trim()) && r && !r.collapsed) { cmd('createLink', text.trim()); changed(); return; }
    if (!text.includes('\n')) { cmd('insertText', text); return; }
    const holder = el('div');
    for (const piece of pieces(M.parse(text))) { fixMedia(piece.node); holder.appendChild(piece.node); }
    cmd('insertHTML', holder.innerHTML);
    changed();
  });

  // Image files dropped on the note.
  document.addEventListener('dragover', (e) => {
    if (e.dataTransfer && Array.from(e.dataTransfer.types || []).includes('Files')) { e.preventDefault(); e.dataTransfer.dropEffect = 'copy'; }
  });
  document.addEventListener('drop', (e) => {
    const files = Array.from((e.dataTransfer && e.dataTransfer.files) || []).filter((f) => f.type.startsWith('image/'));
    if (!e.dataTransfer || !Array.from(e.dataTransfer.types || []).includes('Files')) return;
    e.preventDefault();
    const at = document.caretRangeFromPoint(e.clientX, e.clientY);
    if (at && $doc.contains(at.startContainer)) { $doc.focus(); selection().removeAllRanges(); selection().addRange(at); }
    if (files.length) saveFiles(files);
  });

  function saveFiles(files) {
    savedRange = inDoc() ? range().cloneRange() : null;
    for (const f of files) {
      const reader = new FileReader();
      reader.onload = () => post({ type: 'saveImage', name: f.name || 'image.png', mime: f.type, data: String(reader.result).split(',')[1] || '' });
      reader.readAsDataURL(f);
    }
  }

  // ------------------------------------------------------------------------------------------------
  // Title

  function scheduleTitle() { clearTimeout(titleTimer); titleTimer = setTimeout(commitTitle, 1200); }
  function commitTitle() {
    clearTimeout(titleTimer);
    if (!titleEditable) return;
    const t = $title.textContent.replace(/\s+/g, ' ').trim();
    if (!t || t === lastTitle) return;
    lastTitle = t;
    post({ type: 'rename', title: t });
  }
  $title.addEventListener('input', scheduleTitle);
  $title.addEventListener('blur', commitTitle);
  $title.addEventListener('keydown', (e) => {
    if (e.key === 'Enter' || e.key === 'ArrowDown') { e.preventDefault(); commitTitle(); $doc.focus(); placeIn($doc.firstElementChild || $doc, true); }
  });
  $title.addEventListener('paste', (e) => {
    e.preventDefault();
    cmd('insertText', (e.clipboardData.getData('text/plain') || '').replace(/\s*\n\s*/g, ' '));
  });

  // ------------------------------------------------------------------------------------------------
  // API for Groyp Surfer

  window.notes = {
    load(opts) {
      if (docId !== null && docId >= 0) { commitTitle(); flush(); }
      docId = opts.docId;
      base = opts.base || '';
      lastSent = opts.markdown || '';
      closeMenu(); closeLinkBox();
      titleEditable = !!opts.titleEditable;
      lastTitle = opts.title || '';
      $title.textContent = opts.title || '';
      $title.contentEditable = titleEditable ? 'plaintext-only' : 'false';
      $bar.style.display = docId < 0 ? 'none' : '';
      render(opts.markdown || '');
      scrollTo(0, 0);
      if (opts.focus === 'title' && titleEditable) {
        $title.focus();
        const r = document.createRange(); r.selectNodeContents($title);
        selection().removeAllRanges(); selection().addRange(r);
      } else if (opts.focus === 'start') {
        $doc.focus(); placeIn($doc.firstElementChild, true);
      }
      updateToolbar();
      updateStats();
      if (findOpen()) closeFind();
      return true;
    },
    // The file changed on disk. Keep the place in the page.
    replace(opts) {
      if (opts.docId !== docId || opts.markdown === lastSent) return false;
      const y = scrollY;
      lastSent = opts.markdown;
      render(opts.markdown);
      scrollTo(0, y);
      return true;
    },
    renamed(opts) {
      if (opts.docId !== docId) return;
      base = opts.base || base;
      lastTitle = opts.title;
      if (document.activeElement !== $title) $title.textContent = opts.title;
    },
    setTheme(vars) {
      for (const k in vars) document.documentElement.style.setProperty('--' + k, vars[k]);
    },
    insertImage(opts) {
      $doc.focus();
      if (savedRange) { selection().removeAllRanges(); selection().addRange(savedRange); savedRange = null; }
      else if (!inDoc()) placeIn($doc.lastElementChild || $doc);
      const html = '<p class="img"><img data-src="' + escapeHTML(opts.src) + '" src="' + escapeHTML(resolve(opts.src)) + '" alt="' + escapeHTML(opts.alt || '') + '"></p><p><br></p>';
      cmd('insertHTML', html);
      fixMedia($doc);
      changed();
    },
    flush() { commitTitle(); return flush(); },
    openFind() { openFind(); },
    // The note as clean HTML for Export: no editing attributes, images by their own addresses.
    exportHTML(excludeImages) {
      const copy = $doc.cloneNode(true);
      copy.querySelectorAll('[contenteditable]').forEach((n) => n.removeAttribute('contenteditable'));
      copy.querySelectorAll('img').forEach((img) => {
        if (excludeImages) { const p = img.closest('p.img'); (p || img).remove(); return; }
        img.setAttribute('src', img.getAttribute('data-src') || img.getAttribute('src') || '');
        img.removeAttribute('data-src');
      });
      copy.querySelectorAll('p').forEach((p) => { if (!p.textContent.trim() && !p.querySelector('img')) p.remove(); });
      return copy.innerHTML.replace(/\u200b/g, '');
    },
    focus() { $doc.focus(); placeIn($doc.firstElementChild || $doc, true); },
    // For tests and automation: the note's Markdown right now.
    markdown() { return markdown(); },
    outline() { return Array.from($doc.children).map((c) => c.tagName.toLowerCase() + (c.className ? '.' + c.className : '')).join(' '); },
  };

  document.execCommand('defaultParagraphSeparator', false, 'p');
  buildToolbar();
  post({ type: 'ready' });
})();
