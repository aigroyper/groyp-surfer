// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/renderer/parallax/shields_state.h"

#include "base/hash/hash.h"
#include "base/no_destructor.h"
#include "base/rand_util.h"
#include "base/synchronization/lock.h"
#include "chrome/common/renderer_configuration.mojom.h"
#include "net/base/registry_controlled_domains/registry_controlled_domain.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace parallax {

namespace {

base::Lock& StateLock() {
  static base::NoDestructor<base::Lock> lock;
  return *lock;
}

scoped_refptr<const ShieldsState>& CurrentState() {
  static base::NoDestructor<scoped_refptr<const ShieldsState>> state(
      base::MakeRefCounted<ShieldsState>());
  return *state;
}

}  // namespace

// static
scoped_refptr<const ShieldsState> ShieldsState::Get() {
  base::AutoLock lock(StateLock());
  return CurrentState();
}

// static
void ShieldsState::Update(const chrome::mojom::ParallaxShieldsParams& params) {
  auto state = base::MakeRefCounted<ShieldsState>();
  state->social_google = params.social_google;
  state->social_facebook = params.social_facebook;
  state->social_twitter = params.social_twitter;
  state->social_linkedin = params.social_linkedin;
  state->de_amp = params.de_amp;
  state->reject_cookie_banners = params.reject_cookie_banners;
  state->fingerprinting_ = params.fingerprinting;
  state->farbling_key_ = params.farbling_key;
  state->shields_down_ = base::flat_set<std::string>(
      params.shields_down_sites.begin(), params.shields_down_sites.end());
  state->fingerprinting_sites_ = base::flat_map<std::string, int>(
      params.fingerprinting_sites.begin(), params.fingerprinting_sites.end());
  base::AutoLock lock(StateLock());
  CurrentState() = std::move(state);
}

// static
std::string ShieldsState::SiteKey(const GURL& url) {
  if (!url.SchemeIsHTTPOrHTTPS() && !url.SchemeIsWSOrWSS()) {
    return std::string();
  }
  std::string domain = net::registry_controlled_domains::GetDomainAndRegistry(
      url, net::registry_controlled_domains::INCLUDE_PRIVATE_REGISTRIES);
  return domain.empty() ? std::string(url.host()) : domain;
}

// static
std::string ShieldsState::SiteKey(const url::Origin& origin) {
  if (origin.opaque()) {
    return SiteKey(origin.GetTupleOrPrecursorTupleIfOpaque().GetURL());
  }
  return SiteKey(origin.GetURL());
}

ShieldsState::ShieldsState()
    // Until the browser's settings arrive, a key no other process shares.
    : farbling_key_(base::RandUint64()) {}

ShieldsState::~ShieldsState() = default;

bool ShieldsState::AreShieldsUp(std::string_view site) const {
  return site.empty() || !shields_down_.contains(site);
}

int ShieldsState::FingerprintMode(std::string_view site) const {
  if (!AreShieldsUp(site)) {
    return 0;
  }
  auto it = fingerprinting_sites_.find(site);
  int mode = it == fingerprinting_sites_.end() ? fingerprinting_ : it->second;
  return mode < 0 || mode > 2 ? 1 : mode;
}

uint64_t ShieldsState::FarblingSeed(std::string_view site) const {
  uint64_t seed = base::HashInts64(farbling_key_, base::FastHash(site));
  return seed ? seed : 1;
}

}  // namespace parallax
