// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_PARALLAX_SHIELDS_NAVIGATION_PRIVACY_THROTTLE_H_
#define CHROME_BROWSER_PARALLAX_SHIELDS_NAVIGATION_PRIVACY_THROTTLE_H_

#include <memory>
#include <optional>

#include "base/functional/callback_forward.h"
#include "url/gurl.h"

class Profile;

namespace blink {
class URLLoaderThrottle;
}

namespace content {
class WebContents;
}

namespace network {
struct ResourceRequest;
}

namespace parallax::shields {

// Parallax's link cleaning for page loads, as in Brave:
//  - Strip tracking parameters (fbclid, gclid, msclkid, ...) when a page is
//    opened from another site or typed in.
//  - Debounce: skip tracking redirectors that carry the destination in the
//    address (google.com/url?q=, l.facebook.com/l.php?u=, ...) and go
//    straight to it.
//  - De-AMP: open the publisher's page instead of Google's AMP copy.
//  - Social media blocking for embedded frames (Facebook posts, ...); the
//    renderer handles scripts.
// Null when none of it is on, or |request| isn't a frame load.
std::unique_ptr<blink::URLLoaderThrottle> MaybeCreateNavigationPrivacyThrottle(
    Profile* profile,
    const network::ResourceRequest& request,
    const base::RepeatingCallback<content::WebContents*()>& wc_getter);

// Exposed for tests. Each returns the rewritten URL, or nullopt.
std::optional<GURL> StripTrackingParameters(const GURL& url);
std::optional<GURL> DebounceURL(const GURL& url);
std::optional<GURL> DeAmpURL(const GURL& url);

}  // namespace parallax::shields

#endif  // CHROME_BROWSER_PARALLAX_SHIELDS_NAVIGATION_PRIVACY_THROTTLE_H_
