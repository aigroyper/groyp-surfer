// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_PICTURE_IN_PICTURE_PARALLAX_WINDOW_HIDE_OBSERVER_MAC_H_
#define CHROME_BROWSER_PICTURE_IN_PICTURE_PARALLAX_WINDOW_HIDE_OBSERVER_MAC_H_

#include <memory>

#include "base/functional/callback.h"
#include "ui/gfx/native_ui_types.h"

// Parallax: tells auto picture in picture when the person hides a playing
// tab's window: Parallax > Hide Parallax (⌘H) or minimizing the window.
// macOS's occlusion signal doesn't cover these reliably (a hidden app's
// windows read as not occluded), so this listens for the AppKit
// notifications directly.
class ParallaxWindowHideObserverMac {
 public:
  // `on_change` runs after the app hides or unhides, or any window
  // minimizes or restores.
  explicit ParallaxWindowHideObserverMac(base::RepeatingClosure on_change);
  ParallaxWindowHideObserverMac(const ParallaxWindowHideObserverMac&) = delete;
  ParallaxWindowHideObserverMac& operator=(
      const ParallaxWindowHideObserverMac&) = delete;
  ~ParallaxWindowHideObserverMac();

  // True when the app is hidden or `window` is minimized.
  static bool IsWindowHidden(gfx::NativeWindow window);

 private:
  struct ObjCStorage;
  std::unique_ptr<ObjCStorage> objc_storage_;
};

#endif  // CHROME_BROWSER_PICTURE_IN_PICTURE_PARALLAX_WINDOW_HIDE_OBSERVER_MAC_H_
