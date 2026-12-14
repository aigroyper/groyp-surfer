// Parallax Notes: the rich-text editor. One contenteditable document (#doc)
// that NotesMarkdown renders into and writes back from. Formatting comes from
// the toolbar, keyboard shortcuts and Markdown typed as you go ("# ", "- ",
// "1. ", "[] ", "> ", "```", "---", **bold**, *italic*, `code`, ~~strike~~).
'use strict';

class NotesEditor {
  // host: {onChange(), saveImages(files) -> Promise<[rel]>, loadImages(root),
  //        openLink(href), status(text)}
  constructor(doc, toolbar, host) {
    this.doc = doc;
    this.toolbar = toolbar;
    this.host = host;
    this.readOnly = false;
    document.execCommand('defaultParagraphSeparator', false, 'p');

    doc.addEventListener('beforeinput', (e) => this.onBeforeInput(e));
    doc.addEventListener('input', (e) => this.onInput(e));
    doc.addEventListener('keydown', (e) => this.onKeyDown(e));
    doc.addEventListener('paste', (e) => this.onPaste(e));
    doc.addEventListener('drop', (e) => this.onDrop(e));
    doc.addEventListener('click', (e) => this.onClick(e));
    document.addEventListener('selectionchange', () => this.updateToolbar());

    toolbar.addEventListener('mousedown', (e) => {
      // Keep the selection in the document.
      if (e.target.closest('button')) e.preventDefault();
    });
    toolbar.addEventListener('click', (e) => {
      const button = e.target.closest('button[data-cmd]');
      if (button) this.command(button.dataset.cmd);
    });
  }

  // ---------- content ----------

  load(md) {
    NotesMarkdown.render(this.doc, md);
    this.host.loadImages(this.doc);
    this.updateToolbar();
  }

  markdown() {
    return NotesMarkdown.toMarkdown(this.doc);
  }

  setReadOnly(readOnly) {
    this.readOnly = readOnly;
    this.doc.contentEditable = readOnly ? 'false' : 'true';
  }

  focus(atStart) {
    this.doc.focus();
    const sel = getSelection();
    const range = document.createRange();
    // Into the first/last block's text, not onto the document itself.
    let target = this.doc;
    for (;;) {
      const next = atStart ? target.firstElementChild : target.lastElementChild;
      if (!next || /^(BR|IMG|HR)$/.test(next.tagName) || next.classList.contains('raw')) break;
      target = next;
    }
    range.selectNodeContents(target);
    range.collapse(!!atStart);
    sel.removeAllRanges();
    sel.addRange(range);
  }

  changed() {
    this.normalize();
    this.host.onChange();
    this.updateToolbar();
  }

  // Keeps the document's top level to blocks NotesMarkdown knows: loose text
  // and <div>s Chrome sometimes leaves become paragraphs.
  normalize() {
    const doc = this.doc;
    for (const node of [...doc.childNodes]) {
      if (node.nodeType === Node.TEXT_NODE) {
        if (!node.textContent.trim()) { if (node.textContent === '') node.remove(); continue; }
        const p = document.createElement('p');
        node.replaceWith(p);
        p.appendChild(node);
      } else if (node.nodeType === Node.ELEMENT_NODE) {
        if (node.tagName === 'DIV' && !node.classList.contains('raw')) {
          const p = document.createElement('p');
          while (node.firstChild) p.appendChild(node.firstChild);
          node.replaceWith(p);
        } else if (node.tagName === 'SPAN' || node.tagName === 'B' || node.tagName === 'I' ||
                   node.tagName === 'A' || node.tagName === 'CODE' || node.tagName === 'IMG') {
          const p = document.createElement('p');
          node.replaceWith(p);
          p.appendChild(node);
        }
      }
    }
    this.liftBlocks();
    // Chrome wraps formatBlock text in <span style=...> sometimes.
    for (const span of doc.querySelectorAll('span[style]')) {
      if (span.classList.length) continue;
      span.replaceWith(...span.childNodes);
    }
    for (const font of doc.querySelectorAll('font')) font.replaceWith(...font.childNodes);
    if (!doc.firstElementChild) doc.innerHTML = '<p><br></p>';
    // Something to click into after a table, rule or code block at the end.
    const last = doc.lastElementChild;
    if (last && /^(TABLE|HR|PRE|DIV)$/.test(last.tagName)) {
      doc.appendChild(Object.assign(document.createElement('p'), {innerHTML: '<br>'}));
    }
  }

  // Chrome's list and block commands put <ul>, <pre>... inside the <p> they
  // started from, and leave empty <p></p>s behind. Moves blocks out of
  // paragraphs (inline runs around them stay paragraphs) and drops empty
  // paragraphs the caret isn't in. The caret stays where it was: the text
  // nodes are moved, not copied.
  liftBlocks() {
    const BLOCK = /^(UL|OL|PRE|BLOCKQUOTE|H[1-6]|TABLE|HR|P|DIV)$/;
    const sel = getSelection();
    const saved = sel.rangeCount ? [sel.anchorNode, sel.anchorOffset] : null;
    let moved = false;
    const paras = this.doc.querySelectorAll('p, blockquote > p');
    for (const p of paras) {
      if (!p.isConnected) continue;
      if (![...p.children].some((c) => BLOCK.test(c.tagName))) continue;
      const parts = [];
      let run = null;
      for (const child of [...p.childNodes]) {
        if (child.nodeType === Node.ELEMENT_NODE && BLOCK.test(child.tagName)) {
          run = null;
          parts.push(child);
        } else {
          if (child.nodeType === Node.TEXT_NODE && !child.textContent.trim() && !run) continue;
          if (!run) { run = document.createElement('p'); parts.push(run); }
          run.appendChild(child);
        }
      }
      p.replaceWith(...parts);
      moved = true;
    }
    for (const p of this.doc.querySelectorAll(':scope > p')) {
      if (!p.textContent && !p.querySelector('br, img') && this.doc.children.length > 1 &&
          !(saved && (saved[0] === p || p.contains(saved[0])))) {
        p.remove();
      }
    }
    if (moved && saved && saved[0] && saved[0].isConnected) {
      try {
        const range = document.createRange();
        range.setStart(saved[0], Math.min(saved[1], saved[0].nodeType === Node.TEXT_NODE
          ? saved[0].textContent.length : saved[0].childNodes.length));
        range.collapse(true);
        sel.removeAllRanges();
        sel.addRange(range);
      } catch (e) { /* the caret's node changed shape; leave it */ }
    }
  }

  // ---------- selection helpers ----------

  block() {
    const sel = getSelection();
    if (!sel.rangeCount) return null;
    let node = sel.anchorNode;
    if (!node || !this.doc.contains(node)) return null;
    if (node.nodeType === Node.TEXT_NODE) node = node.parentNode;
    return node.closest('li, p, h1, h2, h3, h4, h5, h6, pre, td, th, blockquote > *, div');
  }

  // Text of the current block from its start to the caret.
  textBeforeCaret(block) {
    const sel = getSelection();
    if (!sel.rangeCount || !block) return '';
    const range = document.createRange();
    range.setStart(block, 0);
    range.setEnd(sel.anchorNode, sel.anchorOffset);
    // Only the block's own text, not a nested list's.
    return range.toString();
  }

  // Deletes the first `n` characters of `block` (the typed Markdown prefix).
  deletePrefix(block, n) {
    if (n <= 0) return;
    const walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT);
    let left = n;
    let node;
    while (left > 0 && (node = walker.nextNode())) {
      const take = Math.min(left, node.textContent.length);
      node.textContent = node.textContent.slice(take);
      left -= take;
    }
    if (!block.textContent && !block.querySelector('br, img')) {
      block.appendChild(document.createElement('br'));
    }
    const range = document.createRange();
    const first = document.createTreeWalker(block, NodeFilter.SHOW_TEXT).nextNode();
    if (first) range.setStart(first, 0); else range.setStart(block, 0);
    range.collapse(true);
    getSelection().removeAllRanges();
    getSelection().addRange(range);
  }

  inside(tag) {
    const sel = getSelection();
    if (!sel.rangeCount) return null;
    let node = sel.anchorNode;
    if (!node || !this.doc.contains(node)) return null;
    if (node.nodeType === Node.TEXT_NODE) node = node.parentNode;
    return node.closest(tag);
  }

  placeCaret(node, atEnd) {
    const range = document.createRange();
    range.selectNodeContents(node);
    range.collapse(!atEnd);
    getSelection().removeAllRanges();
    getSelection().addRange(range);
  }

  // ---------- commands ----------

  command(cmd, arg) {
    if (this.readOnly) return;
    this.doc.focus();
    switch (cmd) {
      case 'h1': case 'h2': case 'h3': case 'p': {
        const current = this.block();
        const tag = current && current.tagName.toLowerCase();
        if (tag && tag === cmd && cmd !== 'p') {
          document.execCommand('formatBlock', false, 'p');
        } else {
          if (this.inside('li')) this.unlist();
          document.execCommand('formatBlock', false, cmd);
        }
        break;
      }
      case 'quote':
        if (this.inside('blockquote')) document.execCommand('outdent');
        else document.execCommand('formatBlock', false, 'blockquote');
        break;
      case 'code-block': {
        const pre = this.inside('pre');
        if (pre) {
          const p = document.createElement('p');
          p.textContent = pre.textContent;
          if (!p.textContent) p.innerHTML = '<br>';
          pre.replaceWith(p);
          this.placeCaret(p, true);
        } else {
          document.execCommand('formatBlock', false, 'pre');
        }
        break;
      }
      case 'bold': document.execCommand('bold'); break;
      case 'italic': document.execCommand('italic'); break;
      case 'strike': document.execCommand('strikeThrough'); break;
      case 'code': this.toggleInlineCode(); break;
      case 'ul': this.list('ul', false); break;
      case 'ol': this.list('ol', false); break;
      case 'task': this.list('ul', true); break;
      case 'hr': this.insertRule(); break;
      case 'link': this.host.editLink(); return;
      case 'image': this.host.pickImage(); return;
      case 'table': this.insertTable(); break;
      case 'indent': document.execCommand('indent'); break;
      case 'outdent': document.execCommand('outdent'); break;
      case 'undo': document.execCommand('undo'); break;
      case 'redo': document.execCommand('redo'); break;
    }
    this.changed();
  }

  list(kind, task) {
    const li = this.inside('li');
    const list = li && li.parentElement;
    const isTask = li && li.classList.contains('task');
    if (list && list.tagName.toLowerCase() === kind && isTask === task) {
      // Same list again: back to paragraphs.
      document.execCommand(kind === 'ul' ? 'insertUnorderedList' : 'insertOrderedList');
      return;
    }
    if (!list || list.tagName.toLowerCase() !== kind) {
      if (this.inside('h1, h2, h3, h4, h5, h6, pre, blockquote')) {
        document.execCommand('formatBlock', false, 'p');
      }
      document.execCommand(kind === 'ul' ? 'insertUnorderedList' : 'insertOrderedList');
    }
    const now = this.inside('li');
    if (!now) return;
    const items = now.parentElement.querySelectorAll(':scope > li');
    // Only the selected items become (or stop being) tasks.
    const sel = getSelection();
    for (const item of items) {
      if (!sel.containsNode(item, true)) continue;
      if (task) {
        item.classList.add('task');
        if (!item.dataset.checked) item.dataset.checked = 'false';
      } else {
        item.classList.remove('task');
        delete item.dataset.checked;
        if (!item.classList.length) item.removeAttribute('class');
      }
    }
  }

  unlist() {
    const li = this.inside('li');
    if (!li) return;
    const kind = li.parentElement.tagName === 'OL' ? 'insertOrderedList' : 'insertUnorderedList';
    document.execCommand(kind);
  }

  toggleInlineCode() {
    const code = this.inside('code');
    if (code && !code.closest('pre')) {
      code.replaceWith(...code.childNodes);
      return;
    }
    const sel = getSelection();
    if (!sel.rangeCount) return;
    const text = sel.toString();
    if (!text) {
      document.execCommand('insertHTML', false, '<code>\u200b</code>');
      return;
    }
    document.execCommand('insertHTML', false,
      `<code>${NotesMarkdown.escapeHtml(text.replace(/\n/g, ' '))}</code>\u200b`);
  }

  insertRule() {
    const block = this.block();
    const top = block && this.topLevel(block);
    const hr = document.createElement('hr');
    const p = document.createElement('p');
    p.innerHTML = '<br>';
    if (top && top.textContent.trim() === '' && top.tagName === 'P') {
      top.replaceWith(hr);
    } else if (top) {
      top.after(hr);
    } else {
      this.doc.appendChild(hr);
    }
    hr.after(p);
    this.placeCaret(p, false);
  }

  insertTable() {
    const block = this.block();
    const top = block && this.topLevel(block);
    const table = document.createElement('table');
    table.innerHTML = '<thead><tr><th><br></th><th><br></th></tr></thead>' +
      '<tbody><tr><td><br></td><td><br></td></tr><tr><td><br></td><td><br></td></tr></tbody>';
    const p = document.createElement('p');
    p.innerHTML = '<br>';
    if (top && top.tagName === 'P' && !top.textContent.trim()) top.replaceWith(table);
    else if (top) top.after(table);
    else this.doc.appendChild(table);
    table.after(p);
    this.placeCaret(table.querySelector('th'), false);
  }

  // Adds a row (after the caret's) or column to the table at the caret.
  tableAdd(what) {
    const cell = this.inside('td, th');
    if (!cell) return;
    const table = cell.closest('table');
    if (what === 'row') {
      const row = cell.closest('tr');
      const fresh = document.createElement('tr');
      for (let i = 0; i < row.children.length; i++) {
        fresh.appendChild(Object.assign(document.createElement('td'), {innerHTML: '<br>'}));
      }
      if (row.parentElement.tagName === 'THEAD') {
        table.tBodies[0] ? table.tBodies[0].prepend(fresh) : table.createTBody().appendChild(fresh);
      } else {
        row.after(fresh);
      }
      this.placeCaret(fresh.firstChild, false);
    } else {
      const index = [...cell.parentElement.children].indexOf(cell);
      for (const row of table.rows) {
        const tag = row.parentElement.tagName === 'THEAD' ? 'th' : 'td';
        const fresh = Object.assign(document.createElement(tag), {innerHTML: '<br>'});
        row.children[index].after(fresh);
      }
    }
    this.changed();
  }

  topLevel(node) {
    while (node && node.parentNode !== this.doc) node = node.parentNode;
    return node;
  }

  insertImages(rels) {
    const html = rels.map((rel) =>
      `<img alt="" data-src="${NotesMarkdown.escapeHtml(rel)}">`).join('');
    this.doc.focus();
    // Not inside code or front matter: in a new paragraph after it.
    const holder = this.inside('pre, .raw, table');
    if (holder) {
      const top = this.topLevel(holder);
      const p = Object.assign(document.createElement('p'), {innerHTML: '<br>'});
      top.after(p);
      this.placeCaret(p, false);
    }
    document.execCommand('insertHTML', false, html);
    this.host.loadImages(this.doc);
    this.changed();
  }

  setLink(href, text) {
    document.execCommand('createLink', false, href);
    if (text) {
      const a = this.inside('a');
      if (a && !a.textContent) a.textContent = text;
    }
    this.changed();
  }

  // ---------- typing ----------

  onBeforeInput(e) {
    if (this.readOnly) return;
    const type = e.inputType;

    // Inside a code block, Enter is a newline; Enter on an empty last line
    // leaves the block.
    const pre = this.inside('pre');
    if (pre && (type === 'insertParagraph' || type === 'insertLineBreak')) {
      e.preventDefault();
      this.codeNewline(pre);
      return;
    }

    const quote = this.inside('blockquote');
    if (quote && type === 'insertParagraph') {
      e.preventDefault();
      this.quoteNewline(quote);
      return;
    }

    if (type === 'insertText' && e.data === ' ') {
      const block = this.block();
      if (!block || block.closest('pre')) return;
      const before = this.textBeforeCaret(block);
      if (this.blockShortcut(block, before, e)) return;
    }

    if (type === 'insertParagraph') {
      const block = this.block();
      if (!block) return;
      const text = block.textContent;
      const before = this.textBeforeCaret(block);
      if (before !== text) return;
      // ``` or ```lang + Enter: a code block.
      const fence = text.match(/^```(\S*)$/);
      if (fence && block.tagName === 'P') {
        e.preventDefault();
        const pre = document.createElement('pre');
        if (fence[1]) pre.dataset.lang = fence[1];
        pre.innerHTML = '<code>\n</code>';
        block.replaceWith(pre);
        const range = document.createRange();
        range.setStart(pre.firstChild.firstChild, 0);
        range.collapse(true);
        getSelection().removeAllRanges();
        getSelection().addRange(range);
        this.changed();
        return;
      }
      // --- (macOS may make it an em dash) + Enter: a rule.
      if (/^(---|—-|—|\*\*\*|___)$/.test(text) && block.tagName === 'P') {
        e.preventDefault();
        const hr = document.createElement('hr');
        const p = Object.assign(document.createElement('p'), {innerHTML: '<br>'});
        block.replaceWith(hr);
        hr.after(p);
        this.placeCaret(p, false);
        this.changed();
        return;
      }
      // Leaving a heading starts a plain paragraph.
      if (/^H[1-6]$/.test(block.tagName) && before === text && text) {
        e.preventDefault();
        const p = Object.assign(document.createElement('p'), {innerHTML: '<br>'});
        block.after(p);
        this.placeCaret(p, false);
        this.changed();
      }
    }
  }

  // Enter in a code block: a newline (as text: Chrome would insert a <br>).
  // Enter on an empty last line leaves the block.
  codeNewline(pre) {
    const code = pre.querySelector('code') || pre;
    // Any <br>s (pasted, or from older edits) become newlines first.
    for (const br of code.querySelectorAll('br')) br.replaceWith('\n');
    const sel = getSelection();
    const range = sel.getRangeAt(0);
    range.deleteContents();
    const before = this.textBeforeCaret(code);
    const full = code.textContent;
    // A pre's last newline doesn't show; the text keeps one extra at the end.
    const after = full.slice(before.length);
    const lineEmpty = before === '' || before.endsWith('\n');
    if (lineEmpty && after.replace(/\n/g, '') === '' && before !== '') {
      code.textContent = before.replace(/\n$/, '');
      const p = Object.assign(document.createElement('p'), {innerHTML: '<br>'});
      pre.after(p);
      this.placeCaret(p, false);
      this.changed();
      return;
    }
    const nl = document.createTextNode('\n');
    range.insertNode(nl);
    if (!full.slice(before.length).length) nl.after(document.createTextNode('\n'));
    const caret = document.createRange();
    caret.setStartAfter(nl);
    caret.collapse(true);
    sel.removeAllRanges();
    sel.addRange(caret);
    this.changed();
  }

  // Enter in a quote: a new paragraph in the quote (Chrome would start a
  // second quote). Enter on an empty line leaves the quote.
  quoteNewline(quote) {
    // formatBlock makes <blockquote>text</blockquote>: give it a paragraph.
    const sel = getSelection();
    if (![...quote.children].some((c) => /^(P|H[1-6]|UL|OL|PRE)$/.test(c.tagName))) {
      const [node, offset] = [sel.anchorNode, sel.anchorOffset];
      const p = document.createElement('p');
      while (quote.firstChild) p.appendChild(quote.firstChild);
      quote.appendChild(p);
      // Moving the text dropped the caret to the quote's start.
      const back = document.createRange();
      if (node === quote) back.setStart(p, Math.min(offset, p.childNodes.length));
      else back.setStart(node, offset);
      back.collapse(true);
      sel.removeAllRanges();
      sel.addRange(back);
    }
    let line = sel.anchorNode;
    if (line.nodeType === Node.TEXT_NODE) line = line.parentNode;
    line = line.closest('blockquote > *') || quote.lastElementChild;
    if (line.tagName === 'UL' || line.tagName === 'OL') return;
    if (!line.textContent.replace(/\u200b/g, '').trim() && !line.querySelector('img')) {
      const p = Object.assign(document.createElement('p'), {innerHTML: '<br>'});
      // Lines after the empty one become a second quote.
      const rest = [];
      for (let n = line.nextElementSibling; n; n = n.nextElementSibling) rest.push(n);
      line.remove();
      quote.after(p);
      if (rest.length) {
        const second = document.createElement('blockquote');
        second.append(...rest);
        p.after(second);
      }
      if (!quote.firstElementChild) quote.remove();
      this.placeCaret(p, false);
      this.changed();
      return;
    }
    const range = sel.getRangeAt(0);
    range.deleteContents();
    const tail = document.createRange();
    tail.setStart(range.startContainer, range.startOffset);
    tail.setEndAfter(line.lastChild || line);
    const moved = tail.extractContents();
    const next = document.createElement(line.tagName === 'P' || /^H/.test(line.tagName) ? 'p' : line.tagName);
    next.appendChild(moved);
    if (!next.textContent && !next.querySelector('img')) next.innerHTML = '<br>';
    if (!line.textContent && !line.querySelector('img, br')) line.innerHTML = '<br>';
    line.after(next);
    this.placeCaret(next, false);
    this.changed();
  }

  // "# " "## " "- " "* " "1. " "[] " "- [ ] " "> " at the start of a
  // paragraph or list item.
  blockShortcut(block, before, e) {
    if (block.tagName !== 'P' && block.tagName !== 'LI') return false;
    const apply = (n, fn) => {
      e.preventDefault();
      this.deletePrefix(block, n);
      fn();
      this.changed();
      return true;
    };
    let m;
    if (block.tagName === 'P') {
      if ((m = before.match(/^(#{1,6})$/))) {
        return apply(m[0].length, () => document.execCommand('formatBlock', false, 'h' + m[1].length));
      }
      if (/^[-*+]$/.test(before)) return apply(1, () => this.list('ul', false));
      if ((m = before.match(/^(\d{1,9})[.)]$/))) {
        return apply(m[0].length, () => {
          this.list('ol', false);
          const ol = this.inside('ol');
          if (ol && m[1] !== '1') ol.setAttribute('start', m[1]);
        });
      }
      if (/^(-\s?)?\[[ xX]?\]$/.test(before)) {
        const checked = /x/i.test(before);
        return apply(before.length, () => {
          this.list('ul', true);
          const li = this.inside('li');
          if (li && checked) li.dataset.checked = 'true';
        });
      }
      if (before === '>') return apply(1, () => document.execCommand('formatBlock', false, 'blockquote'));
    }
    if (block.tagName === 'LI' && /^\[[ xX]?\]$/.test(before)) {
      const checked = /x/i.test(before);
      return apply(before.length, () => {
        block.classList.add('task');
        block.dataset.checked = String(checked);
      });
    }
    return false;
  }

  onInput(e) {
    if (this.readOnly) return;
    if (e.inputType === 'insertText' && e.data) this.inlineShortcut(e.data);
    if (e.inputType === 'insertParagraph') {
      // A new item after a checked task starts unchecked.
      const li = this.inside('li');
      if (li && li.classList.contains('task') && !li.textContent.trim()) {
        li.dataset.checked = 'false';
      }
    }
    this.changed();
  }

  // **x** *x* _x_ `x` ~~x~~ just typed: format it.
  inlineShortcut(typed) {
    if (!'*_`~'.includes(typed)) return;
    const sel = getSelection();
    const node = sel.anchorNode;
    if (!node || node.nodeType !== Node.TEXT_NODE || node.parentNode.closest('code, pre')) return;
    const text = node.textContent.slice(0, sel.anchorOffset);
    const patterns = [
      [/(^|[^*])\*\*([^*\s](?:[^*]*[^*\s])?)\*\*$/, 'strong', 2],
      [/(^|[^~])~~([^~\s](?:[^~]*[^~\s])?)~~$/, 'del', 2],
      [/(^|[^`])`([^`]+)`$/, 'code', 1],
      [/(^|[^*\w])\*([^*\s](?:[^*]*[^*\s])?)\*$/, 'em', 1],
      [/(^|[^_\w])_([^_\s](?:[^_]*[^_\s])?)_$/, 'em', 1],
    ];
    for (const [re, tag, len] of patterns) {
      const m = text.match(re);
      if (!m) continue;
      const start = m.index + m[1].length;
      const end = sel.anchorOffset;
      const range = document.createRange();
      range.setStart(node, start);
      range.setEnd(node, end);
      const el = document.createElement(tag);
      el.textContent = m[2];
      range.deleteContents();
      range.insertNode(el);
      // Continue typing after it, unformatted.
      const after = document.createTextNode('\u200b');
      el.after(after);
      const caret = document.createRange();
      caret.setStart(after, 1);
      caret.collapse(true);
      sel.removeAllRanges();
      sel.addRange(caret);
      void len;
      return;
    }
  }

  onKeyDown(e) {
    const mod = e.metaKey || e.ctrlKey;
    const key = e.key.toLowerCase();
    if (mod && !e.altKey) {
      const map = {b: 'bold', i: 'italic', e: 'code', k: 'link'};
      if (!e.shiftKey && map[key]) { e.preventDefault(); this.command(map[key]); return; }
      if (e.shiftKey && key === 'x') { e.preventDefault(); this.command('strike'); return; }
      if (e.shiftKey && key === '7') { e.preventDefault(); this.command('ol'); return; }
      if (e.shiftKey && key === '8') { e.preventDefault(); this.command('ul'); return; }
      if (e.shiftKey && key === '9') { e.preventDefault(); this.command('task'); return; }
      if (e.altKey === false && /^[0-3]$/.test(key) && e.shiftKey === false && e.ctrlKey === false) {
        e.preventDefault();
        this.command(key === '0' ? 'p' : 'h' + key);
        return;
      }
      if (key === 'enter') {
        // ⌘⏎ checks or unchecks a task.
        const li = this.inside('li.task');
        if (li) {
          e.preventDefault();
          li.dataset.checked = String(li.dataset.checked !== 'true');
          this.changed();
        }
        return;
      }
    }
    if (e.key === 'Tab' && !mod) {
      if (this.inside('li')) {
        e.preventDefault();
        this.command(e.shiftKey ? 'outdent' : 'indent');
        return;
      }
      const cell = this.inside('td, th');
      if (cell) {
        e.preventDefault();
        const cells = [...cell.closest('table').querySelectorAll('th, td')];
        const next = cells[cells.indexOf(cell) + (e.shiftKey ? -1 : 1)];
        if (next) this.placeCaret(next, true);
        else if (!e.shiftKey) this.tableAdd('row');
        return;
      }
      if (this.inside('pre')) {
        e.preventDefault();
        document.execCommand('insertText', false, '  ');
        return;
      }
    }
    // Backspace at the start of a heading/quote/code block: back to a paragraph.
    if (e.key === 'Backspace' && !mod) {
      const block = this.block();
      const sel = getSelection();
      if (block && sel.isCollapsed && this.textBeforeCaret(block) === '' &&
          /^(H[1-6]|PRE)$/.test(block.tagName)) {
        e.preventDefault();
        const p = document.createElement('p');
        p.innerHTML = block.innerHTML.replace(/^<code>|<\/code>$/g, '') || '<br>';
        if (block.tagName === 'PRE') p.textContent = block.textContent || '';
        if (!p.textContent) p.innerHTML = '<br>';
        block.replaceWith(p);
        this.placeCaret(p, false);
        this.changed();
        return;
      }
      const li = this.inside('li.task');
      if (li && sel.isCollapsed && this.textBeforeCaret(li) === '') {
        e.preventDefault();
        li.classList.remove('task');
        delete li.dataset.checked;
        if (!li.classList.length) li.removeAttribute('class');
        this.changed();
      }
    }
  }

  onClick(e) {
    // The checkbox is the li's ::before, left of the text.
    const li = e.target.closest && e.target.closest('li.task');
    if (li && e.target === li) {
      const rect = li.getBoundingClientRect();
      if (e.clientX < rect.left + 4 && !this.readOnly) {
        li.dataset.checked = String(li.dataset.checked !== 'true');
        this.changed();
        e.preventDefault();
        return;
      }
    }
    const a = e.target.closest && e.target.closest('a[href]');
    if (a && (e.metaKey || e.ctrlKey || this.readOnly)) {
      e.preventDefault();
      this.host.openLink(a.getAttribute('href'));
    }
  }

  // ---------- paste & drop ----------

  async onPaste(e) {
    if (this.readOnly) return;
    const data = e.clipboardData;
    const files = [...data.files].filter((f) => f.type.startsWith('image/'));
    if (files.length) {
      e.preventDefault();
      const rels = await this.host.saveImages(files);
      if (rels.length) this.insertImages(rels);
      return;
    }
    if (this.inside('pre')) {
      e.preventDefault();
      document.execCommand('insertText', false, data.getData('text/plain'));
      return;
    }
    const html = data.getData('text/html');
    const text = data.getData('text/plain');
    e.preventDefault();
    let md;
    if (html) {
      // Clean through Markdown: whatever the web page had becomes the same
      // blocks the editor makes itself.
      const tpl = document.createElement('template');
      tpl.innerHTML = html;
      for (const bad of tpl.content.querySelectorAll('script, style, meta, link, title, noscript, iframe, object, svg, button, input, select, textarea, form')) {
        bad.remove();
      }
      this.boldFromStyle(tpl.content);
      const box = document.createElement('div');
      box.appendChild(tpl.content);
      md = NotesMarkdown.toMarkdown(box);
    } else {
      md = text;
    }
    if (!md.trim()) return;
    // A single line of plain text: just text, so it merges into the line.
    if (!html && !/\n/.test(text.trim()) && !/^(#{1,6} |[-*+] |\d+[.)] |> |```)/.test(text)) {
      document.execCommand('insertText', false, text);
      return;
    }
    const rendered = NotesMarkdown.toHtml(md);
    const single = rendered.match(/^<p>([\s\S]*)<\/p>$/);
    // Several blocks pasted inside a list, heading or table: after it.
    const sel = getSelection();
    if (!single && sel.anchorNode === this.doc) {
      const p = Object.assign(document.createElement('p'), {innerHTML: '<br>'});
      this.doc.insertBefore(p, this.doc.childNodes[sel.anchorOffset] || null);
      this.placeCaret(p, false);
    } else if (!single && this.inside('li, h1, h2, h3, h4, h5, h6, td, th, pre, .raw')) {
      const top = this.topLevel(this.block());
      const p = Object.assign(document.createElement('p'), {innerHTML: '<br>'});
      top.after(p);
      this.placeCaret(p, false);
    }
    document.execCommand('insertHTML', false, single ? single[1] : rendered);
    this.host.loadImages(this.doc);
    this.changed();
  }

  // Google Docs and others mark bold/italic with styles, not tags.
  boldFromStyle(root) {
    for (const el of root.querySelectorAll('[style]')) {
      const s = el.getAttribute('style');
      let wrapTag = null;
      if (/font-weight:\s*(bold|[6-9]00)/.test(s) && !el.closest('h1,h2,h3,h4,h5,h6,b,strong')) wrapTag = 'strong';
      else if (/font-style:\s*italic/.test(s)) wrapTag = 'em';
      if (wrapTag && el.tagName === 'SPAN') {
        const w = document.createElement(wrapTag);
        while (el.firstChild) w.appendChild(el.firstChild);
        el.appendChild(w);
      }
    }
  }

  async onDrop(e) {
    if (this.readOnly) return;
    const files = [...(e.dataTransfer?.files || [])].filter((f) => f.type.startsWith('image/'));
    if (!files.length) return;
    e.preventDefault();
    const pos = document.caretPositionFromPoint
      ? document.caretPositionFromPoint(e.clientX, e.clientY) : null;
    if (pos) {
      const range = document.createRange();
      range.setStart(pos.offsetNode, pos.offset);
      range.collapse(true);
      getSelection().removeAllRanges();
      getSelection().addRange(range);
    }
    const rels = await this.host.saveImages(files);
    if (rels.length) this.insertImages(rels);
  }

  // ---------- toolbar state ----------

  updateToolbar() {
    if (!this.toolbar) return;
    const sel = getSelection();
    const inDoc = sel.rangeCount && this.doc.contains(sel.anchorNode);
    const state = (cmd) => {
      if (!inDoc) return false;
      switch (cmd) {
        case 'bold': return document.queryCommandState('bold');
        case 'italic': return document.queryCommandState('italic');
        case 'strike': return document.queryCommandState('strikeThrough');
        case 'code': return !!this.inside('code') && !this.inside('pre');
        case 'h1': case 'h2': case 'h3': return !!this.inside(cmd);
        case 'quote': return !!this.inside('blockquote');
        case 'code-block': return !!this.inside('pre');
        case 'ul': { const li = this.inside('li'); return !!li && li.parentElement.tagName === 'UL' && !li.classList.contains('task'); }
        case 'ol': { const li = this.inside('li'); return !!li && li.parentElement.tagName === 'OL'; }
        case 'task': return !!this.inside('li.task');
        case 'link': return !!this.inside('a');
        default: return false;
      }
    };
    for (const b of this.toolbar.querySelectorAll('button[data-cmd]')) {
      b.classList.toggle('on', state(b.dataset.cmd));
      b.disabled = this.readOnly;
    }
  }
}
