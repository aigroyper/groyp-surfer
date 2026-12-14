// Copyright 2026 The Groyp Surfer Authors
// Licensed under the MIT license; see the LICENSE file.
//
// Loads the column's browser scripts (plain scripts with top-level consts, no modules) into a
// fresh VM context and hands back the names asked for.
"use strict";

const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const UI = path.join(__dirname, "..", "ui");

function loadUi(files, names) {
  const context = vm.createContext({URL, console, setTimeout, clearTimeout, TextEncoder});
  const source = files.map((f) => fs.readFileSync(path.join(UI, f), "utf8")).join("\n;\n");
  return vm.runInContext(`${source}\n;({${names.join(", ")}})`, context, {filename: files.join("+")});
}

module.exports = {loadUi};
