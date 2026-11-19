// Markdown <-> blocks for the Notes editor. Pure functions, no DOM, so they also run under node for tests.
//
// A note is a list of blocks. Each block keeps the exact Markdown it was read from (`src`) and the blank
// lines that came before it (`gap`). A block nobody edited is written back byte for byte, so opening a
// file and closing it never rewrites it, even when it uses Markdown this editor doesn't model.
//
// Block: { id, type, html, indent, checked, start, lang, fence, rows, aligns, src, gap, dirty }
//   type: p h1..h6 bullet number todo quote code divider table image raw
//   html: inline content as HTML (p, headings, list items, quote); text for code and raw
(function (root) {
  'use strict';

  let nextID = 1;
  const newID = () => 'b' + (nextID++);
  const LIST = new Set(['bullet', 'number', 'todo']);

  // ---------------------------------------------------------------------------------------------------
  // Inline: Markdown -> HTML

  const escapeHTML = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
  const PUNCT = /[!"#$%&'()*+,\-./:;<=>?@[\\\]^_`{|}~]/;

  function inlineToHTML(md) {
    const slots = [];
    const hold = (html) => '\u0000' + (slots.push(html) - 1) + '\u0000';
    let s = '';
    // Pass 1: backslash escapes and code spans become placeholders so later patterns can't touch them.
    for (let i = 0; i < md.length;) {
      const c = md[i];
      if (c === '\\' && i + 1 < md.length && PUNCT.test(md[i + 1])) {
        s += hold(escapeHTML(md[i + 1]));
        i += 2;
        continue;
      }
      if (c === '`') {
        let n = 0;
        while (md[i + n] === '`') n++;
        const fence = '`'.repeat(n);
        const end = md.indexOf(fence, i + n);
        if (end > 0 && md[end + n] !== '`') {
          let code = md.slice(i + n, end);
          if (code.length > 2 && code[0] === ' ' && code[code.length - 1] === ' ' && code.trim()) code = code.slice(1, -1);
          s += hold('<code>' + escapeHTML(code) + '</code>');
          i = end + n;
          continue;
        }
        s += fence;
        i += n;
        continue;
      }
      s += c;
      i++;
    }
    s = escapeHTML(s);
    // Images and links. Their text is formatted too; their addresses are held so emphasis can't break them.
    s = s.replace(/!\[([^\]]*)\]\(\s*(&lt;[^&]*&gt;|[^)\s]*)(?:\s+&quot;([^&]*)&quot;)?\s*\)/g, (m, alt, href, title) => {
      href = href.replace(/^&lt;|&gt;$/g, '');
      return hold('<img src="' + href + '" alt="' + alt + '"' + (title ? ' title="' + title + '"' : '') + '>');
    });
    s = s.replace(/\[([^\]]+)\]\(\s*(&lt;[^&]*&gt;|[^)\s]*)(?:\s+&quot;([^&]*)&quot;)?\s*\)/g, (m, text, href, title) => {
      href = href.replace(/^&lt;|&gt;$/g, '');
      return '<a href="' + hold(href) + '"' + (title ? ' title="' + hold(title) + '"' : '') + '>' + text + '</a>';
    });
    s = s.replace(/&lt;((?:https?|mailto):[^\s&]+)&gt;/g, (m, href) => '<a href="' + hold(href) + '" data-auto="1">' + hold(href) + '</a>');
    s = s.replace(/\*\*(?=\S)([\s\S]*?\S)\*\*/g, '<strong>$1</strong>');
    s = s.replace(/(^|[^\w])__(?=\S)([\s\S]*?\S)__(?!\w)/g, '$1<strong>$2</strong>');
    s = s.replace(/~~(?=\S)([\s\S]*?\S)~~/g, '<del>$1</del>');
    s = s.replace(/\*(?=[^\s*])([\s\S]*?[^\s*])\*/g, '<em>$1</em>');
    s = s.replace(/\*(?=[^\s*])([^*])\*/g, '<em>$1</em>');
    s = s.replace(/(^|[^\w])_(?=\S)([\s\S]*?\S)_(?!\w)/g, '$1<em>$2</em>');
    s = s.replace(/\n/g, '<br>');
    for (let k = 0; k < 4 && s.includes('\u0000'); k++) {
      s = s.replace(/\u0000(\d+)\u0000/g, (m, n) => slots[+n]);
    }
    return s;
  }

  // ---------------------------------------------------------------------------------------------------
  // Inline: HTML (a DOM node, or a tiny parsed tree under node) -> Markdown

  function escapeText(t) {
    return t
      .replace(/ /g, ' ')
      .replace(/\\(?=[!"#$%&'()*+,\-./:;<=>?@[\\\]^_`{|}~])/g, '\\\\')
      .replace(/\*/g, '\\*')
      .replace(/`/g, '\\`')
      .replace(/~~/g, '\\~\\~')
      .replace(/\]\(/g, ']\\(')
      .replace(/(^|[^\w\\])_/g, '$1\\_')
      .replace(/_(?=$|[^\w])/g, '\\_');
  }

  // Emphasis markers can't sit next to the spaces inside them, so move edge spaces outside.
  function wrap(inner, mark) {
    if (!inner.trim()) return inner;
    const lead = inner.match(/^\s*/)[0], trail = inner.match(/\s*$/)[0];
    return lead + mark + inner.trim() + mark + trail;
  }

  function nodeToMD(node) {
    if (node.nodeType === 3) return escapeText(node.nodeValue);
    if (node.nodeType !== 1) return '';
    const tag = node.nodeName.toLowerCase();
    const inner = () => Array.from(node.childNodes).map(nodeToMD).join('');
    switch (tag) {
      case 'br': return '\n';
      case 'strong': case 'b': return wrap(inner(), '**');
      case 'em': case 'i': return wrap(inner(), '*');
      case 'del': case 's': case 'strike': return wrap(inner(), '~~');
      case 'code': {
        const text = (node.textContent || '').replace(/ /g, ' ');
        if (!text) return '';
        let n = 1;
        while (text.includes('`'.repeat(n))) n++;
        const f = '`'.repeat(n);
        const pad = text.startsWith('`') || text.endsWith('`') ? ' ' : '';
        return f + pad + text + pad + f;
      }
      case 'a': {
        const href = node.getAttribute('href') || '';
        const text = inner();
        if (node.getAttribute('data-auto') && text === escapeText(href)) return '<' + href + '>';
        const target = /[\s()]/.test(href) ? '<' + href + '>' : href;
        const title = node.getAttribute('title');
        return '[' + text + '](' + target + (title ? ' "' + title + '"' : '') + ')';
      }
      case 'img': {
        const title = node.getAttribute('title');
        return '![' + (node.getAttribute('alt') || '') + '](' + (node.getAttribute('data-src') || node.getAttribute('src') || '') + (title ? ' "' + title + '"' : '') + ')';
      }
      case 'div': case 'p': {
        const prev = node.previousSibling;
        return (prev ? '\n' : '') + inner();
      }
      default: return inner();
    }
  }

  function htmlToInline(container) {
    let md = Array.from(container.childNodes).map(nodeToMD).join('');
    return md.replace(/\n+$/, '');
  }

  // ---------------------------------------------------------------------------------------------------
  // Blocks: Markdown -> blocks

  const RE = {
    fence: /^( {0,3})(`{3,}|~{3,})\s*([^`\s]*)[^`]*$/,
    heading: /^ {0,3}(#{1,6})(?:[ \t]+(.*?))?(?:[ \t]+#+)?[ \t]*$/,
    hr: /^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$/,
    list: /^([ \t]*)([-*+]|\d{1,9}[.)])(?:[ \t]+(.*)|[ \t]*$)/,
    todo: /^\[([ xX])\](?:[ \t]+(.*)|$)/,
    quote: /^ {0,3}>[ ]?(.*)$/,
    image: /^!\[([^\]]*)\]\(\s*(<[^>]*>|[^)\s]*)(?:\s+"([^"]*)")?\s*\)\s*$/,
    tableSep: /^\s*\|?\s*:?-{1,}:?\s*(\|\s*:?-{1,}:?\s*)*\|?\s*$/,
    html: /^ {0,3}<(\/?[a-zA-Z][a-zA-Z0-9-]*|!--)/,
    setext: /^ {0,3}(=+|-+)[ \t]*$/,
  };

  const expandTabs = (line) => line.replace(/^[ \t]+/, (ws) => ws.replace(/\t/g, '    '));
  const leading = (line) => expandTabs(line).match(/^ */)[0].length;
  const isBlank = (line) => !line.trim();

  function splitRow(line) {
    let t = line.trim();
    if (t.startsWith('|')) t = t.slice(1);
    if (t.endsWith('|') && !t.endsWith('\\|')) t = t.slice(0, -1);
    const cells = [];
    let cur = '';
    for (let i = 0; i < t.length; i++) {
      if (t[i] === '\\' && t[i + 1] === '|') { cur += '\\|'; i++; continue; }
      if (t[i] === '|') { cells.push(cur.trim()); cur = ''; continue; }
      cur += t[i];
    }
    cells.push(cur.trim());
    return cells;
  }

  function startsBlock(line) {
    return RE.fence.test(line) || RE.heading.test(line) || RE.hr.test(line) || RE.quote.test(line) ||
      (RE.list.test(line) && !isBlank(line.replace(RE.list, '$3') || 'x')) || RE.html.test(line);
  }

  function parse(md) {
    md = md.replace(/\r\n?/g, '\n');
    const lines = md.split('\n');
    if (lines.length && lines[lines.length - 1] === '') lines.pop();
    const blocks = [];
    let i = 0, gap = 0;
    let listCols = [];

    const push = (b, from, to) => {
      b.id = newID();
      b.src = lines.slice(from, to).join('\n');
      b.gap = gap;
      b.dirty = false;
      if (b.indent === undefined) b.indent = 0;
      blocks.push(b);
      gap = 0;
      if (!LIST.has(b.type)) listCols = [];
    };

    // Front matter stays as it is.
    if (lines[0] === '---') {
      const end = lines.indexOf('---', 1);
      const alt = lines.indexOf('...', 1);
      const close = end > 0 ? end : alt;
      if (close > 0) {
        push({ type: 'raw', html: lines.slice(0, close + 1).join('\n') }, 0, close + 1);
        i = close + 1;
      }
    }

    while (i < lines.length) {
      const line = lines[i];
      if (isBlank(line)) { gap++; i++; continue; }
      const from = i;
      let m;

      if ((m = line.match(RE.fence))) {
        const indent = m[1].length, fence = m[2], lang = m[3] || '';
        const body = [];
        i++;
        while (i < lines.length) {
          const t = lines[i];
          const close = t.match(/^ {0,3}(`{3,}|~{3,})\s*$/);
          if (close && close[1][0] === fence[0] && close[1].length >= fence.length) { i++; break; }
          body.push(indent ? t.replace(new RegExp('^ {0,' + indent + '}'), '') : t);
          i++;
        }
        push({ type: 'code', html: body.join('\n'), lang, fence }, from, i);
        continue;
      }

      if ((m = line.match(RE.heading))) {
        i++;
        push({ type: 'h' + m[1].length, html: inlineToHTML(m[2] || '') }, from, i);
        continue;
      }

      if (RE.hr.test(line)) {
        i++;
        push({ type: 'divider', html: '' }, from, i);
        continue;
      }

      if ((m = line.match(RE.image))) {
        i++;
        push({ type: 'image', src: m[2].replace(/^<|>$/g, ''), alt: m[1], title: m[3] || '', html: '' }, from, i);
        continue;
      }

      if (RE.quote.test(line)) {
        const body = [];
        while (i < lines.length && (m = lines[i].match(RE.quote))) { body.push(m[1]); i++; }
        push({ type: 'quote', html: inlineToHTML(body.join('\n')) }, from, i);
        continue;
      }

      if (line.includes('|') && i + 1 < lines.length && RE.tableSep.test(lines[i + 1]) && lines[i + 1].includes('-')) {
        const header = splitRow(line);
        const aligns = splitRow(lines[i + 1]).map((c) => c.startsWith(':') && c.endsWith(':') ? 'center' : c.endsWith(':') ? 'right' : c.startsWith(':') ? 'left' : '');
        const rows = [header];
        i += 2;
        while (i < lines.length && !isBlank(lines[i]) && lines[i].includes('|')) { rows.push(splitRow(lines[i])); i++; }
        const width = Math.max(...rows.map((r) => r.length), aligns.length);
        const cells = rows.map((r) => Array.from({ length: width }, (_, k) => inlineToHTML((r[k] || '').replace(/\\\|/g, '|'))));
        while (aligns.length < width) aligns.push('');
        push({ type: 'table', rows: cells, aligns, html: '' }, from, i);
        continue;
      }

      if ((m = line.match(RE.list))) {
        const col = leading(line);
        if (!listCols.length && col >= 4) {
          // Four spaces outside a list is an indented code block.
        } else {
          while (listCols.length && listCols[listCols.length - 1] > col) listCols.pop();
          if (!listCols.length || listCols[listCols.length - 1] < col) listCols.push(col);
          const indent = listCols.length - 1;
          const marker = m[2];
          let text = m[3] || '';
          const contentCol = col + marker.length + 1;
          let type = /\d/.test(marker) ? 'number' : 'bullet';
          let checked = false;
          const t = text.match(RE.todo);
          if (type === 'bullet' && t) { type = 'todo'; checked = t[1] !== ' '; text = t[2] || ''; }
          const body = [text];
          i++;
          // Continuation lines: indented under the item, or lazy lines right after it.
          while (i < lines.length && !isBlank(lines[i])) {
            const next = lines[i];
            if (RE.list.test(next) || RE.fence.test(next) || RE.heading.test(next) || RE.hr.test(next) || RE.quote.test(next)) break;
            if (leading(next) < contentCol && startsBlock(next)) break;
            body.push(next.trim());
            i++;
          }
          const savedCols = listCols;
          push({ type, html: inlineToHTML(body.join('\n')), indent, checked, start: type === 'number' ? parseInt(marker, 10) : undefined, marker }, from, i);
          listCols = savedCols;
          continue;
        }
      }

      if (leading(line) >= 4 && !listCols.length) {
        const body = [];
        while (i < lines.length && (isBlank(lines[i]) || leading(lines[i]) >= 4)) { body.push(expandTabs(lines[i]).slice(4)); i++; }
        while (body.length && !body[body.length - 1].trim()) { body.pop(); }
        // Give back trailing blank lines to the gap count of what follows.
        let back = 0;
        while (i - back - 1 > from && isBlank(lines[i - back - 1])) back++;
        i -= back;
        push({ type: 'code', html: body.join('\n'), lang: '', fence: '```', indented: true }, from, i);
        continue;
      }

      if (RE.html.test(line)) {
        while (i < lines.length && !isBlank(lines[i])) i++;
        push({ type: 'raw', html: lines.slice(from, i).join('\n') }, from, i);
        continue;
      }

      // Paragraph, or a setext heading.
      const body = [line.trim()];
      i++;
      let heading = 0;
      while (i < lines.length && !isBlank(lines[i])) {
        const next = lines[i];
        if ((m = next.match(RE.setext))) { heading = m[1][0] === '=' ? 1 : 2; i++; break; }
        if (startsBlock(next) || (next.includes('|') && i + 1 < lines.length && RE.tableSep.test(lines[i + 1]))) break;
        if (RE.image.test(next)) break;
        body.push(next.trim());
        i++;
      }
      const html = inlineToHTML(body.join('\n'));
      push({ type: heading ? 'h' + heading : 'p', html }, from, i);
    }
    return blocks;
  }

  // ---------------------------------------------------------------------------------------------------
  // Blocks -> Markdown

  function lineStartEscape(md) {
    return md.split('\n').map((l) => l
      .replace(/^(\s*)(#{1,6})(?=\s|$)/, '$1\\$2')
      .replace(/^(\s*)([>+-])(?=\s)/, '$1\\$2')
      .replace(/^(\s*)(\d+)([.)])(?=\s)/, '$1$2\\$3')
      .replace(/^(\s*)(=+|-+)\s*$/, '$1\\$2')
    ).join('\n');
  }

  function blockMarkdown(b, inline, number) {
    const text = () => inline(b);
    switch (b.type) {
      case 'p': return lineStartEscape(text());
      case 'h1': case 'h2': case 'h3': case 'h4': case 'h5': case 'h6':
        return '#'.repeat(+b.type[1]) + ' ' + text().replace(/\n/g, ' ');
      case 'quote': {
        const t = text();
        return t.split('\n').map((l) => (l ? '> ' + l : '>')).join('\n');
      }
      case 'bullet': case 'number': case 'todo': {
        const pad = '    '.repeat(b.indent || 0);
        const marker = b.type === 'number' ? number + '.' : '-';
        const box = b.type === 'todo' ? (b.checked ? '[x] ' : '[ ] ') : '';
        const lines = text().split('\n');
        const cont = pad + ' '.repeat(marker.length + 1);
        return pad + marker + ' ' + box + lineStartEscape(lines[0]).replace(/^\s+/, '') +
          lines.slice(1).map((l) => '\n' + cont + l).join('');
      }
      case 'code': {
        const body = b.html.replace(/ /g, ' ');
        let fence = b.fence && b.fence[0] === '~' ? b.fence : '```';
        while (body.includes(fence)) fence += fence[0];
        return fence + (b.lang || '') + '\n' + body + (body ? '\n' : '') + fence;
      }
      case 'divider': return '---';
      case 'image': {
        const src = /[\s()]/.test(b.src || '') ? '<' + b.src + '>' : (b.src || '');
        return '![' + (b.alt || '').replace(/[\[\]]/g, '\\$&') + '](' + src + (b.title ? ' "' + b.title + '"' : '') + ')';
      }
      case 'table': {
        const rows = b.cells || b.rows;
        const width = Math.max(1, ...rows.map((r) => r.length));
        const cell = (c) => c.replace(/\n/g, ' ').replace(/\|/g, '\\|');
        const line = (r) => '| ' + Array.from({ length: width }, (_, k) => cell(r[k] || '')).join(' | ') + ' |';
        const aligns = Array.from({ length: width }, (_, k) => (b.aligns || [])[k] || '');
        const sep = '| ' + aligns.map((a) => a === 'center' ? ':---:' : a === 'right' ? '---:' : a === 'left' ? ':---' : '---').join(' | ') + ' |';
        return [line(rows[0] || []), sep, ...rows.slice(1).map(line)].join('\n');
      }
      case 'raw': return b.html;
      default: return text();
    }
  }

  // `inline(block)` turns a block's html into Markdown (the editor passes a DOM-based one).
  function serialize(blocks, inline) {
    // A list run is written fresh when any item in it changed, so nesting and numbers stay consistent.
    const freshRun = new Array(blocks.length).fill(false);
    for (let i = 0; i < blocks.length;) {
      if (!LIST.has(blocks[i].type)) { i++; continue; }
      let j = i, dirty = false;
      while (j < blocks.length && LIST.has(blocks[j].type)) { dirty = dirty || blocks[j].dirty || blocks[j].src === undefined; j++; }
      for (let k = i; k < j; k++) freshRun[k] = dirty;
      i = j;
    }
    let out = '';
    const counters = [];
    blocks.forEach((b, i) => {
      // Numbering, so fresh numbered items count on from their list's first number.
      const level = LIST.has(b.type) ? (b.indent || 0) : -1;
      counters.length = level + 1;
      let number = 1;
      if (b.type === 'number') {
        const c = counters[level];
        number = c && c.type === 'number' ? c.n + 1 : (b.start || 1);
        counters[level] = { type: 'number', n: number };
      } else if (level >= 0) {
        counters[level] = { type: b.type };
      }

      const prev = blocks[i - 1];
      let gap = 0;
      if (prev) {
        const bothList = LIST.has(b.type) && LIST.has(prev.type);
        const untouched = !b.dirty && !prev.dirty && b.src !== undefined && prev.src !== undefined && !freshRun[i];
        if (b.gap !== undefined && (untouched || b.gap > 0)) gap = b.gap;
        else gap = bothList ? 0 : 1;
      }

      const verbatim = !b.dirty && b.src !== undefined && !freshRun[i];
      const md = verbatim ? b.src : blockMarkdown(b, inline, number);
      if (i > 0) out += '\n' + '\n'.repeat(gap);
      out += md;
    });
    return out ? out + '\n' : '';
  }

  const api = { parse, serialize, inlineToHTML, htmlToInline, escapeText, blockMarkdown, lineStartEscape, newID, LIST };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.NoteMarkdown = api;
})(typeof window !== 'undefined' ? window : globalThis);
