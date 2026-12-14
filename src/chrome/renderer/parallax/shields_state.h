// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_RENDERER_PARALLAX_SHIELDS_STATE_H_
#define CHROME_RENDERER_PARALLAX_SHIELDS_STATE_H_

#include <cstdint>
#include <string>
#include <string_view>

#include "base/containers/flat_map.h"
#include "base/containers/flat_set.h"
#include "base/memory/ref_counted.h"
#include "chrome/common/renderer_configuration.mojom-forward.h"

class GURL;

namespace url {
class Origin;
}

namespace parallax {

// The Shields settings this renderer process applies (its profile's), as an
// immutable snapshot that any thread can read without copying.
class ShieldsState : public base::RefCountedThreadSafe<ShieldsState> {
 public:
  // The current snapshot. Never null.
  static scoped_refptr<const ShieldsState> Get();
  // Called when the browser sends new settings.
  static void Update(const chrome::mojom::ParallaxShieldsParams& params);

  // Registrable domain of |url| or |origin|, as the browser keys sites.
  static std::string SiteKey(const GURL& url);
  static std::string SiteKey(const url::Origin& origin);

  ShieldsState();

  bool AreShieldsUp(std::string_view site) const;
  // 0 off, 1 standard, 2 strict.
  int FingerprintMode(std::string_view site) const;
  // Nonzero, stable for |site| this session, unrelated across sites.
  uint64_t FarblingSeed(std::string_view site) const;

  bool social_google = true;
  bool social_facebook = true;
  bool social_twitter = false;
  bool social_linkedin = false;
  bool de_amp = true;
  bool reject_cookie_banners = false;

 private:
  friend class base::RefCountedThreadSafe<ShieldsState>;
  ~ShieldsState();

  int fingerprinting_ = 1;
  uint64_t farbling_key_ = 0;
  base::flat_set<std::string> shields_down_;
  base::flat_map<std::string, int> fingerprinting_sites_;
};

}  // namespace parallax

#endif  // CHROME_RENDERER_PARALLAX_SHIELDS_STATE_H_
