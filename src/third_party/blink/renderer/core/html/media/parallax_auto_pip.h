// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef THIRD_PARTY_BLINK_RENDERER_CORE_HTML_MEDIA_PARALLAX_AUTO_PIP_H_
#define THIRD_PARTY_BLINK_RENDERER_CORE_HTML_MEDIA_PARALLAX_AUTO_PIP_H_

namespace blink {

class HTMLMediaElement;

// Parallax: true while `element` is paused only because its page or frame went
// hidden (muted videos are paused when the tab is switched away or the window
// is minimized). Auto picture in picture still floats such a video; the
// player resumes it once the floating window opens.
bool ParallaxIsPausedBecauseHidden(const HTMLMediaElement& element);

}  // namespace blink

#endif  // THIRD_PARTY_BLINK_RENDERER_CORE_HTML_MEDIA_PARALLAX_AUTO_PIP_H_
