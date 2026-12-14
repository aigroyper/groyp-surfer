// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/parallax/shields/shields_renderer_params.h"

#include <iterator>

#include "base/rand_util.h"
#include "base/supports_user_data.h"
#include "chrome/browser/parallax/shields/shields_settings.h"
#include "chrome/browser/profiles/profile.h"
#include "components/prefs/pref_service.h"

namespace parallax::shields {

namespace {

const char kFarblingKeyUserDataKey[] = "parallax_shields_farbling_key";

// A random value per profile (incognito included) per browser session.
struct FarblingKey : public base::SupportsUserData::Data {
  uint64_t value = base::RandUint64();
};

uint64_t GetFarblingKey(Profile* profile) {
  auto* key =
      static_cast<FarblingKey*>(profile->GetUserData(kFarblingKeyUserDataKey));
  if (!key) {
    auto owned = std::make_unique<FarblingKey>();
    key = owned.get();
    profile->SetUserData(kFarblingKeyUserDataKey, std::move(owned));
  }
  return key->value;
}

constexpr const char* kPrefs[] = {
    kSocialGooglePref,   kSocialFacebookPref,      kSocialTwitterPref,
    kSocialLinkedInPref, kDeAmpPref,               kRejectCookieBannersPref,
    kFingerprintingPref, kSitesPref,
};

}  // namespace

const char* const* RendererParamPrefs(size_t* count) {
  *count = std::size(kPrefs);
  return kPrefs;
}

chrome::mojom::ParallaxShieldsParamsPtr CreateRendererParams(Profile* profile) {
  auto params = chrome::mojom::ParallaxShieldsParams::New();
  if (!profile) {
    return params;
  }
  const PrefService* prefs = profile->GetPrefs();
  params->social_google = prefs->GetBoolean(kSocialGooglePref);
  params->social_facebook = prefs->GetBoolean(kSocialFacebookPref);
  params->social_twitter = prefs->GetBoolean(kSocialTwitterPref);
  params->social_linkedin = prefs->GetBoolean(kSocialLinkedInPref);
  params->de_amp = prefs->GetBoolean(kDeAmpPref);
  params->reject_cookie_banners = prefs->GetBoolean(kRejectCookieBannersPref);
  params->fingerprinting = prefs->GetInteger(kFingerprintingPref);
  params->farbling_key = GetFarblingKey(profile);
  for (const auto [site, value] : prefs->GetDict(kSitesPref)) {
    const base::DictValue* entry = value.GetIfDict();
    if (!entry) {
      continue;
    }
    if (!entry->FindBool(kSiteShields).value_or(true)) {
      params->shields_down_sites.push_back(site);
    }
    if (std::optional<int> fp = entry->FindInt(kSiteFingerprinting)) {
      params->fingerprinting_sites[site] = *fp;
    }
  }
  return params;
}

}  // namespace parallax::shields
