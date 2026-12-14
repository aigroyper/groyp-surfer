// Copyright 2026 The Groyp Surfer Authors
// Licensed under the MIT license; see the LICENSE file.
//
// Entry point for `node --test assistant/tests`: Node resolves a directory argument to its
// index.js, so this loads every *.test.js beside it.
"use strict";

const fs = require("node:fs");
const path = require("node:path");

for (const name of fs.readdirSync(__dirname).sort()) {
  if (name.endsWith(".test.js")) require(path.join(__dirname, name));
}
