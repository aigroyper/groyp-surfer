// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/common/parallax/social_blocking.h"

#include <string_view>

#include "url/gurl.h"

namespace parallax {

namespace {

bool HostIs(std::string_view host, std::string_view domain) {
  return host == domain ||
         (host.size() > domain.size() && host.ends_with(domain) &&
          host[host.size() - domain.size() - 1] == '.');
}

bool SiteIsAny(std::string_view site,
               std::initializer_list<std::string_view> domains) {
  for (std::string_view domain : domains) {
    if (site == domain) {
      return true;
    }
  }
  return false;
}

bool IsGoogleSite(std::string_view site) {
  return site.starts_with("google.") ||
         SiteIsAny(site, {"youtube.com", "gmail.com", "blogger.com",
                          "googleusercontent.com", "withgoogle.com"});
}

// Facebook plugin paths: /plugins/..., /v18.0/plugins/..., /dialog/...
bool IsFacebookPluginPath(std::string_view path) {
  if (path.starts_with("/plugins/") || path.starts_with("/dialog/")) {
    return true;
  }
  if (path.starts_with("/v")) {
    size_t slash = path.find('/', 1);
    return slash != std::string_view::npos &&
           path.substr(slash).starts_with("/plugins/");
  }
  return false;
}

}  // namespace

SocialService ClassifySocialRequest(const GURL& url,
                                    std::string_view top_site) {
  if (!url.SchemeIsHTTPOrHTTPS() || top_site.empty()) {
    return SocialService::kNone;
  }
  std::string_view host = url.host();
  std::string_view path = url.path();

  if ((host == "accounts.google.com" &&
       (path.starts_with("/gsi/") || path.starts_with("/o/oauth2/iframe"))) ||
      host == "smartlock.google.com" ||
      (host == "apis.google.com" && path.starts_with("/js/platform.js"))) {
    return IsGoogleSite(top_site) ? SocialService::kNone
                                  : SocialService::kGoogle;
  }

  if (host == "connect.facebook.net" ||
      ((host == "www.facebook.com" || host == "facebook.com" ||
        host == "web.facebook.com") &&
       IsFacebookPluginPath(path)) ||
      (host == "staticxx.facebook.com" && path.starts_with("/x/connect/"))) {
    return SiteIsAny(top_site, {"facebook.com", "messenger.com",
                                "instagram.com", "fb.com", "meta.com",
                                "threads.net", "threads.com"})
               ? SocialService::kNone
               : SocialService::kFacebook;
  }

  if (host == "platform.twitter.com" || host == "platform.x.com" ||
      HostIs(host, "syndication.twitter.com") ||
      host == "cdn.syndication.twimg.com" || host == "syndication.x.com" ||
      host == "publish.twitter.com" || host == "publish.x.com") {
    return SiteIsAny(top_site, {"twitter.com", "x.com", "twimg.com"})
               ? SocialService::kNone
               : SocialService::kTwitter;
  }

  if (host == "platform.linkedin.com" ||
      (host == "www.linkedin.com" &&
       (path.starts_with("/embed/") ||
        path.starts_with("/pages-extensions/") ||
        path.starts_with("/countserv/")))) {
    return SiteIsAny(top_site, {"linkedin.com", "licdn.com"})
               ? SocialService::kNone
               : SocialService::kLinkedIn;
  }

  return SocialService::kNone;
}

}  // namespace parallax
