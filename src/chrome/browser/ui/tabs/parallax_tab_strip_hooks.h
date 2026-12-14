// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_TABS_PARALLAX_TAB_STRIP_HOOKS_H_
#define CHROME_BROWSER_UI_TABS_PARALLAX_TAB_STRIP_HOOKS_H_

class TabStripModelDelegate;

namespace content {
class WebContents;
}  // namespace content

// Parallax: asked by TabStripModel before the last tabs on the strip close
// (not when the window closes them all). True leaves a new tab so the window
// stays open: hidden tabs (ParallaxHiddenTabs) are still running. Kept out of
// tab_strip_model.h so setting it doesn't rebuild everything that includes it.
using ParallaxKeepWindowOpenHook = bool (*)(TabStripModelDelegate*);
void SetParallaxKeepWindowOpenHook(ParallaxKeepWindowOpenHook hook);

// Parallax: run by ParallaxHiddenTabs right after a tab leaves the strip
// (`hidden` true) or comes back to it, selected (`hidden` false). Auto picture
// in picture sets it: hiding a tab that plays a video floats the video, and
// showing it again puts the video back. A tab off every strip otherwise reads
// as mid-drag, which auto picture in picture ignores.
using ParallaxTabHiddenHook = void (*)(content::WebContents*, bool hidden);
void SetParallaxTabHiddenHook(ParallaxTabHiddenHook hook);
void RunParallaxTabHiddenHook(content::WebContents* contents, bool hidden);

#endif  // CHROME_BROWSER_UI_TABS_PARALLAX_TAB_STRIP_HOOKS_H_
