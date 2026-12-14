// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "components/subresource_filter/content/browser/parallax_page_activation_throttle.h"

#include "base/no_destructor.h"
#include "components/subresource_filter/content/browser/subresource_filter_observer_manager.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/web_contents.h"

namespace subresource_filter {

namespace {

ParallaxActivationCallback& GetCallback() {
  static base::NoDestructor<ParallaxActivationCallback> callback;
  return *callback;
}

ParallaxBlockedCountCallback& GetCountCallback() {
  static base::NoDestructor<ParallaxBlockedCountCallback> callback;
  return *callback;
}

}  // namespace

void SetParallaxBlockedCountCallback(ParallaxBlockedCountCallback callback) {
  GetCountCallback() = std::move(callback);
}

void NotifyParallaxBlockedCount(content::Page& page, int count) {
  if (GetCountCallback()) {
    GetCountCallback().Run(page, count);
  }
}

void SetParallaxActivationCallback(ParallaxActivationCallback callback) {
  GetCallback() = std::move(callback);
}

bool HasParallaxActivationCallback() {
  return !GetCallback().is_null();
}

ParallaxPageActivationThrottle::ParallaxPageActivationThrottle(
    content::NavigationThrottleRegistry& registry)
    : content::NavigationThrottle(registry) {}

ParallaxPageActivationThrottle::~ParallaxPageActivationThrottle() = default;

content::NavigationThrottle::ThrottleCheckResult
ParallaxPageActivationThrottle::WillProcessResponse() {
  if (!HasParallaxActivationCallback()) {
    return PROCEED;
  }
  std::optional<mojom::ActivationState> state =
      GetCallback().Run(navigation_handle());
  if (!state) {
    return PROCEED;
  }
  if (auto* observers = SubresourceFilterObserverManager::FromWebContents(
          navigation_handle()->GetWebContents())) {
    observers->NotifyPageActivationComputed(navigation_handle(), *state);
  }
  return PROCEED;
}

const char* ParallaxPageActivationThrottle::GetNameForLogging() {
  return "ParallaxPageActivationThrottle";
}

}  // namespace subresource_filter
