// Copyright 2026 The Groyp Surfer Authors
// Licensed under the MIT license; see the LICENSE file.
//
// watches.js: the text diffing that decides whether a watched page changed enough to ask a model.
"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const {loadUi} = require("./load.js");

const {WatchDiff} = loadUi(["watches.js"], ["WatchDiff"]);
const plain = (value) => JSON.parse(JSON.stringify(value));

test("lines folds spaces and drops blank lines", () => {
  assert.deepEqual(plain(WatchDiff.lines("  Nick   is\toffline \n\n\r\nViewers: 10 ")), ["Nick is offline", "Viewers: 10"]);
  assert.deepEqual(plain(WatchDiff.lines(null)), []);
});

test("same text is no change, and moved lines don't count", () => {
  const change = WatchDiff.compare(["a", "b", "c"], ["c", "a", "b"]);
  assert.equal(change.empty, true);
  assert.equal(change.numbersOnly, false);
});

test("added and removed lines are found as multisets", () => {
  const change = WatchDiff.compare(["a", "a", "b"], ["a", "b", "b", "new"]);
  assert.deepEqual(plain(change.added), ["b", "new"]);
  assert.deepEqual(plain(change.removed), ["a"]);
  assert.equal(change.empty, false);
});

test("number-only changes are marked", () => {
  const change = WatchDiff.compare(["1,204 viewers", "Live"], ["1,311 viewers", "Live"]);
  assert.equal(change.numbersOnly, true);
  assert.equal(WatchDiff.compare(["Offline"], ["Live now"]).numbersOnly, false);
});

test("whether numbers matter depends on the condition", () => {
  assert.equal(WatchDiff.numbersMatter("price drops below $50"), true);
  assert.equal(WatchDiff.numbersMatter("it turns 5:01"), true);
  assert.equal(WatchDiff.numbersMatter("Nick is live"), false);
});

test("summary lists removals then additions and stops at the limit", () => {
  const change = WatchDiff.compare(["old"], ["new"]);
  assert.equal(WatchDiff.summary(change), "- old\n+ new\n");
  const big = WatchDiff.compare([], Array.from({length: 50}, (_, i) => "line number " + i));
  const out = WatchDiff.summary(big, 100);
  assert.ok(out.endsWith("[…]"));
  assert.ok(out.length <= 104);
});

test("interval words only when the person named one", () => {
  assert.equal(WatchDiff.mentionsInterval("check every 5 minutes"), true);
  assert.equal(WatchDiff.mentionsInterval("refresh it each hour"), true);
  assert.equal(WatchDiff.mentionsInterval("tell me when it hits 5:01"), false);
});

test("titles from requests", () => {
  assert.equal(WatchDiff.titleFromRequest("tell me when it turns 5:30pm."), "It turns 5:30pm");
  assert.equal(WatchDiff.titleFromRequest("what is this"), null);
});

test("interval text", () => {
  assert.equal(WatchDiff.intervalText(0.5), "every 30 s");
  assert.equal(WatchDiff.intervalText(1), "every minute");
  assert.equal(WatchDiff.intervalText(120), "every 2 hours");
  assert.equal(WatchDiff.intervalText(15), "every 15 min");
});
