// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_RENDERER_PARALLAX_YOUTUBE_AD_BLOCK_H_
#define CHROME_RENDERER_PARALLAX_YOUTUBE_AD_BLOCK_H_

#include <memory>

namespace blink {
class URLLoaderThrottle;
}

namespace content {
class RenderFrame;
}

namespace network {
struct ResourceRequest;
}

namespace parallax {

// Parallax's built-in YouTube ad blocker, in the renderer so it needs no
// extension. Two layers, like Brave's shields on YouTube:
//  - a page-world script, run at document start in YouTube frames, that strips
//    ad payloads out of the player config before the player reads them, hides
//    leftover ad slots, ends an ad that still mounts, and takes down the
//    "Ad blockers are not allowed" dialog;
//  - a URL loader throttle that cancels ad-network and ad-tracking requests
//    made from a YouTube page. Video playback requests are left alone.

// Runs the page script when |render_frame| shows a YouTube document.
void InjectYouTubeAdBlock(content::RenderFrame* render_frame);

// A throttle that blocks |request| if it is a YouTube ad request, or null.
std::unique_ptr<blink::URLLoaderThrottle> MaybeCreateYouTubeAdThrottle(
    const network::ResourceRequest& request);

}  // namespace parallax

#endif  // CHROME_RENDERER_PARALLAX_YOUTUBE_AD_BLOCK_H_
