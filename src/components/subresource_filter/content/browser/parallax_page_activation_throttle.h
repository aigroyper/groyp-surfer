// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef COMPONENTS_SUBRESOURCE_FILTER_CONTENT_BROWSER_PARALLAX_PAGE_ACTIVATION_THROTTLE_H_
#define COMPONENTS_SUBRESOURCE_FILTER_CONTENT_BROWSER_PARALLAX_PAGE_ACTIVATION_THROTTLE_H_

#include <optional>

#include "base/functional/callback.h"
#include "components/subresource_filter/core/mojom/subresource_filter.mojom.h"
#include "content/public/browser/navigation_throttle.h"

namespace content {
class NavigationHandle;
class Page;
}

namespace subresource_filter {

// Parallax Shields: decides, for each page, whether the subresource filter
// blocks with Parallax's filter lists. Chromium only activates the filter on
// pages Safe Browsing lists as abusive; Parallax has no Safe Browsing and
// activates it on every page whose Shields are up.
//
// The embedder (chrome/browser/parallax/shields) supplies the decision.
// Returning nullopt leaves the page alone (ad tagging only).
using ParallaxActivationCallback =
    base::RepeatingCallback<std::optional<mojom::ActivationState>(
        content::NavigationHandle*)>;

void SetParallaxActivationCallback(ParallaxActivationCallback callback);
bool HasParallaxActivationCallback();

// Told whenever a page's count of blocked loads changes.
using ParallaxBlockedCountCallback =
    base::RepeatingCallback<void(content::Page& page, int count)>;
void SetParallaxBlockedCountCallback(ParallaxBlockedCountCallback callback);
void NotifyParallaxBlockedCount(content::Page& page, int count);

class ParallaxPageActivationThrottle : public content::NavigationThrottle {
 public:
  explicit ParallaxPageActivationThrottle(
      content::NavigationThrottleRegistry& registry);
  ParallaxPageActivationThrottle(const ParallaxPageActivationThrottle&) =
      delete;
  ParallaxPageActivationThrottle& operator=(
      const ParallaxPageActivationThrottle&) = delete;
  ~ParallaxPageActivationThrottle() override;

  // content::NavigationThrottle:
  ThrottleCheckResult WillProcessResponse() override;
  const char* GetNameForLogging() override;
};

}  // namespace subresource_filter

#endif  // COMPONENTS_SUBRESOURCE_FILTER_CONTENT_BROWSER_PARALLAX_PAGE_ACTIVATION_THROTTLE_H_
