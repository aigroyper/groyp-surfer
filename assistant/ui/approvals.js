// Copyright 2026 The Groyp Surfer Authors
// Licensed under the MIT license; see the LICENSE file.
//
// Approval rules for the assistant's browser tools, kept free of the DOM so they can be tested
// (assistant/tests/approvals.test.js). app.js asks decide() what to do with each "approve"
// message from the browser and draws the card when the answer is "ask".
//
// The rules, in order:
// 1. Tools that hand over the person's private data rather than a page (history, the downloads
//    list, every open tab's title and address) always ask, in every mode. "Allow for this task"
//    lifts the ask for that one tool until the reply ends; nothing lifts it for good.
// 2. A site the person always allows goes ahead.
// 3. In auto mode, or after "Allow for this task", a navigation or new tab to another site whose
//    address carries data (a query or a fragment) still asks: it is how an injected page would
//    carry what the assistant read to a server of its choosing. Same-site moves, and addresses
//    without data, go ahead.
// 4. Everything else asks unless auto mode or "Allow for this task" covers it.
"use strict";

const Approvals = (() => {
  // Tools whose result is the person's own data (C++ access "listing").
  const PRIVATE_TOOLS = new Set(["search_history", "downloads", "list_tabs"]);
  const NAVIGATIONS = new Set(["navigate", "new_tab"]);
  // Hosts the browser reports for pages that aren't web sites. "Always" is never offered for
  // them: one click would cover every New Tab page or every local file.
  const NON_WEB = new Set(["", "new-tab", "local-files"]);
  // Common two-label public suffixes, so "a.co.uk" and "b.co.uk" are different sites. Not the
  // whole public suffix list: an unknown suffix makes two sites look like one only when they
  // share the last two labels, which the cross-site check then treats as the same site.
  const MULTI_SUFFIXES = new Set([
    "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "ltd.uk", "plc.uk", "net.uk",
    "com.au", "net.au", "org.au", "edu.au", "gov.au",
    "co.nz", "org.nz", "net.nz", "co.jp", "ne.jp", "or.jp", "ac.jp",
    "co.kr", "or.kr", "co.in", "net.in", "org.in", "co.za", "org.za", "co.il",
    "com.br", "net.br", "org.br", "com.cn", "net.cn", "org.cn", "com.mx", "com.tr",
    "com.sg", "com.hk", "com.tw", "com.ar", "com.co", "com.my", "com.ph", "com.pk", "com.ua",
    // Hosting suffixes where every subdomain belongs to someone else.
    "github.io", "gitlab.io", "pages.dev", "workers.dev", "netlify.app", "vercel.app",
    "herokuapp.com", "appspot.com", "blogspot.com", "web.app", "firebaseapp.com",
    "azurewebsites.net", "cloudfront.net", "s3.amazonaws.com", "glitch.me", "ngrok.io", "ngrok-free.app",
  ]);

  // The browser turns "example.com/x" into https://example.com/x (HttpURL in parallax_agent_tools.cc).
  function parse(url) {
    let text = String(url || "").trim();
    if (!text) return null;
    if (!text.includes("://")) text = "https://" + text;
    try {
      const parsed = new URL(text);
      return parsed.protocol === "http:" || parsed.protocol === "https:" ? parsed : null;
    } catch (e) {
      return null;
    }
  }

  function hostOf(url) {
    const parsed = parse(url);
    return parsed ? parsed.hostname.toLowerCase().replace(/^www\./, "") : "";
  }

  // The registrable domain ("news.example.co.uk" -> "example.co.uk"). IP addresses and
  // non-web hosts stay whole.
  function siteOf(host) {
    let h = String(host || "").toLowerCase().replace(/\.$/, "");
    if (h.startsWith("[") || /^\d+(\.\d+){3}$/.test(h) || NON_WEB.has(h) || !h.includes(".")) return h;
    const labels = h.split(".");
    for (const n of [3, 2]) {
      if (labels.length > n && MULTI_SUFFIXES.has(labels.slice(-n).join("."))) return labels.slice(-(n + 1)).join(".");
    }
    return labels.slice(-2).join(".");
  }

  function sameSite(a, b) {
    const sa = siteOf(a);
    return !!sa && !NON_WEB.has(sa) && sa === siteOf(b);
  }

  // Data in the address: a query string or a fragment with anything in it.
  function carriesData(url) {
    const parsed = parse(url);
    if (!parsed) return false;
    return parsed.search.length > 1 || parsed.hash.length > 1;
  }

  function isPrivate(msg) {
    return msg.access === "listing" || PRIVATE_TOOLS.has(msg.tool);
  }

  function canAlwaysAllow(host) {
    return !NON_WEB.has(String(host || ""));
  }

  // Whether the person's saved grants cover this. grants: {reads: [...], acts: [...]}.
  function allowedBy(grants, access, host) {
    const g = grants || {};
    const reads = Array.isArray(g.reads) ? g.reads : [];
    const acts = Array.isArray(g.acts) ? g.acts : [];
    // "Read any page" covers web pages and New Tab, never local files.
    if (host === "local-files") return false;
    if (access === "read" && reads.includes("*")) return true;
    if (!canAlwaysAllow(host)) return false;
    if (access === "read") return reads.includes(host) || acts.includes(host);
    if (access === "act") return acts.includes(host);
    return false;
  }

  // A navigation that would carry data to another site. currentSite is the site of the tab the
  // task last worked on ("" when unknown, which counts as another site).
  function leavesWithData(msg, currentSite, dataSites) {
    if (!NAVIGATIONS.has(msg.tool) || !msg.url || !carriesData(msg.url)) return false;
    const dest = siteOf(hostOf(msg.url));
    if (!dest) return false;
    if (dataSites && dataSites.has(dest)) return false;
    return !sameSite(dest, currentSite);
  }

  // msg: the browser's approve message {tool, access, host, url, ...}.
  // ctx: {grants, auto (auto mode applies to this task), taskControl, currentSite,
  //       privateOk (Set of private tools allowed for this task), dataSites (Set of sites
  //       allowed to get data this task)}.
  // Answers {action: "allow" | "ask", card: "private" | "data" | "normal", always (bool)}.
  function decide(msg, ctx) {
    const c = ctx || {};
    if (isPrivate(msg)) {
      if (c.privateOk && c.privateOk.has(msg.tool)) return {action: "allow", card: "private", always: false};
      return {action: "ask", card: "private", always: false};
    }
    const always = canAlwaysAllow(msg.host);
    if (allowedBy(c.grants, msg.access, msg.host)) return {action: "allow", card: "normal", always};
    const unattended = !!(c.auto || c.taskControl);
    if (unattended) {
      if (leavesWithData(msg, c.currentSite, c.dataSites)) return {action: "ask", card: "data", always: false};
      return {action: "allow", card: "normal", always};
    }
    return {action: "ask", card: "normal", always};
  }

  // The site the task is on after this approved call: where a navigation goes, otherwise the
  // tab the call works on. "" keeps the old value.
  function siteAfter(msg) {
    if (NAVIGATIONS.has(msg.tool)) {
      if (msg.url) return siteOf(hostOf(msg.url));
      return msg.tool === "new_tab" ? "new-tab" : "";
    }
    if (msg.access === "read" || msg.access === "act") return siteOf(msg.host || "");
    return "";
  }

  // create_file in auto mode saves to Downloads without a card only when the person's own
  // message asked for a file (page text can't set this) and nothing flagged the reply.
  // A few files at most; past that every file asks.
  const FILE_WORDS = /\b(?:save|create|make|write|export|generate|put|draft)\b[^.!?\n]{0,60}?\b(?:files?|documents?|docs?|csv|spreadsheets?|markdown|txt|text files?|json|notes?|reports?|summary|list|table)\b|\b[\w-]+\.(?:md|txt|csv|json|html|tsv|yaml|yml|xml)\b/i;
  const AUTO_FILE_LIMIT = 3;

  function askedForFile(text) {
    return FILE_WORDS.test(String(text || ""));
  }

  function autoSaveFile(task) {
    if (!task || task.mode !== "computer" || !task.auto || task.flagged) return false;
    if (!askedForFile(task.asked)) return false;
    return (task.autoSaved || 0) < AUTO_FILE_LIMIT;
  }

  return {decide, siteOf, sameSite, hostOf, carriesData, isPrivate, canAlwaysAllow, allowedBy,
    leavesWithData, siteAfter, askedForFile, autoSaveFile, AUTO_FILE_LIMIT};
})();
