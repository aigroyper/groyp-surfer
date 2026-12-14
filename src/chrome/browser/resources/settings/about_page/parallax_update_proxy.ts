// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Parallax: About Parallax > Update from Source.

import {sendWithPromise} from 'chrome://resources/js/cr.js';

export interface ParallaxUpdateInfo {
  // The Parallax repo Update from Source builds from.
  sourceDir: string;
  // Commit count of the repo when this copy was installed (install.sh writes
  // it into Info.plist). 0 when the app was not installed by install.sh.
  buildNumber: number;
  // Commit count of the repo now. 0 when it can't be read.
  sourceBuildNumber: number;
  // True when a build is already running (the page was opened mid-update).
  updating: boolean;
  // Ninja's newest `[done/total]` counts. Both are 0 until the first step.
  done: number;
  total: number;
  // Short name of the step ninja just finished, such as "CXX foo.o".
  step: string;
}

export interface ParallaxUpdateProgress {
  active: boolean;
  done: number;
  total: number;
  step: string;
}

export interface ParallaxUpdateResult {
  ok: boolean;
  output: string;
}

export function getParallaxUpdateInfo(): Promise<ParallaxUpdateInfo> {
  return sendWithPromise('parallaxGetUpdateInfo');
}

// Resolves only when the build fails; on success Parallax quits and the new
// build reopens.
export function updateParallaxFromSource(): Promise<ParallaxUpdateResult> {
  return sendWithPromise('parallaxUpdateFromSource');
}
