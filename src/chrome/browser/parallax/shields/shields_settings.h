// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_PARALLAX_SHIELDS_SHIELDS_SETTINGS_H_
#define CHROME_BROWSER_PARALLAX_SHIELDS_SHIELDS_SETTINGS_H_

#include <string>
#include <string_view>

#include "base/values.h"
#include "url/gurl.h"

class PrefService;

namespace user_prefs {
class PrefRegistrySyncable;
}

// Parallax Shields settings, per profile, modeled on Brave's
// brave://settings/shields and the per-site Shields panel. Each setting has a
// profile-wide default (Settings > Shields) and an optional override for one
// site (the Shields panel in the toolbar), keyed by registrable domain.
namespace parallax::shields {

// Pref names. Profile prefs unless noted.
inline constexpr char kAdsPref[] = "parallax.shields.ads";
inline constexpr char kFingerprintingPref[] = "parallax.shields.fingerprinting";
inline constexpr char kForgetMePref[] = "parallax.shields.forget_me";
inline constexpr char kBlockScriptsPref[] = "parallax.shields.block_scripts";
inline constexpr char kSocialGooglePref[] = "parallax.shields.social.google";
inline constexpr char kSocialFacebookPref[] =
    "parallax.shields.social.facebook";
inline constexpr char kSocialTwitterPref[] = "parallax.shields.social.twitter";
inline constexpr char kSocialLinkedInPref[] =
    "parallax.shields.social.linkedin";
inline constexpr char kSitesPref[] = "parallax.shields.sites";
inline constexpr char kShowCountPref[] = "parallax.shields.show_count";

inline constexpr char kStripParamsPref[] = "parallax.privacy.strip_params";
inline constexpr char kDebouncePref[] = "parallax.privacy.debounce";
inline constexpr char kDeAmpPref[] = "parallax.privacy.de_amp";
inline constexpr char kReduceLanguagePref[] =
    "parallax.privacy.reduce_language";
inline constexpr char kRejectCookieBannersPref[] =
    "parallax.privacy.reject_cookie_banners";
inline constexpr char kBlockDangerousSitesPref[] =
    "parallax.security.block_dangerous_sites";
// Local State, read at startup: 0 Chromium's default, 1 trim cross-origin
// referrers to the origin (Brave), 2 send none cross-origin, 3 minimal (none
// cross-origin, origin only same-origin).
inline constexpr char kReferrersPref[] = "parallax.privacy.referrers";

// Keys inside one site's entry in kSitesPref.
inline constexpr char kSiteShields[] = "shields";
inline constexpr char kSiteAds[] = "ads";
inline constexpr char kSiteFingerprinting[] = "fp";
inline constexpr char kSiteForgetMe[] = "forget";
// The panel's cookie choice for the site: 0 allowed, 1 cross-site blocked,
// 2 all blocked. The content settings it sets do the blocking.
inline constexpr char kSiteCookies[] = "cookies";

enum class AdsMode { kOff = 0, kStandard = 1, kAggressive = 2 };
enum class FingerprintMode { kOff = 0, kStandard = 1, kStrict = 2 };

void RegisterProfilePrefs(user_prefs::PrefRegistrySyncable* registry);

// The key per-site settings are stored under: the registrable domain
// ("bbc.co.uk"), or the host when there is none (IP addresses, localhost).
// Empty for non-web URLs.
std::string SiteKey(const GURL& url);

// Shields are up for |url|'s site (the master switch in the panel).
bool AreShieldsUp(const PrefService* prefs, const GURL& url);
AdsMode GetAdsMode(const PrefService* prefs, const GURL& url);
FingerprintMode GetFingerprintMode(const PrefService* prefs, const GURL& url);
bool ShouldForgetSite(const PrefService* prefs, const GURL& url);

// One site's overrides, or null.
const base::DictValue* GetSiteOverrides(const PrefService* prefs,
                                        const GURL& url);
// Sets (or, with a none value, removes) one override for |url|'s site.
void SetSiteOverride(PrefService* prefs,
                     const GURL& url,
                     std::string_view key,
                     base::Value value);
void ClearSiteOverrides(PrefService* prefs, const GURL& url);

// Installs the subresource filter activation hook. Call once at startup.
void InstallActivationHook();

}  // namespace parallax::shields

#endif  // CHROME_BROWSER_PARALLAX_SHIELDS_SHIELDS_SETTINGS_H_
