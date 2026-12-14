// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/renderer/parallax/shields_throttle.h"

#include "chrome/common/parallax/social_blocking.h"
#include "chrome/renderer/parallax/shields_state.h"
#include "content/public/renderer/render_frame.h"
#include "content/public/renderer/render_thread.h"
#include "net/base/net_errors.h"
#include "net/url_request/redirect_info.h"
#include "services/network/public/cpp/resource_request.h"
#include "third_party/blink/public/common/loader/url_loader_throttle.h"
#include "third_party/blink/public/platform/web_security_origin.h"
#include "third_party/blink/public/web/web_frame.h"
#include "third_party/blink/public/web/web_local_frame.h"
#include "url/origin.h"

namespace parallax {

namespace {

bool ShouldBlock(const GURL& url,
                 const std::string& top_site,
                 const ShieldsState& state) {
  switch (ClassifySocialRequest(url, top_site)) {
    case SocialService::kGoogle:
      return state.social_google;
    case SocialService::kFacebook:
      return state.social_facebook;
    case SocialService::kTwitter:
      return state.social_twitter;
    case SocialService::kLinkedIn:
      return state.social_linkedin;
    case SocialService::kNone:
      return false;
  }
  return false;
}

class ShieldsThrottle : public blink::URLLoaderThrottle {
 public:
  ShieldsThrottle(std::string top_site, scoped_refptr<const ShieldsState> state)
      : top_site_(std::move(top_site)), state_(std::move(state)) {}
  ~ShieldsThrottle() override = default;

  // blink::URLLoaderThrottle:
  void DetachFromCurrentSequence() override {}
  void WillStartRequest(network::ResourceRequest* request,
                        bool* defer) override {
    if (ShouldBlock(request->url, top_site_, *state_)) {
      delegate_->CancelWithError(net::ERR_BLOCKED_BY_CLIENT);
    }
  }
  void WillRedirectRequest(
      net::RedirectInfo* redirect_info,
      const network::mojom::URLResponseHead& response_head,
      bool* defer,
      network::HttpRequestHeadersUpdateParams* headers_update_params)
      override {
    if (ShouldBlock(redirect_info->new_url, top_site_, *state_)) {
      delegate_->CancelWithError(net::ERR_BLOCKED_BY_CLIENT);
    }
  }

 private:
  const std::string top_site_;
  const scoped_refptr<const ShieldsState> state_;
};

}  // namespace

std::string TopSiteForRequest(
    base::optional_ref<const blink::LocalFrameToken> local_frame_token,
    const network::ResourceRequest& request) {
  // Same-site frame chains carry the top site; no frame lookup needed.
  if (!request.site_for_cookies.IsNull()) {
    return ShieldsState::SiteKey(request.site_for_cookies.RepresentativeUrl());
  }
  // Frames can only be looked up on the main thread; Blink starts some loads
  // on a background thread.
  if (local_frame_token.has_value() && content::RenderThread::IsMainThread()) {
    if (blink::WebLocalFrame* frame =
            blink::WebLocalFrame::FromFrameToken(*local_frame_token)) {
      return ShieldsState::SiteKey(
          url::Origin(frame->Top()->GetSecurityOrigin()));
    }
  }
  if (request.request_initiator) {
    return ShieldsState::SiteKey(*request.request_initiator);
  }
  return std::string();
}

std::unique_ptr<blink::URLLoaderThrottle> MaybeCreateShieldsThrottle(
    const network::ResourceRequest& request,
    const std::string& top_site) {
  scoped_refptr<const ShieldsState> state = ShieldsState::Get();
  if (top_site.empty() || !state->AreShieldsUp(top_site) ||
      !(state->social_google || state->social_facebook ||
        state->social_twitter || state->social_linkedin)) {
    return nullptr;
  }
  return std::make_unique<ShieldsThrottle>(top_site, std::move(state));
}

}  // namespace parallax
