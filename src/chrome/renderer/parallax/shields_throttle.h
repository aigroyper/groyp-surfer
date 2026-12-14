// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_RENDERER_PARALLAX_SHIELDS_THROTTLE_H_
#define CHROME_RENDERER_PARALLAX_SHIELDS_THROTTLE_H_

#include <memory>
#include <string>

#include "base/types/optional_ref.h"
#include "third_party/blink/public/common/tokens/tokens.h"

namespace blink {
class URLLoaderThrottle;
}

namespace network {
struct ResourceRequest;
}

namespace parallax {

// The registrable domain of the page (top frame) a request belongs to, or of
// its initiator when there is no frame (workers).
std::string TopSiteForRequest(
    base::optional_ref<const blink::LocalFrameToken> local_frame_token,
    const network::ResourceRequest& request);

// Parallax Shields' renderer-side request blocking: social media sign-in
// buttons and embeds (Settings > Shields > Social media blocking). Null when
// nothing could apply to |request|.
std::unique_ptr<blink::URLLoaderThrottle> MaybeCreateShieldsThrottle(
    const network::ResourceRequest& request,
    const std::string& top_site);

}  // namespace parallax

#endif  // CHROME_RENDERER_PARALLAX_SHIELDS_THROTTLE_H_
