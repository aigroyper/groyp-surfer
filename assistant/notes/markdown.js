// Parallax Notes: Markdown <-> editor HTML.
//
// toHtml(md) renders a note for the editor (and for print/export).
// toMarkdown(root) writes the editor's DOM back as Markdown.
//
// Each top-level block remembers the Markdown it came from (data-md on the
// element is too easy to lose in contenteditable, so a WeakMap keyed by the
// element holds {md, html}); a block whose HTML hasn't changed is written back
// byte for byte, so opening and saving a note never reformats what you
// didn't touch.
//
// Supported: ATX headings, paragraphs, line breaks (a newline inside a
// paragraph is a line break, like Obsidian), **bold**, *italic*, ~~strike~~,
// `code`, [links](url), <autolinks>, bare URLs, ![images](path), - / * / +
// and 1. lists (nested), - [ ] tasks, > quotes, ``` fences, --- rules, GFM
// pipe tables. Front matter and raw HTML blocks are kept as-is and shown as
// read-only source.
'use strict';

const NotesMarkdown = (() => {
  // ---------- helpers ----------

  function escapeHtml(text) {
    return text.replace(/&/g, '&amp;').replace(/</g, '&lt;')
      .replace(/>/g, '&gt;').replace(/"/g, '&quot;');
  }

  // Only these become real links; anything else (javascript:, data:, ...)
  // stays plain text. Relative paths are fine: they point at other notes.
  function safeHref(href) {
    const h = href.trim();
    if (/^(https?:|mailto:)/i.test(h)) return h;
    if (/^[a-z][a-z0-9+.-]*:/i.test(h)) return null;
    return h;
  }
  function safeImageSrc(src) {
    const s = src.trim();
    if (/^https:/i.test(s)) return s;
    if (/^[a-z][a-z0-9+.-]*:/i.test(s)) return null;
    return s;
  }

  // ---------- inline: Markdown -> HTML ----------

  const PUNCT = '!"#$%&\'()*+,-./:;<=>?@[\\]^_`{|}~';

  // Index of the closing `delim` for an opener at `from`, skipping code spans
  // and escapes; -1 if none. The closer must not follow whitespace.
  function findCloser(src, from, delim) {
    for (let j = from; j < src.length; j++) {
      const c = src[j];
      if (c === '\\') { j++; continue; }
      if (c === '`') {
        const run = src.slice(j).match(/^`+/)[0];
        const end = src.indexOf(run, j + run.length);
        if (end > 0) { j = end + run.length - 1; continue; }
      }
      if (src.startsWith(delim, j) && j > from && !/\s/.test(src[j - 1])) {
        // For single * or _, don't stop on the first half of a double.
        if (delim.length === 1 && src[j + 1] === delim) { j++; continue; }
        if (delim === '_' && /\w/.test(src[j + 1] || '')) continue;
        return j;
      }
    }
    return -1;
  }

  // [label](dest "title") starting at src[i] === '['. Returns
  // {label, dest, title, end} or null.
  function parseLink(src, i) {
    let depth = 0, j = i;
    for (; j < src.length; j++) {
      if (src[j] === '\\') { j++; continue; }
      if (src[j] === '[') depth++;
      else if (src[j] === ']' && --depth === 0) break;
    }
    if (j >= src.length || src[j + 1] !== '(') return null;
    const label = src.slice(i + 1, j);
    let k = j + 2, dest = '', title = '';
    if (src[k] === '<') {
      const close = src.indexOf('>', k);
      if (close < 0) return null;
      dest = src.slice(k + 1, close);
      k = close + 1;
    } else {
      let parens = 0;
      const start = k;
      for (; k < src.length; k++) {
        const c = src[k];
        if (c === '\\') { k++; continue; }
        if (c === '(') parens++;
        else if (c === ')') { if (parens === 0) break; parens--; }
        else if (/\s/.test(c)) break;
      }
      dest = src.slice(start, k);
    }
    const rest = src.slice(k).match(/^\s+("([^"]*)"|'([^']*)')/);
    if (rest) { title = rest[2] ?? rest[3]; k += rest[0].length; }
    while (src[k] === ' ') k++;
    if (src[k] !== ')') return null;
    return {label, dest, title, end: k + 1};
  }

  function inline(src) {
    let out = '';
    let i = 0;
    while (i < src.length) {
      const c = src[i];
      const rest = src.slice(i);

      if (c === '\\' && i + 1 < src.length && PUNCT.includes(src[i + 1])) {
        out += escapeHtml(src[i + 1]);
        i += 2;
        continue;
      }
      if (c === '`') {
        const run = rest.match(/^`+/)[0];
        const end = src.indexOf(run, i + run.length);
        if (end > 0 && src[end + run.length] !== '`') {
          let code = src.slice(i + run.length, end);
          if (/^ .*[^ ].* $/.test(code)) code = code.slice(1, -1);
          out += `<code>${escapeHtml(code)}</code>`;
          i = end + run.length;
          continue;
        }
        out += escapeHtml(run);
        i += run.length;
        continue;
      }
      if (c === '!' && src[i + 1] === '[') {
        const link = parseLink(src, i + 1);
        if (link) {
          const safe = safeImageSrc(link.dest);
          if (safe !== null) {
            out += `<img alt="${escapeHtml(link.label)}" data-src="${escapeHtml(link.dest)}"` +
              (link.title ? ` title="${escapeHtml(link.title)}"` : '') + '>';
            i = link.end;
            continue;
          }
        }
      }
      if (c === '[') {
        const link = parseLink(src, i);
        if (link) {
          const href = safeHref(link.dest);
          const label = inline(link.label);
          out += href === null ? label :
            `<a href="${escapeHtml(href)}"` +
            (link.title ? ` title="${escapeHtml(link.title)}"` : '') + `>${label}</a>`;
          i = link.end;
          continue;
        }
      }
      if (c === '<') {
        const auto = rest.match(/^<((?:https?:\/\/|mailto:)[^\s<>]+)>/i);
        if (auto) {
          out += `<a href="${escapeHtml(auto[1])}">${escapeHtml(auto[1])}</a>`;
          i += auto[0].length;
          continue;
        }
      }
      if ((c === 'h' || c === 'H') && (i === 0 || /[\s(]/.test(src[i - 1]))) {
        const bare = rest.match(/^https?:\/\/[^\s<]*[^\s<.,;:!?'")\]]/i);
        if (bare) {
          out += `<a href="${escapeHtml(bare[0])}">${escapeHtml(bare[0])}</a>`;
          i += bare[0].length;
          continue;
        }
      }
      // ** __ ~~ then * _
      let matched = false;
      for (const [delim, tag] of [['**', 'strong'], ['__', 'strong'], ['~~', 'del'],
                                  ['*', 'em'], ['_', 'em']]) {
        if (!rest.startsWith(delim)) continue;
        const after = src[i + delim.length];
        if (!after || /\s/.test(after)) continue;
        // _ inside a word (snake_case) is just a character.
        if (delim[0] === '_' && i > 0 && /\w/.test(src[i - 1])) continue;
        const close = findCloser(src, i + delim.length, delim);
        if (close < 0) continue;
        out += `<${tag}>${inline(src.slice(i + delim.length, close))}</${tag}>`;
        i = close + delim.length;
        matched = true;
        break;
      }
      if (matched) continue;
      out += escapeHtml(c);
      i++;
    }
    return out;
  }

  // Paragraph text: inline, with each newline a <br>. A trailing backslash
  // or two spaces (CommonMark hard breaks) are dropped from the line.
  function inlineLines(lines) {
    return lines.map((l) => inline(l.replace(/(\\| {2,})$/, ''))).join('<br>');
  }

  // ---------- blocks: Markdown -> HTML ----------

  const RE = {
    blank: /^\s*$/,
    heading: /^ {0,3}(#{1,6})(?:[ \t]+(.*?))?(?:[ \t]+#+)?[ \t]*$/,
    fence: /^ {0,3}(`{3,}|~{3,})\s*([^`\s]*)[^`]*$/,
    hr: /^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$/,
    quote: /^ {0,3}> ?/,
    list: /^( *)([-*+]|\d{1,9}[.)])([ \t]+|$)/,
    task: /^\[([ xX])\](?:[ \t]+|$)/,
    tableSep: /^ *\|? *:?-{1,}:? *(\| *:?-{1,}:? *)*\|? *$/,
    html: /^ {0,3}<(\/?[a-zA-Z][\w-]*|!--)/,
  };

  function splitRow(line) {
    let s = line.trim();
    if (s.startsWith('|')) s = s.slice(1);
    if (s.endsWith('|') && !s.endsWith('\\|')) s = s.slice(0, -1);
    const cells = [];
    let cur = '';
    for (let i = 0; i < s.length; i++) {
      if (s[i] === '\\' && s[i + 1] === '|') { cur += '|'; i++; continue; }
      if (s[i] === '|') { cells.push(cur.trim()); cur = ''; continue; }
      cur += s[i];
    }
    cells.push(cur.trim());
    return cells;
  }

  // Parses `lines` into blocks: [{md, html}].
  function blocks(lines) {
    const out = [];
    let i = 0;
    const push = (start, end, html) => {
      out.push({md: lines.slice(start, end).join('\n'), html});
    };

    // Front matter, only at the very top of the file.
    if (lines[0] === '---') {
      const end = lines.indexOf('---', 1);
      const end2 = lines.indexOf('...', 1);
      const close = end > 0 ? end : end2;
      if (close > 0) {
        push(0, close + 1, rawBlock(lines.slice(0, close + 1).join('\n'), 'Front matter'));
        i = close + 1;
      }
    }

    while (i < lines.length) {
      const line = lines[i];
      if (RE.blank.test(line)) { i++; continue; }
      const start = i;
      let m;

      if ((m = line.match(RE.fence))) {
        const fence = m[1];
        const lang = m[2] || '';
        const indent = line.match(/^ */)[0].length;
        const body = [];
        i++;
        while (i < lines.length) {
          const l = lines[i];
          if (new RegExp('^ {0,3}' + fence[0] + '{' + fence.length + ',}\\s*$').test(l)) { i++; break; }
          body.push(l.replace(new RegExp('^ {0,' + indent + '}'), ''));
          i++;
        }
        push(start, i, `<pre${lang ? ` data-lang="${escapeHtml(lang)}"` : ''}><code>` +
          `${escapeHtml(body.join('\n'))}${body.length ? '' : ''}</code></pre>`);
        continue;
      }
      if ((m = line.match(RE.heading))) {
        const n = m[1].length;
        push(start, i + 1, `<h${n}>${inline(m[2] || '')}</h${n}>`);
        i++;
        continue;
      }
      if (RE.hr.test(line)) {
        push(start, i + 1, '<hr>');
        i++;
        continue;
      }
      if (RE.quote.test(line)) {
        const inner = [];
        while (i < lines.length && !RE.blank.test(lines[i]) &&
               (RE.quote.test(lines[i]) || inner.length)) {
          if (!RE.quote.test(lines[i]) && startsBlock(lines[i])) break;
          inner.push(lines[i].replace(RE.quote, ''));
          i++;
        }
        // Blank lines inside a quote are written as a lone ">".
        while (i < lines.length && /^ {0,3}>\s*$/.test(lines[i]) &&
               i + 1 < lines.length && RE.quote.test(lines[i + 1])) {
          inner.push('');
          i++;
          while (i < lines.length && RE.quote.test(lines[i])) {
            inner.push(lines[i].replace(RE.quote, ''));
            i++;
          }
        }
        const html = blocks(inner).map((b) => b.html).join('');
        push(start, i, `<blockquote>${html || '<p><br></p>'}</blockquote>`);
        continue;
      }
      if (RE.list.test(line)) {
        // One block per run of the same kind (bullets or numbers) at the
        // list's own indent, so each block is one <ul>/<ol>.
        const end = listEnd(lines, i);
        const indent = line.match(RE.list)[1].length;
        const kind = (l) => /\d/.test(l.match(RE.list)[2]);
        const first = kind(line);
        let j = i + 1;
        for (; j < end; j++) {
          const m2 = lines[j].match(RE.list);
          if (m2 && m2[1].length <= indent && kind(lines[j]) !== first) break;
        }
        let k = j;
        while (k > i && RE.blank.test(lines[k - 1])) k--;
        push(start, k, listHtml(lines.slice(i, k)));
        i = j;
        continue;
      }
      if (line.includes('|') && i + 1 < lines.length && RE.tableSep.test(lines[i + 1]) &&
          lines[i + 1].includes('-')) {
        const head = splitRow(line);
        const aligns = splitRow(lines[i + 1]).map((c) =>
          c.startsWith(':') && c.endsWith(':') ? 'center' : c.endsWith(':') ? 'right' :
          c.startsWith(':') ? 'left' : '');
        i += 2;
        const rows = [];
        while (i < lines.length && !RE.blank.test(lines[i]) && lines[i].includes('|')) {
          rows.push(splitRow(lines[i]));
          i++;
        }
        const cell = (tag, text, k) =>
          `<${tag}${aligns[k] ? ` data-align="${aligns[k]}" style="text-align:${aligns[k]}"` : ''}>` +
          `${inline(text || '') || '<br>'}</${tag}>`;
        const html = '<table><thead><tr>' + head.map((c, k) => cell('th', c, k)).join('') +
          '</tr></thead><tbody>' +
          rows.map((r) => '<tr>' + head.map((_, k) => cell('td', r[k], k)).join('') + '</tr>').join('') +
          '</tbody></table>';
        push(start, i, html);
        continue;
      }
      if (RE.html.test(line)) {
        while (i < lines.length && !RE.blank.test(lines[i])) i++;
        push(start, i, rawBlock(lines.slice(start, i).join('\n'), 'HTML'));
        continue;
      }
      // Paragraph.
      const para = [];
      while (i < lines.length && !RE.blank.test(lines[i]) &&
             (para.length === 0 || !startsBlock(lines[i]))) {
        para.push(lines[i].replace(/^ {0,3}/, ''));
        i++;
      }
      push(start, i, `<p>${inlineLines(para) || '<br>'}</p>`);
    }
    return out;
  }

  function startsBlock(line) {
    return RE.heading.test(line) || RE.fence.test(line) || RE.hr.test(line) ||
      RE.quote.test(line) || RE.list.test(line) || RE.html.test(line);
  }

  function rawBlock(md, label) {
    return `<div class="raw" contenteditable="false" data-label="${escapeHtml(label)}">` +
      `<pre>${escapeHtml(md)}</pre></div>`;
  }

  // End (exclusive) of the list starting at lines[i]: runs until a blank line
  // followed by something that isn't indented or another item, or a line
  // that starts a different block at column 0.
  function listEnd(lines, i) {
    let j = i + 1;
    while (j < lines.length) {
      const l = lines[j];
      if (RE.blank.test(l)) {
        const next = lines[j + 1];
        if (next !== undefined && (RE.list.test(next) || /^\s{2,}\S/.test(next))) { j++; continue; }
        break;
      }
      if (!/^\s/.test(l) && !RE.list.test(l) &&
          (RE.heading.test(l) || RE.fence.test(l) || RE.quote.test(l) ||
           RE.hr.test(l) || RE.html.test(l))) break;
      j++;
    }
    // Don't swallow trailing blank lines.
    while (j > i && RE.blank.test(lines[j - 1])) j--;
    return j;
  }

  // Builds nested <ul>/<ol> from list lines.
  function listHtml(lines) {
    // Items: {indent, ordered, start, task, checked, text[], children lines[]}
    const root = {children: []};
    const stack = [{indent: -1, node: root, contentIndent: 0}];
    let current = null;
    for (const raw of lines) {
      const m = raw.match(RE.list);
      const indent = m ? m[1].length : raw.match(/^ */)[0].length;
      if (m) {
        while (stack.length > 1 && indent < stack[stack.length - 1].contentIndent &&
               indent <= stack[stack.length - 1].indent) {
          stack.pop();
        }
        // Deeper than the current item's content: a child of it.
        if (current && indent >= current.contentIndent) {
          stack.push({indent, node: current, contentIndent: indent + m[2].length + 1});
        }
        while (stack.length > 1 && indent <= stack[stack.length - 1].indent - 0 &&
               stack[stack.length - 1].node !== root &&
               indent < stack[stack.length - 1].indent) {
          stack.pop();
        }
        let text = raw.slice(m[0].length);
        const ordered = /\d/.test(m[2]);
        const item = {
          indent, ordered, start: ordered ? parseInt(m[2], 10) : 1,
          marker: m[2], task: false, checked: false, text: [], children: [],
          contentIndent: indent + m[2].length + Math.max(1, m[3].length || 1),
        };
        const t = text.match(RE.task);
        if (t) {
          item.task = true;
          item.checked = t[1] !== ' ';
          text = text.slice(t[0].length);
        }
        item.text.push(text);
        stack[stack.length - 1].node.children.push(item);
        current = item;
      } else if (current) {
        if (RE.blank.test(raw)) continue;
        current.text.push(raw.trim());
      }
    }
    return renderItems(root.children);
  }

  function renderItems(items) {
    let html = '';
    let k = 0;
    while (k < items.length) {
      const ordered = items[k].ordered;
      const start = items[k].start;
      let group = '';
      while (k < items.length && items[k].ordered === ordered) {
        const it = items[k];
        const attrs = it.task ? ` class="task" data-checked="${it.checked}"` : '';
        group += `<li${attrs}>${inlineLines(it.text) || '<br>'}${renderItems(it.children)}</li>`;
        k++;
      }
      html += ordered ? `<ol${start !== 1 ? ` start="${start}"` : ''}>${group}</ol>` : `<ul>${group}</ul>`;
    }
    return html;
  }

  // ---------- public: Markdown -> HTML / DOM ----------

  const sources = new WeakMap();

  // outerHTML without the things the editor adds that aren't edits: image
  // src (filled in after loading) and the find highlight.
  function canon(el) {
    if (!el.querySelector('img[data-src][src]') &&
        !(el.matches('img[data-src][src]'))) {
      return el.outerHTML;
    }
    const copy = el.cloneNode(true);
    for (const img of copy.querySelectorAll('img[data-src]')) img.removeAttribute('src');
    if (copy.matches('img[data-src]')) copy.removeAttribute('src');
    return copy.outerHTML;
  }

  function parse(md) {
    const text = md.replace(/\r\n?/g, '\n').replace(/^\uFEFF/, '');
    return blocks(text.split('\n'));
  }

  // HTML string, for print and export.
  function toHtml(md) {
    return parse(md).map((b) => b.html).join('\n');
  }

  // Fills `root` with the note, remembering each block's source.
  function render(root, md) {
    root.textContent = '';
    for (const b of parse(md)) {
      const tpl = document.createElement('template');
      tpl.innerHTML = b.html;
      const el = tpl.content.firstElementChild;
      if (!el) continue;
      root.appendChild(el);
      sources.set(el, {md: b.md, html: canon(el)});
    }
    if (!root.firstElementChild) root.innerHTML = '<p><br></p>';
  }

  // ---------- DOM -> Markdown ----------

  function escapeText(text, atLineStart) {
    // \u200b: the editor's caret anchor after inline formatting.
    let s = text.replace(/\u00a0/g, ' ').replace(/\u200b/g, '')
      .replace(/\\/g, '\\\\')
      .replace(/([*`[]|~~)/g, '\\$1')
      .replace(/(^|[^\w])_|_(?=[^\w]|$)/g, (m) => m.replace('_', '\\_'))
      .replace(/<(?=[a-zA-Z/!])/g, '\\<');
    if (atLineStart) {
      s = s.replace(/^(\s*)(#{1,6}(?:\s|$)|>|[-+](?=\s)|\d+(?=[.)]\s))/, '$1\\$2');
    }
    return s;
  }

  // Wraps `inner` in `mark` with any leading/trailing spaces moved outside,
  // since "** bold**" isn't bold in Markdown.
  function wrap(inner, mark, close = mark) {
    const m = inner.match(/^(\s*)([\s\S]*?)(\s*)$/);
    if (!m[2]) return inner;
    return m[1] + mark + m[2] + close + m[3];
  }

  function codeSpan(text) {
    const runs = text.match(/`+/g) || [];
    const n = runs.reduce((a, r) => Math.max(a, r.length), 0) + 1;
    const fence = '`'.repeat(n);
    const pad = /^`|`$/.test(text) || /^ .* $/.test(text) ? ' ' : '';
    return fence + pad + text + pad + fence;
  }

  // Inline Markdown for `node`'s children. Newlines come from <br>.
  function inlineMd(node, state = {lineStart: true}) {
    let out = '';
    for (const child of node.childNodes) {
      if (child.nodeType === Node.TEXT_NODE) {
        const t = child.textContent.replace(/\n/g, ' ');
        out += escapeText(t, state.lineStart && !out.trim());
        if (t) state.lineStart = false;
        continue;
      }
      if (child.nodeType !== Node.ELEMENT_NODE) continue;
      const el = child;
      const tag = el.tagName;
      if (el.classList.contains('find-mark')) { out += inlineMd(el, state); continue; }
      switch (tag) {
        case 'BR':
          // A trailing <br> is the editor's placeholder for an empty line.
          if (el.nextSibling || el.previousSibling) {
            if (el.nextSibling) { out += '\n'; state.lineStart = true; }
          }
          break;
        case 'STRONG': case 'B':
          out += wrap(inlineMd(el, state), '**');
          break;
        case 'EM': case 'I':
          out += wrap(inlineMd(el, state), '*');
          break;
        case 'DEL': case 'S': case 'STRIKE':
          out += wrap(inlineMd(el, state), '~~');
          break;
        case 'CODE':
          out += codeSpan(el.textContent.replace(/\u00a0/g, ' ').replace(/\u200b/g, ''));
          state.lineStart = false;
          break;
        case 'A': {
          const href = el.getAttribute('href') || '';
          const text = inlineMd(el, state);
          if (!href) { out += text; break; }
          if (text === href.replace(/([*`[\]])/g, '\\$1') && /^(https?:|mailto:)/i.test(href) &&
              !el.title) {
            out += href === el.textContent && /^https?:/.test(href) ? href : `<${href}>`;
          } else {
            const dest = /[\s()<>]/.test(href) ? `<${href}>` : href;
            out += `[${text}](${dest}${el.title ? ` "${el.title.replace(/"/g, '\\"')}"` : ''})`;
          }
          break;
        }
        case 'IMG': {
          const src = el.dataset.src || el.getAttribute('src') || '';
          if (!src || src.startsWith('data:') || src.startsWith('blob:')) break;
          const dest = /[\s()<>]/.test(src) ? `<${src}>` : src;
          const alt = (el.getAttribute('alt') || '').replace(/([[\]])/g, '\\$1');
          out += `![${alt}](${dest}${el.title ? ` "${el.title.replace(/"/g, '\\"')}"` : ''})`;
          state.lineStart = false;
          break;
        }
        case 'UL': case 'OL': case 'TABLE': case 'PRE': case 'BLOCKQUOTE':
        case 'H1': case 'H2': case 'H3': case 'H4': case 'H5': case 'H6':
        case 'P': case 'DIV': case 'LI':
          // A block inside inline content (pasted or from contenteditable):
          // its text on its own line.
          if (out && !out.endsWith('\n')) out += '\n';
          state.lineStart = true;
          out += inlineMd(el, state);
          break;
        default:
          out += inlineMd(el, state);
      }
    }
    return out;
  }

  function listMd(list, depth = '') {
    const lines = [];
    const ordered = list.tagName === 'OL';
    let n = ordered ? parseInt(list.getAttribute('start') || '1', 10) || 1 : 1;
    let lastIndent = depth + '  ';
    for (const child of list.children) {
      // Chrome's indent command nests a list directly inside the list.
      if (child.tagName === 'UL' || child.tagName === 'OL') {
        lines.push(listMd(child, lastIndent));
        continue;
      }
      if (child.tagName !== 'LI') continue;
      const marker = ordered ? `${n++}.` : '-';
      const indent = depth + ' '.repeat(marker.length + 1);
      lastIndent = indent;
      let task = '';
      if (child.classList.contains('task')) {
        task = child.dataset.checked === 'true' ? '[x] ' : '[ ] ';
      }
      // The item's own text: everything except nested lists.
      const own = document.createElement('div');
      const nested = [];
      for (const n2 of child.childNodes) {
        if (n2.nodeType === Node.ELEMENT_NODE && (n2.tagName === 'UL' || n2.tagName === 'OL')) {
          nested.push(n2);
        } else {
          own.appendChild(n2.cloneNode(true));
        }
      }
      const text = inlineMd(own).replace(/\n+$/, '').replace(/\n/g, '\n' + indent);
      lines.push(`${depth}${marker} ${task}${text}`.replace(/\s+$/, ''));
      for (const sub of nested) lines.push(listMd(sub, indent));
    }
    return lines.join('\n');
  }

  function tableMd(table) {
    const rows = [...table.querySelectorAll('tr')];
    if (!rows.length) return '';
    const cell = (c) => inlineMd(c).replace(/\n/g, '<br>').replace(/\|/g, '\\|').trim();
    const head = [...rows[0].children];
    const lines = ['| ' + head.map(cell).join(' | ') + ' |'];
    lines.push('| ' + head.map((c) => {
      const a = c.dataset.align || c.style.textAlign;
      return a === 'center' ? ':---:' : a === 'right' ? '---:' : a === 'left' ? ':---' : '---';
    }).join(' | ') + ' |');
    for (const row of rows.slice(1)) {
      const cells = [...row.children].map(cell);
      while (cells.length < head.length) cells.push('');
      lines.push('| ' + cells.slice(0, head.length).join(' | ') + ' |');
    }
    return lines.join('\n');
  }

  function blockMd(el) {
    const saved = sources.get(el);
    if (saved && saved.html === canon(el)) return saved.md;
    switch (el.tagName) {
      case 'H1': case 'H2': case 'H3': case 'H4': case 'H5': case 'H6': {
        const text = inlineMd(el, {lineStart: false}).replace(/\n/g, ' ').trim();
        return '#'.repeat(Number(el.tagName[1])) + (text ? ' ' + text : '');
      }
      case 'UL': case 'OL':
        return listMd(el);
      case 'BLOCKQUOTE': {
        const inner = childrenMd(el);
        return inner.split('\n').map((l) => (l ? '> ' + l : '>')).join('\n');
      }
      case 'PRE': {
        if (el.closest('.raw')) return el.textContent;
        const copy = el.cloneNode(true);
        for (const br of copy.querySelectorAll('br')) br.replaceWith('\n');
        const text = copy.textContent.replace(/\u00a0/g, ' ').replace(/\u200b/g, '').replace(/\n$/, '');
        const runs = text.match(/^`{3,}/gm) || [];
        const n = runs.reduce((a, r) => Math.max(a, r.length + 1), 3);
        const fence = '`'.repeat(n);
        return `${fence}${el.dataset.lang || ''}\n${text}\n${fence}`;
      }
      case 'HR':
        return '---';
      case 'TABLE':
        return tableMd(el);
      case 'DIV':
        if (el.classList.contains('raw')) {
          return saved ? saved.md : el.textContent;
        }
        return childrenMd(el);
      default: {
        const text = inlineMd(el).replace(/\n+$/, '');
        return text.trim() ? text : '';
      }
    }
  }

  function childrenMd(root) {
    const parts = [];
    // Inline nodes at block level (contenteditable leaves them sometimes)
    // collect into one paragraph.
    let loose = null;
    const flush = () => {
      if (loose) {
        const t = inlineMd(loose).trim();
        if (t) parts.push(t);
        loose = null;
      }
    };
    for (const node of root.childNodes) {
      const isBlock = node.nodeType === Node.ELEMENT_NODE &&
        /^(P|DIV|H[1-6]|UL|OL|BLOCKQUOTE|PRE|HR|TABLE|FIGURE)$/.test(node.tagName);
      if (!isBlock) {
        if (node.nodeType === Node.TEXT_NODE || node.nodeType === Node.ELEMENT_NODE) {
          loose = loose || document.createElement('p');
          loose.appendChild(node.cloneNode(true));
        }
        continue;
      }
      flush();
      const md = blockMd(node);
      if (md !== '') parts.push(md);
    }
    flush();
    return parts.join('\n\n');
  }

  function toMarkdown(root) {
    const md = childrenMd(root);
    return md ? md + '\n' : '';
  }

  // The first line of text, for naming an Untitled note.
  function titleOf(root) {
    for (const el of root.children) {
      const t = el.textContent.replace(/\u200b/g, '').replace(/\s+/g, ' ').trim();
      if (t) return t;
    }
    return '';
  }

  return {toHtml, render, toMarkdown, inline, titleOf, escapeHtml, safeHref};
})();

if (typeof module !== 'undefined') module.exports = NotesMarkdown;
