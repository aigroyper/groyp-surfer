// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_WEBUI_SETTINGS_PARALLAX_SHIELDS_HANDLER_H_
#define CHROME_BROWSER_UI_WEBUI_SETTINGS_PARALLAX_SHIELDS_HANDLER_H_

#include "base/memory/raw_ptr.h"
#include "base/scoped_observation.h"
#include "base/values.h"
#include "chrome/browser/parallax/shields/filter_list_service.h"
#include "chrome/browser/parallax/tor/tor_launcher.h"
#include "chrome/browser/ui/webui/settings/settings_page_ui_handler.h"
#include "components/prefs/pref_change_registrar.h"

class Profile;

namespace settings {

// Settings > Shields: filter lists, custom filters, the cookie mode and the
// sites with their own Shields settings. The page's switches that are plain
// prefs go through settingsPrivate instead.
class ParallaxShieldsHandler
    : public SettingsPageUIHandler,
      public parallax::shields::FilterListService::Observer,
      public parallax::tor::TorLauncher::Observer {
 public:
  explicit ParallaxShieldsHandler(Profile* profile);
  ParallaxShieldsHandler(const ParallaxShieldsHandler&) = delete;
  ParallaxShieldsHandler& operator=(const ParallaxShieldsHandler&) = delete;
  ~ParallaxShieldsHandler() override;

  // SettingsPageUIHandler:
  void RegisterMessages() override;
  void OnJavascriptAllowed() override;
  void OnJavascriptDisallowed() override;

  // FilterListService::Observer:
  void OnFilterListsChanged() override;

  // TorLauncher::Observer:
  void OnTorStateChanged() override;

 private:
  base::DictValue FilterState() const;
  base::ListValue SiteOverrides() const;
  int CookieMode() const;
  base::DictValue TorStatus() const;
  void HandleGetTorStatus(const base::ListValue& args);
  void HandleRestartTor(const base::ListValue& args);

  void HandleGetFilterState(const base::ListValue& args);
  void HandleSetFilterListEnabled(const base::ListValue& args);
  void HandleAddFilterList(const base::ListValue& args);
  void HandleRemoveFilterList(const base::ListValue& args);
  void HandleUpdateFilterLists(const base::ListValue& args);
  void HandleSetCustomFilters(const base::ListValue& args);
  void HandleGetCookieMode(const base::ListValue& args);
  void HandleSetCookieMode(const base::ListValue& args);
  void HandleGetSiteOverrides(const base::ListValue& args);
  void HandleResetSite(const base::ListValue& args);

  const raw_ptr<Profile> profile_;
  PrefChangeRegistrar registrar_;
  base::ScopedObservation<parallax::shields::FilterListService,
                          parallax::shields::FilterListService::Observer>
      lists_observation_{this};
  base::ScopedObservation<parallax::tor::TorLauncher,
                          parallax::tor::TorLauncher::Observer>
      tor_observation_{this};
};

}  // namespace settings

#endif  // CHROME_BROWSER_UI_WEBUI_SETTINGS_PARALLAX_SHIELDS_HANDLER_H_
