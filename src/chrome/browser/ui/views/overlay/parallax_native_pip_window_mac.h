// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_VIEWS_OVERLAY_PARALLAX_NATIVE_PIP_WINDOW_MAC_H_
#define CHROME_BROWSER_UI_VIEWS_OVERLAY_PARALLAX_NATIVE_PIP_WINDOW_MAC_H_

#include <memory>

namespace content {
class VideoOverlayWindow;
class VideoPictureInPictureWindowController;
}  // namespace content

// Parallax: video picture in picture in the macOS system window (the one
// Safari and Parallax WebKit use, from PIP.framework), instead of Chromium's
// own views window. The video is the same viz surface the views window shows,
// drawn by a small compositor of our own inside the system window.
//
// Returns null when the system window can't be used (PIP.framework missing)
// or for video calls (the tab captures camera or microphone), which keep
// Chromium's window for its camera, microphone and hang-up buttons.
std::unique_ptr<content::VideoOverlayWindow> ParallaxMaybeCreateNativePipWindow(
    content::VideoPictureInPictureWindowController* controller);

#endif  // CHROME_BROWSER_UI_VIEWS_OVERLAY_PARALLAX_NATIVE_PIP_WINDOW_MAC_H_
