// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/parallax/shields/shields_settings.h"

#include <optional>

#include "base/functional/bind.h"
#include "chrome/browser/profiles/profile.h"
#include "components/pref_registry/pref_registry_syncable.h"
#include "components/prefs/pref_service.h"
#include "components/prefs/scoped_user_pref_update.h"
#include "components/subresource_filter/content/browser/parallax_page_activation_throttle.h"
#include "components/subresource_filter/core/mojom/subresource_filter.mojom.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"
#include "net/base/registry_controlled_domains/registry_controlled_domain.h"

namespace parallax::shields {

namespace {

int ClampMode(std::optional<int> value, int fallback) {
  if (!value || *value < 0 || *value > 2) {
    return fallback;
  }
  return *value;
}

std::optional<subresource_filter::mojom::ActivationState> ComputeActivation(
    content::NavigationHandle* handle) {
  content::WebContents* web_contents = handle->GetWebContents();
  if (!web_contents) {
    return std::nullopt;
  }
  // Fenced frames take their page's setting.
  GURL url = handle->IsInPrimaryMainFrame() || handle->IsInPrerenderedMainFrame()
                 ? handle->GetURL()
                 : web_contents->GetPrimaryMainFrame()->GetLastCommittedURL();
  if (!url.SchemeIsHTTPOrHTTPS()) {
    return std::nullopt;
  }
  Profile* profile =
      Profile::FromBrowserContext(web_contents->GetBrowserContext());
  const PrefService* prefs = profile->GetPrefs();

  subresource_filter::mojom::ActivationState state;
  AdsMode mode = GetAdsMode(prefs, url);
  if (!AreShieldsUp(prefs, url) || mode == AdsMode::kOff) {
    state.activation_level = subresource_filter::mojom::ActivationLevel::kDisabled;
    state.disabled_reason =
        subresource_filter::mojom::SubresourceFilterDisabledReason::kUnknown;
    return state;
  }
  state.activation_level = subresource_filter::mojom::ActivationLevel::kEnabled;
  state.parallax_allow_first_party = mode == AdsMode::kStandard;
  return state;
}

}  // namespace

void RegisterProfilePrefs(user_prefs::PrefRegistrySyncable* registry) {
  // Defaults follow Brave's.
  registry->RegisterIntegerPref(kAdsPref, static_cast<int>(AdsMode::kStandard));
  registry->RegisterIntegerPref(kFingerprintingPref,
                                static_cast<int>(FingerprintMode::kStandard));
  registry->RegisterBooleanPref(kForgetMePref, false);
  registry->RegisterBooleanPref(kBlockScriptsPref, false);
  registry->RegisterBooleanPref(kSocialGooglePref, true);
  registry->RegisterBooleanPref(kSocialFacebookPref, true);
  registry->RegisterBooleanPref(kSocialTwitterPref, false);
  registry->RegisterBooleanPref(kSocialLinkedInPref, false);
  registry->RegisterDictionaryPref(kSitesPref);
  registry->RegisterBooleanPref(kShowCountPref, true);
  registry->RegisterListPref("parallax.shields.forget_pending");
  registry->RegisterBooleanPref("parallax.shields.block_scripts_applied",
                                false);

  registry->RegisterBooleanPref(kStripParamsPref, true);
  registry->RegisterBooleanPref(kDebouncePref, true);
  registry->RegisterBooleanPref(kDeAmpPref, true);
  registry->RegisterBooleanPref(kReduceLanguagePref, true);
  registry->RegisterBooleanPref(kRejectCookieBannersPref, false);
  registry->RegisterBooleanPref(kBlockDangerousSitesPref, true);
}

std::string SiteKey(const GURL& url) {
  if (!url.SchemeIsHTTPOrHTTPS() && !url.SchemeIsWSOrWSS()) {
    return std::string();
  }
  std::string domain = net::registry_controlled_domains::GetDomainAndRegistry(
      url, net::registry_controlled_domains::INCLUDE_PRIVATE_REGISTRIES);
  return domain.empty() ? std::string(url.host()) : domain;
}

const base::DictValue* GetSiteOverrides(const PrefService* prefs,
                                        const GURL& url) {
  std::string key = SiteKey(url);
  if (key.empty()) {
    return nullptr;
  }
  return prefs->GetDict(kSitesPref).FindDict(key);
}

bool AreShieldsUp(const PrefService* prefs, const GURL& url) {
  const base::DictValue* site = GetSiteOverrides(prefs, url);
  return !site || site->FindBool(kSiteShields).value_or(true);
}

AdsMode GetAdsMode(const PrefService* prefs, const GURL& url) {
  int mode = ClampMode(prefs->GetInteger(kAdsPref), 1);
  if (const base::DictValue* site = GetSiteOverrides(prefs, url)) {
    mode = ClampMode(site->FindInt(kSiteAds), mode);
  }
  return static_cast<AdsMode>(mode);
}

FingerprintMode GetFingerprintMode(const PrefService* prefs, const GURL& url) {
  int mode = ClampMode(prefs->GetInteger(kFingerprintingPref), 1);
  if (const base::DictValue* site = GetSiteOverrides(prefs, url)) {
    mode = ClampMode(site->FindInt(kSiteFingerprinting), mode);
  }
  if (!AreShieldsUp(prefs, url)) {
    return FingerprintMode::kOff;
  }
  return static_cast<FingerprintMode>(mode);
}

bool ShouldForgetSite(const PrefService* prefs, const GURL& url) {
  bool forget = prefs->GetBoolean(kForgetMePref);
  if (const base::DictValue* site = GetSiteOverrides(prefs, url)) {
    forget = site->FindBool(kSiteForgetMe).value_or(forget);
  }
  return forget;
}

void SetSiteOverride(PrefService* prefs,
                     const GURL& url,
                     std::string_view key,
                     base::Value value) {
  std::string site = SiteKey(url);
  if (site.empty()) {
    return;
  }
  ScopedDictPrefUpdate update(prefs, kSitesPref);
  base::DictValue* entry = update->EnsureDict(site);
  if (value.is_none()) {
    entry->Remove(key);
  } else {
    entry->Set(key, std::move(value));
  }
  if (entry->empty()) {
    update->Remove(site);
  }
}

void ClearSiteOverrides(PrefService* prefs, const GURL& url) {
  std::string site = SiteKey(url);
  if (site.empty()) {
    return;
  }
  ScopedDictPrefUpdate update(prefs, kSitesPref);
  update->Remove(site);
}

void InstallActivationHook() {
  subresource_filter::SetParallaxActivationCallback(
      base::BindRepeating(&ComputeActivation));
}

}  // namespace parallax::shields
