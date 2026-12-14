// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CONTENT_PUBLIC_BROWSER_PARALLAX_PICTURE_IN_PICTURE_H_
#define CONTENT_PUBLIC_BROWSER_PARALLAX_PICTURE_IN_PICTURE_H_

#include "content/common/content_export.h"

namespace content {

class WebContents;
struct MediaPlayerId;

// Parallax: asks the document that owns `player` to float its best playing
// video in picture in picture. The page picks: a video with sound first, else
// a muted one covering at least 30% of the window; nothing if neither. No user
// gesture or page opt-in is needed. Returns false if `player` can't be reached.
CONTENT_EXPORT bool ParallaxRequestAutoPictureInPicture(
    WebContents* web_contents,
    const MediaPlayerId& player);

}  // namespace content

#endif  // CONTENT_PUBLIC_BROWSER_PARALLAX_PICTURE_IN_PICTURE_H_
