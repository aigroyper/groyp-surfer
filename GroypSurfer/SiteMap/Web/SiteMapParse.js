// Site Map: pure parsing helpers (no DOM), so they can be tested with node.
//   parseRobots(text)        -> {sitemaps: [url], rules: [{allow, pattern}]}
//   robotsAllows(rules, path) -> bool  (Google's rules: longest match wins, Allow wins a tie)
//   parseSitemap(text)       -> {kind: 'index'|'urlset'|'text'|'unknown', urls: [{loc, lastmod}]}
(function (root) {
  'use strict';

  function parseRobots(text) {
    const sitemaps = [];
    // Groups: consecutive user-agent lines start a group; rules follow.
    const groups = [];
    let current = null;
    let lastWasAgent = false;
    for (const raw of String(text || '').split(/\r\n|\r|\n/)) {
      const line = raw.replace(/#.*/, '').trim();
      const m = line.match(/^([A-Za-z-]+)\s*:\s*(.*)$/);
      if (!m) continue;
      const key = m[1].toLowerCase();
      const value = m[2].trim();
      if (key === 'sitemap') {
        if (value) sitemaps.push(value);
        continue;
      }
      if (key === 'user-agent') {
        if (!lastWasAgent) {
          current = {agents: [], rules: []};
          groups.push(current);
        }
        current.agents.push(value.toLowerCase());
        lastWasAgent = true;
        continue;
      }
      lastWasAgent = false;
      if (!current) continue;
      if (key === 'allow' || key === 'disallow') {
        // "Disallow:" with nothing allows everything: no rule.
        if (value) current.rules.push({allow: key === 'allow', pattern: value});
      }
    }
    // Groyp Surfer has no robots name of its own: the "*" group applies.
    const rules = [];
    for (const g of groups) {
      if (g.agents.includes('*')) rules.push(...g.rules);
    }
    return {sitemaps, rules};
  }

  function patternMatches(pattern, path) {
    const anchored = pattern.endsWith('$');
    const body = anchored ? pattern.slice(0, -1) : pattern;
    const re = '^' + body.split('*').map((s) => s.replace(/[.+?^${}()|[\]\\]/g, '\\$&')).join('.*') +
        (anchored ? '$' : '');
    try {
      return new RegExp(re).test(path);
    } catch (e) {
      return false;
    }
  }

  function robotsAllows(rules, path) {
    let best = null;
    for (const rule of rules || []) {
      if (!patternMatches(rule.pattern, path)) continue;
      const len = rule.pattern.length;
      if (!best || len > best.len || (len === best.len && rule.allow && !best.allow)) {
        best = {len, allow: rule.allow};
      }
    }
    return best ? best.allow : true;
  }

  const ENTITIES = {amp: '&', lt: '<', gt: '>', quot: '"', apos: "'"};
  function decodeXml(s) {
    s = s.trim();
    const cdata = s.match(/^<!\[CDATA\[([\s\S]*?)\]\]>$/);
    if (cdata) return cdata[1].trim();
    return s.replace(/&(#x[0-9a-fA-F]+|#\d+|\w+);/g, (all, e) => {
      if (e[0] === '#') {
        const code = e[1] === 'x' || e[1] === 'X' ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
        return Number.isFinite(code) ? String.fromCodePoint(code) : all;
      }
      return ENTITIES[e] ?? all;
    });
  }

  // Finds <PREFIX:tag>...</PREFIX:tag> blocks, then the <PREFIX:loc> directly
  // in each (an image sitemap's <image:loc> has another prefix, so it's skipped).
  function blocks(text, tag) {
    const out = [];
    const re = new RegExp('<((?:[\\w.-]+:)?)' + tag + '(?:\\s[^>]*)?>([\\s\\S]*?)</\\1' + tag + '\\s*>', 'g');
    let m;
    while ((m = re.exec(text))) out.push({prefix: m[1], body: m[2]});
    return out;
  }
  function child(body, prefix, tag) {
    const p = prefix.replace(/[.]/g, '\\.');
    const m = body.match(new RegExp('<' + p + tag + '(?:\\s[^>]*)?>([\\s\\S]*?)</' + p + tag + '\\s*>'));
    return m ? decodeXml(m[1]) : '';
  }

  function parseSitemap(text) {
    text = String(text || '');
    const head = text.slice(0, 4096);
    if (/<(?:[\w.-]+:)?sitemapindex[\s>]/.test(head) || /<(?:[\w.-]+:)?sitemapindex[\s>]/.test(text)) {
      const urls = blocks(text, 'sitemap')
          .map((b) => ({loc: child(b.body, b.prefix, 'loc'), lastmod: child(b.body, b.prefix, 'lastmod')}))
          .filter((u) => u.loc);
      return {kind: 'index', urls};
    }
    if (/<(?:[\w.-]+:)?urlset[\s>]/.test(text)) {
      const urls = blocks(text, 'url')
          .map((b) => ({loc: child(b.body, b.prefix, 'loc'), lastmod: child(b.body, b.prefix, 'lastmod')}))
          .filter((u) => u.loc);
      return {kind: 'urlset', urls};
    }
    // RSS/Atom feeds are allowed as sitemaps too.
    if (/<rss[\s>]|<feed[\s>]/.test(head)) {
      const urls = [];
      for (const b of blocks(text, 'item')) {
        const loc = child(b.body, '', 'link');
        if (loc) urls.push({loc, lastmod: ''});
      }
      const atom = /<link\b[^>]*\bhref="([^"]+)"[^>]*>/g;
      if (/<feed[\s>]/.test(head)) {
        for (const b of blocks(text, 'entry')) {
          atom.lastIndex = 0;
          const m = atom.exec(b.body);
          if (m) urls.push({loc: decodeXml(m[1]), lastmod: ''});
        }
      }
      return {kind: 'urlset', urls};
    }
    // A text sitemap: one URL per line.
    if (!/^\s*</.test(text)) {
      const urls = text.split(/\r\n|\r|\n/).map((l) => l.trim())
          .filter((l) => /^https?:\/\/\S+$/i.test(l)).map((loc) => ({loc, lastmod: ''}));
      if (urls.length) return {kind: 'text', urls};
    }
    return {kind: 'unknown', urls: []};
  }

  const api = {parseRobots, robotsAllows, parseSitemap, decodeXml};
  if (typeof module === 'object' && module.exports) module.exports = api;
  else root.SiteMapParse = api;
})(this);
