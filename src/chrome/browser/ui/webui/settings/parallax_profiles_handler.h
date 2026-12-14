// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_WEBUI_SETTINGS_PARALLAX_PROFILES_HANDLER_H_
#define CHROME_BROWSER_UI_WEBUI_SETTINGS_PARALLAX_PROFILES_HANDLER_H_

#include <string>

#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/scoped_observation.h"
#include "base/values.h"
#include "chrome/browser/profiles/profile_attributes_storage.h"
#include "chrome/browser/profiles/profile_attributes_storage_observer.h"
#include "chrome/browser/ui/webui/settings/settings_page_ui_handler.h"

class Profile;

namespace settings {

// Parallax: Settings > Profiles, from Parallax WebKit's parallax://profiles.
// Lists the local profiles and creates, renames, opens and deletes them.
// Nothing here signs in anywhere: a profile is a name and its own data.
class ParallaxProfilesHandler : public SettingsPageUIHandler,
                                public ProfileAttributesStorageObserver {
 public:
  explicit ParallaxProfilesHandler(Profile* profile);
  ParallaxProfilesHandler(const ParallaxProfilesHandler&) = delete;
  ParallaxProfilesHandler& operator=(const ParallaxProfilesHandler&) = delete;
  ~ParallaxProfilesHandler() override;

  // SettingsPageUIHandler:
  void RegisterMessages() override;
  void OnJavascriptAllowed() override;
  void OnJavascriptDisallowed() override;

  // ProfileAttributesStorageObserver:
  void OnProfileAdded(const base::FilePath& profile_path) override;
  void OnProfileWasRemoved(const base::FilePath& profile_path,
                           const std::u16string& profile_name) override;
  void OnProfileNameChanged(const base::FilePath& profile_path,
                            const std::u16string& old_profile_name) override;
  void OnProfileIsOmittedChanged(const base::FilePath& profile_path) override;

 private:
  base::ListValue ProfilesList() const;
  void PushProfiles();

  void HandleGetProfiles(const base::ListValue& args);
  void HandleCreateProfile(const base::ListValue& args);
  void HandleRenameProfile(const base::ListValue& args);
  void HandleOpenProfile(const base::ListValue& args);
  void HandleDeleteProfile(const base::ListValue& args);

  const raw_ptr<Profile> profile_;
  base::ScopedObservation<ProfileAttributesStorage,
                          ProfileAttributesStorageObserver>
      storage_observation_{this};
  base::WeakPtrFactory<ParallaxProfilesHandler> weak_factory_{this};
};

}  // namespace settings

#endif  // CHROME_BROWSER_UI_WEBUI_SETTINGS_PARALLAX_PROFILES_HANDLER_H_
