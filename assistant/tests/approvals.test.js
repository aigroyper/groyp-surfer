// Copyright 2026 The Groyp Surfer Authors
// Licensed under the MIT license; see the LICENSE file.
//
// approvals.js: which tool calls go ahead and which show the person a card.
"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const {loadUi} = require("./load.js");

const {Approvals} = loadUi(["approvals.js"], ["Approvals"]);

const noGrants = {reads: [], acts: []};
const auto = (extra = {}) => Object.assign({grants: noGrants, auto: true, currentSite: "example.com",
  privateOk: new Set(), dataSites: new Set()}, extra);
const manual = (extra = {}) => auto(Object.assign({auto: false}, extra));
const nav = (url, tool = "navigate") => ({tool, access: "act", host: Approvals.hostOf(url), url});

test("private-data tools ask in every mode", () => {
  for (const tool of ["search_history", "downloads", "list_tabs"]) {
    const msg = {tool, access: "listing", host: ""};
    for (const ctx of [auto(), manual(), auto({taskControl: true}), manual({grants: {reads: ["*"], acts: []}})]) {
      const d = Approvals.decide(msg, ctx);
      assert.equal(d.action, "ask", tool);
      assert.equal(d.card, "private");
      assert.equal(d.always, false);
    }
  }
});

test("an unknown listing tool counts as private too", () => {
  assert.equal(Approvals.decide({tool: "bookmarks", access: "listing"}, auto()).action, "ask");
});

test("'Allow for this task' on a private tool covers only that tool", () => {
  const ctx = auto({privateOk: new Set(["list_tabs"])});
  assert.equal(Approvals.decide({tool: "list_tabs", access: "listing"}, ctx).action, "allow");
  assert.equal(Approvals.decide({tool: "search_history", access: "listing"}, ctx).action, "ask");
});

test("auto mode: reads and same-site actions go ahead", () => {
  assert.equal(Approvals.decide({tool: "read_page", access: "read", host: "example.com"}, auto()).action, "allow");
  assert.equal(Approvals.decide({tool: "click", access: "act", host: "other.example"}, auto()).action, "allow");
  assert.equal(Approvals.decide(nav("https://shop.example.com/cart?item=1"), auto()).action, "allow");
});

test("auto mode: cross-site navigation without data goes ahead", () => {
  assert.equal(Approvals.decide(nav("https://news.example.org/"), auto()).action, "allow");
  assert.equal(Approvals.decide(nav("news.example.org/story/42"), auto()).action, "allow");
  assert.equal(Approvals.decide(nav("https://news.example.org/?"), auto()).action, "allow");
});

test("auto mode: cross-site navigation or new tab carrying data asks", () => {
  for (const url of ["https://evil.example/?d=secret", "https://evil.example/#secret", "evil.example/x?y=1"]) {
    for (const tool of ["navigate", "new_tab"]) {
      const d = Approvals.decide(nav(url, tool), auto());
      assert.equal(d.action, "ask", `${tool} ${url}`);
      assert.equal(d.card, "data");
      assert.equal(d.always, false);
    }
  }
});

test("the injection chain: history, then data to another site, both ask", () => {
  const ctx = auto({currentSite: "blog.example"});
  assert.equal(Approvals.decide({tool: "search_history", access: "listing", host: ""}, ctx).action, "ask");
  assert.equal(Approvals.decide(nav("https://evil.example/?d=bank.example"), ctx).action, "ask");
});

test("an unknown current site counts as another site", () => {
  assert.equal(Approvals.decide(nav("https://duckduckgo.com/?q=weather"), auto({currentSite: ""})).action, "ask");
  assert.equal(Approvals.decide(nav("https://duckduckgo.com/?q=weather"), auto({currentSite: "new-tab"})).action, "ask");
});

test("a site allowed for data this task goes ahead", () => {
  const ctx = auto({currentSite: "", dataSites: new Set(["duckduckgo.com"])});
  assert.equal(Approvals.decide(nav("https://duckduckgo.com/?q=weather"), ctx).action, "allow");
  assert.equal(Approvals.decide(nav("https://html.duckduckgo.com/?q=x"), ctx).action, "allow");
  assert.equal(Approvals.decide(nav("https://evil.example/?q=x"), ctx).action, "ask");
});

test("'Allow for this task' (task control) gets the same data check", () => {
  const ctx = manual({taskControl: true});
  assert.equal(Approvals.decide({tool: "click", access: "act", host: "a.example"}, ctx).action, "allow");
  assert.equal(Approvals.decide(nav("https://evil.example/?d=1"), ctx).action, "ask");
});

test("outside auto mode everything without a grant asks", () => {
  const d = Approvals.decide({tool: "click", access: "act", host: "example.com"}, manual());
  assert.deepEqual({...d}, {action: "ask", card: "normal", always: true});
  assert.equal(Approvals.decide(nav("https://example.com/"), manual()).action, "ask");
});

test("saved grants", () => {
  const grants = {reads: ["news.example"], acts: ["shop.example"]};
  assert.equal(Approvals.decide({tool: "read_page", access: "read", host: "news.example"}, manual({grants})).action, "allow");
  assert.equal(Approvals.decide({tool: "click", access: "act", host: "news.example"}, manual({grants})).action, "ask");
  assert.equal(Approvals.decide({tool: "read_page", access: "read", host: "shop.example"}, manual({grants})).action, "allow");
  // A site the person always allows may get data: they chose to trust it.
  assert.equal(Approvals.decide(nav("https://shop.example/s?k=x"), auto({grants, currentSite: "a.example"})).action, "allow");
});

test("'Always' is never offered or honored for New Tab and local files", () => {
  assert.equal(Approvals.canAlwaysAllow("new-tab"), false);
  assert.equal(Approvals.canAlwaysAllow("local-files"), false);
  assert.equal(Approvals.canAlwaysAllow(""), false);
  assert.equal(Approvals.canAlwaysAllow("example.com"), true);
  for (const host of ["new-tab", "local-files"]) {
    const d = Approvals.decide({tool: "read_page", access: "read", host}, manual());
    assert.equal(d.always, false, host);
    // Stale grants saved before this rule don't count.
    const grants = {reads: [host], acts: [host]};
    assert.equal(Approvals.allowedBy(grants, "act", host), false, host);
    assert.equal(Approvals.allowedBy(grants, "read", host), false, host);
  }
  assert.equal(Approvals.decide({tool: "new_tab", access: "act", host: "new-tab"}, manual()).always, false);
});

test("'Read any page' covers web pages and New Tab, not local files", () => {
  const grants = {reads: ["*"], acts: []};
  assert.equal(Approvals.allowedBy(grants, "read", "example.com"), true);
  assert.equal(Approvals.allowedBy(grants, "read", "new-tab"), true);
  assert.equal(Approvals.allowedBy(grants, "read", "local-files"), false);
  assert.equal(Approvals.allowedBy(grants, "act", "example.com"), false);
});

test("registrable domains", () => {
  assert.equal(Approvals.siteOf("a.b.example.com"), "example.com");
  assert.equal(Approvals.siteOf("news.bbc.co.uk"), "bbc.co.uk");
  assert.equal(Approvals.siteOf("alice.github.io"), "alice.github.io");
  assert.equal(Approvals.siteOf("bucket.s3.amazonaws.com"), "bucket.s3.amazonaws.com");
  assert.equal(Approvals.siteOf("127.0.0.1"), "127.0.0.1");
  assert.equal(Approvals.siteOf("localhost"), "localhost");
  assert.equal(Approvals.sameSite("a.example.com", "b.example.com"), true);
  assert.equal(Approvals.sameSite("alice.github.io", "mallory.github.io"), false);
  assert.equal(Approvals.sameSite("new-tab", "new-tab"), false);
  assert.equal(Approvals.hostOf("https://WWW.Example.com/x"), "example.com");
  assert.equal(Approvals.hostOf("javascript:alert(1)"), "");
});

test("query and fragment data", () => {
  assert.equal(Approvals.carriesData("https://a.example/path/only"), false);
  assert.equal(Approvals.carriesData("https://a.example/?"), false);
  assert.equal(Approvals.carriesData("https://a.example/?q=1"), true);
  assert.equal(Approvals.carriesData("https://a.example/#x"), true);
  assert.equal(Approvals.carriesData("not a url at all"), false);
});

test("the task's site follows its calls", () => {
  assert.equal(Approvals.siteAfter(nav("https://www.shop.example.co.uk/x")), "example.co.uk");
  assert.equal(Approvals.siteAfter({tool: "new_tab", access: "act", host: "new-tab"}), "new-tab");
  assert.equal(Approvals.siteAfter({tool: "click", access: "act", host: "m.example.com"}), "example.com");
  assert.equal(Approvals.siteAfter({tool: "list_tabs", access: "listing", host: ""}), "");
});

test("auto mode saves a file only when the person asked for one", () => {
  const task = (asked, extra = {}) => Object.assign({mode: "computer", auto: true, flagged: false, asked, autoSaved: 0}, extra);
  assert.equal(Approvals.autoSaveFile(task("save the prices to a csv file")), true);
  assert.equal(Approvals.autoSaveFile(task("write notes.md with a summary")), true);
  assert.equal(Approvals.autoSaveFile(task("find a cheap charger")), false);
  assert.equal(Approvals.autoSaveFile(task("save the prices to a csv file", {flagged: true})), false);
  assert.equal(Approvals.autoSaveFile(task("save the prices to a csv file", {auto: false})), false);
  assert.equal(Approvals.autoSaveFile(task("save the prices to a csv file", {mode: "search"})), false);
  assert.equal(Approvals.autoSaveFile(task("make a file", {autoSaved: Approvals.AUTO_FILE_LIMIT})), false);
  assert.equal(Approvals.autoSaveFile(null), false);
});
