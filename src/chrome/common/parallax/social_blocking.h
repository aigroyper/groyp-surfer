// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_COMMON_PARALLAX_SOCIAL_BLOCKING_H_
#define CHROME_COMMON_PARALLAX_SOCIAL_BLOCKING_H_

#include <string_view>

class GURL;

namespace parallax {

// Parallax Shields > Social media blocking, as in Brave: sign-in buttons and
// embedded posts other sites load from these services, which let the service
// see where its users go.
enum class SocialService {
  kNone,
  kGoogle,    // "Sign in with Google" (Google Identity Services).
  kFacebook,  // Facebook SDK, Like buttons, embedded posts.
  kTwitter,   // Embedded posts and timelines from X (Twitter).
  kLinkedIn,  // LinkedIn embeds and buttons.
};

// The service |url| belongs to when it's that service's sign-in or embed code
// loaded on |top_site| (a registrable domain), and |top_site| isn't the
// service itself. Otherwise kNone.
SocialService ClassifySocialRequest(const GURL& url, std::string_view top_site);

}  // namespace parallax

#endif  // CHROME_COMMON_PARALLAX_SOCIAL_BLOCKING_H_
