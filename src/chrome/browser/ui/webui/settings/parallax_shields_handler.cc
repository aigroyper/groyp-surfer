// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/ui/webui/settings/parallax_shields_handler.h"

#include "base/functional/bind.h"
#include "chrome/browser/content_settings/host_content_settings_map_factory.h"
#include "chrome/browser/parallax/shields/shields_settings.h"
#include "chrome/browser/profiles/profile.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/content_settings/core/browser/cookie_settings.h"
#include "components/content_settings/core/common/pref_names.h"
#include "components/prefs/pref_service.h"
#include "content/public/browser/web_ui.h"
#include "url/gurl.h"

namespace settings {

namespace {

using parallax::shields::FilterListService;

// Settings > Shields > Block cookies: 0 off, 1 cross-site (Chromium's
// third-party cookie blocking), 2 all (cookies blocked by default).
constexpr int kCookiesOff = 0;
constexpr int kCookiesCrossSite = 1;
constexpr int kCookiesAll = 2;

}  // namespace

ParallaxShieldsHandler::ParallaxShieldsHandler(Profile* profile)
    : profile_(profile) {}

ParallaxShieldsHandler::~ParallaxShieldsHandler() = default;

void ParallaxShieldsHandler::RegisterMessages() {
  const auto add = [this](const char* name, auto method) {
    web_ui()->RegisterMessageCallback(
        name, base::BindRepeating(method, base::Unretained(this)));
  };
  add("parallaxShieldsGetFilterState",
      &ParallaxShieldsHandler::HandleGetFilterState);
  add("parallaxShieldsSetFilterListEnabled",
      &ParallaxShieldsHandler::HandleSetFilterListEnabled);
  add("parallaxShieldsAddFilterList",
      &ParallaxShieldsHandler::HandleAddFilterList);
  add("parallaxShieldsRemoveFilterList",
      &ParallaxShieldsHandler::HandleRemoveFilterList);
  add("parallaxShieldsUpdateFilterLists",
      &ParallaxShieldsHandler::HandleUpdateFilterLists);
  add("parallaxShieldsSetCustomFilters",
      &ParallaxShieldsHandler::HandleSetCustomFilters);
  add("parallaxShieldsGetCookieMode",
      &ParallaxShieldsHandler::HandleGetCookieMode);
  add("parallaxShieldsSetCookieMode",
      &ParallaxShieldsHandler::HandleSetCookieMode);
  add("parallaxShieldsGetSiteOverrides",
      &ParallaxShieldsHandler::HandleGetSiteOverrides);
  add("parallaxShieldsResetSite", &ParallaxShieldsHandler::HandleResetSite);
  add("parallaxTorGetStatus", &ParallaxShieldsHandler::HandleGetTorStatus);
  add("parallaxTorRestart", &ParallaxShieldsHandler::HandleRestartTor);
}

void ParallaxShieldsHandler::OnJavascriptAllowed() {
  lists_observation_.Observe(FilterListService::Get());
  tor_observation_.Observe(parallax::tor::TorLauncher::Get());
  registrar_.Init(profile_->GetPrefs());
  registrar_.Add(parallax::shields::kSitesPref,
                 base::BindRepeating(
                     [](ParallaxShieldsHandler* self) {
                       self->FireWebUIListener("parallax-shields-sites-changed",
                                               self->SiteOverrides());
                     },
                     base::Unretained(this)));
}

void ParallaxShieldsHandler::OnJavascriptDisallowed() {
  lists_observation_.Reset();
  tor_observation_.Reset();
  registrar_.RemoveAll();
}

void ParallaxShieldsHandler::OnTorStateChanged() {
  FireWebUIListener("parallax-tor-changed", TorStatus());
}

base::DictValue ParallaxShieldsHandler::TorStatus() const {
  using parallax::tor::TorLauncher;
  TorLauncher* tor = TorLauncher::Get();
  const char* state = "stopped";
  switch (tor->state()) {
    case TorLauncher::State::kStopped:
      state = "stopped";
      break;
    case TorLauncher::State::kStarting:
      state = "starting";
      break;
    case TorLauncher::State::kReady:
      state = "ready";
      break;
    case TorLauncher::State::kFailed:
      state = "failed";
      break;
  }
  return base::DictValue()
      .Set("available", TorLauncher::IsAvailable())
      .Set("state", state)
      .Set("progress", tor->progress())
      .Set("status", tor->status());
}

void ParallaxShieldsHandler::HandleGetTorStatus(const base::ListValue& args) {
  AllowJavascript();
  ResolveJavascriptCallback(args[0], TorStatus());
}

void ParallaxShieldsHandler::HandleRestartTor(const base::ListValue& args) {
  // New bridge settings apply to a running Tor only after a restart.
  if (parallax::tor::TorLauncher::Get()->state() !=
      parallax::tor::TorLauncher::State::kStopped) {
    parallax::tor::TorLauncher::Get()->Restart();
  }
}

void ParallaxShieldsHandler::OnFilterListsChanged() {
  FireWebUIListener("parallax-filter-lists-changed", FilterState());
}

base::DictValue ParallaxShieldsHandler::FilterState() const {
  FilterListService* service = FilterListService::Get();
  return base::DictValue()
      .Set("lists", service->GetListsForSettings())
      .Set("customFilters", service->GetCustomFilters())
      .Set("networkRules", service->network_rule_count())
      .Set("cosmeticRules", service->cosmetic_rule_count());
}

base::ListValue ParallaxShieldsHandler::SiteOverrides() const {
  base::ListValue list;
  for (const auto [site, value] :
       profile_->GetPrefs()->GetDict(parallax::shields::kSitesPref)) {
    if (const base::DictValue* entry = value.GetIfDict()) {
      list.Append(base::DictValue().Set("site", site).Set("settings",
                                                           entry->Clone()));
    }
  }
  return list;
}

int ParallaxShieldsHandler::CookieMode() const {
  HostContentSettingsMap* map =
      HostContentSettingsMapFactory::GetForProfile(profile_);
  if (map && map->GetDefaultContentSetting(ContentSettingsType::COOKIES) ==
                 CONTENT_SETTING_BLOCK) {
    return kCookiesAll;
  }
  auto mode = static_cast<content_settings::CookieControlsMode>(
      profile_->GetPrefs()->GetInteger(prefs::kCookieControlsMode));
  return mode == content_settings::CookieControlsMode::kOff ? kCookiesOff
                                                            : kCookiesCrossSite;
}

void ParallaxShieldsHandler::HandleGetFilterState(const base::ListValue& args) {
  AllowJavascript();
  ResolveJavascriptCallback(args[0], FilterState());
}

void ParallaxShieldsHandler::HandleSetFilterListEnabled(
    const base::ListValue& args) {
  if (args.size() < 2 || !args[0].is_string() || !args[1].is_bool()) {
    return;
  }
  FilterListService::Get()->SetListEnabled(args[0].GetString(),
                                           args[1].GetBool());
}

void ParallaxShieldsHandler::HandleAddFilterList(const base::ListValue& args) {
  AllowJavascript();
  bool added = args.size() >= 2 && args[1].is_string() &&
               FilterListService::Get()->AddCustomList(GURL(args[1].GetString()));
  ResolveJavascriptCallback(args[0], base::Value(added));
}

void ParallaxShieldsHandler::HandleRemoveFilterList(
    const base::ListValue& args) {
  if (!args.empty() && args[0].is_string()) {
    FilterListService::Get()->RemoveCustomList(args[0].GetString());
  }
}

void ParallaxShieldsHandler::HandleUpdateFilterLists(
    const base::ListValue& args) {
  FilterListService::Get()->UpdateNow();
}

void ParallaxShieldsHandler::HandleSetCustomFilters(
    const base::ListValue& args) {
  if (!args.empty() && args[0].is_string()) {
    FilterListService::Get()->SetCustomFilters(args[0].GetString());
  }
}

void ParallaxShieldsHandler::HandleGetCookieMode(const base::ListValue& args) {
  AllowJavascript();
  ResolveJavascriptCallback(args[0], base::Value(CookieMode()));
}

void ParallaxShieldsHandler::HandleSetCookieMode(const base::ListValue& args) {
  if (args.empty() || !args[0].is_int()) {
    return;
  }
  const int mode = args[0].GetInt();
  HostContentSettingsMap* map =
      HostContentSettingsMapFactory::GetForProfile(profile_);
  if (!map) {
    return;
  }
  map->SetDefaultContentSetting(
      ContentSettingsType::COOKIES,
      mode == kCookiesAll ? CONTENT_SETTING_BLOCK : CONTENT_SETTING_DEFAULT);
  profile_->GetPrefs()->SetInteger(
      prefs::kCookieControlsMode,
      static_cast<int>(mode == kCookiesOff
                           ? content_settings::CookieControlsMode::kOff
                           : content_settings::CookieControlsMode::
                                 kBlockThirdParty));
}

void ParallaxShieldsHandler::HandleGetSiteOverrides(
    const base::ListValue& args) {
  AllowJavascript();
  ResolveJavascriptCallback(args[0], SiteOverrides());
}

void ParallaxShieldsHandler::HandleResetSite(const base::ListValue& args) {
  if (args.empty() || !args[0].is_string()) {
    return;
  }
  parallax::shields::ClearSiteOverrides(
      profile_->GetPrefs(), GURL("https://" + args[0].GetString() + "/"));
}

}  // namespace settings
