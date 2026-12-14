// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/themes/parallax_security_prefs.h"

#include "base/functional/bind.h"
#include "chrome/browser/content_settings/host_content_settings_map_factory.h"  // nogncheck
#include "chrome/browser/profiles/profile.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/content_settings/core/common/content_settings_pattern.h"
#include "components/pref_registry/pref_registry_syncable.h"
#include "components/prefs/pref_service.h"

namespace parallax {

namespace {

constexpr char kLockdown[] = "parallax.security.lockdown";
constexpr char kNoJavaScriptOnHttp[] = "parallax.security.no_js_on_http";
// Set while Parallax owns the JavaScript optimizer default, so turning
// Lockdown off doesn't undo a choice made on the V8 optimizer page.
constexpr char kLockdownOwnsDefault[] = "parallax.security.lockdown_applied";

// Local addresses keep JavaScript on HTTP, as in Parallax WebKit.
constexpr const char* kLocalHttpPatterns[] = {
    "http://localhost:*",
    "http://127.0.0.1:*",
    "http://[*.]local:*",
};

}  // namespace

void RegisterPrivacyAndSecurityPrefs(
    user_prefs::PrefRegistrySyncable* registry) {
  // Settings > Privacy.
  registry->RegisterBooleanPref("parallax.send_gpc", true);
  // Built-in YouTube ad blocking (chrome/renderer/parallax). RendererUpdater
  // sends it to renderers in DynamicParams.
  registry->RegisterBooleanPref("parallax.block_youtube_ads", true);
  registry->RegisterBooleanPref("parallax.block_autoplay_sound", false);
  // Settings > General > New Tab page: draw each shortcut site's own art.
  registry->RegisterBooleanPref("parallax.ntp.show_site_art", true);
  // Settings > Advanced security measures. All off until turned on.
  registry->RegisterBooleanPref("parallax.security.block_popups", false);
  registry->RegisterBooleanPref("parallax.security.block_third_party_frames",
                                false);
  registry->RegisterBooleanPref(kLockdown, false);
  registry->RegisterBooleanPref(kLockdownOwnsDefault, false);
  registry->RegisterBooleanPref(kNoJavaScriptOnHttp, false);
  registry->RegisterBooleanPref("parallax.security.block_device_access",
                                false);
  registry->RegisterBooleanPref("parallax.security.block_external_apps",
                                false);
  registry->RegisterBooleanPref("parallax.security.block_clipboard_read",
                                false);
}

SecurityPrefsApplier::SecurityPrefsApplier(Profile* profile)
    : profile_(profile) {
  registrar_.Init(profile_->GetPrefs());
  registrar_.Add(kLockdown,
                 base::BindRepeating(&SecurityPrefsApplier::ApplyLockdown,
                                     base::Unretained(this)));
  registrar_.Add(
      kNoJavaScriptOnHttp,
      base::BindRepeating(&SecurityPrefsApplier::ApplyJavaScriptOnHttp,
                          base::Unretained(this)));
  ApplyLockdown();
  ApplyJavaScriptOnHttp();
}

SecurityPrefsApplier::~SecurityPrefsApplier() = default;

void SecurityPrefsApplier::ApplyLockdown() {
  PrefService* prefs = profile_->GetPrefs();
  HostContentSettingsMap* map =
      HostContentSettingsMapFactory::GetForProfile(profile_);
  if (!map) {
    return;
  }
  const bool on = prefs->GetBoolean(kLockdown);
  const bool owned = prefs->GetBoolean(kLockdownOwnsDefault);
  if (on && !owned) {
    map->SetDefaultContentSetting(ContentSettingsType::JAVASCRIPT_OPTIMIZER,
                                  CONTENT_SETTING_BLOCK);
    prefs->SetBoolean(kLockdownOwnsDefault, true);
  } else if (!on && owned) {
    map->SetDefaultContentSetting(ContentSettingsType::JAVASCRIPT_OPTIMIZER,
                                  CONTENT_SETTING_DEFAULT);
    prefs->SetBoolean(kLockdownOwnsDefault, false);
  }
}

void SecurityPrefsApplier::ApplyJavaScriptOnHttp() {
  HostContentSettingsMap* map =
      HostContentSettingsMapFactory::GetForProfile(profile_);
  if (!map) {
    return;
  }
  const bool on = profile_->GetPrefs()->GetBoolean(kNoJavaScriptOnHttp);
  map->SetContentSettingCustomScope(
      ContentSettingsPattern::FromString("http://*"),
      ContentSettingsPattern::Wildcard(), ContentSettingsType::JAVASCRIPT,
      on ? CONTENT_SETTING_BLOCK : CONTENT_SETTING_DEFAULT);
  for (const char* pattern : kLocalHttpPatterns) {
    map->SetContentSettingCustomScope(
        ContentSettingsPattern::FromString(pattern),
        ContentSettingsPattern::Wildcard(), ContentSettingsType::JAVASCRIPT,
        on ? CONTENT_SETTING_ALLOW : CONTENT_SETTING_DEFAULT);
  }
}

}  // namespace parallax
