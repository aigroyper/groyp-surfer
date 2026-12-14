// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/ui/webui/settings/parallax_profiles_handler.h"

#include <optional>
#include <string>
#include <vector>

#include "base/functional/bind.h"
#include "base/i18n/case_conversion.h"
#include "base/json/values_util.h"
#include "base/strings/string_util.h"
#include "base/strings/utf_string_conversions.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_attributes_entry.h"
#include "chrome/browser/profiles/profile_avatar_icon_util.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "chrome/browser/profiles/profile_metrics.h"
#include "chrome/browser/profiles/profile_window.h"
#include "chrome/browser/profiles/profiles_state.h"
#include "chrome/browser/ui/webui/profile_helper.h"
#include "content/public/browser/web_ui.h"

namespace settings {

namespace {

// Same cap as Parallax WebKit's ProfileStore.maxNameLength.
constexpr size_t kMaxNameLength = 40;

ProfileAttributesStorage& Storage() {
  return g_browser_process->profile_manager()->GetProfileAttributesStorage();
}

// The trimmed name, at most kMaxNameLength characters. Empty if nothing is
// left.
std::u16string CleanName(const std::string& name) {
  std::u16string clean;
  base::TrimWhitespace(base::UTF8ToUTF16(name), base::TRIM_ALL, &clean);
  if (clean.size() > kMaxNameLength) {
    clean.resize(kMaxNameLength);
  }
  return clean;
}

std::optional<base::FilePath> PathArg(const base::ListValue& args,
                                      size_t index) {
  if (args.size() <= index) {
    return std::nullopt;
  }
  std::optional<base::FilePath> path = base::ValueToFilePath(args[index]);
  if (!path || !Storage().GetProfileAttributesWithPath(*path)) {
    return std::nullopt;
  }
  return path;
}

}  // namespace

ParallaxProfilesHandler::ParallaxProfilesHandler(Profile* profile)
    : profile_(profile) {}

ParallaxProfilesHandler::~ParallaxProfilesHandler() = default;

void ParallaxProfilesHandler::RegisterMessages() {
  web_ui()->RegisterMessageCallback(
      "parallaxGetProfiles",
      base::BindRepeating(&ParallaxProfilesHandler::HandleGetProfiles,
                          base::Unretained(this)));
  web_ui()->RegisterMessageCallback(
      "parallaxCreateProfile",
      base::BindRepeating(&ParallaxProfilesHandler::HandleCreateProfile,
                          base::Unretained(this)));
  web_ui()->RegisterMessageCallback(
      "parallaxRenameProfile",
      base::BindRepeating(&ParallaxProfilesHandler::HandleRenameProfile,
                          base::Unretained(this)));
  web_ui()->RegisterMessageCallback(
      "parallaxOpenProfile",
      base::BindRepeating(&ParallaxProfilesHandler::HandleOpenProfile,
                          base::Unretained(this)));
  web_ui()->RegisterMessageCallback(
      "parallaxDeleteProfile",
      base::BindRepeating(&ParallaxProfilesHandler::HandleDeleteProfile,
                          base::Unretained(this)));
}

void ParallaxProfilesHandler::OnJavascriptAllowed() {
  storage_observation_.Observe(&Storage());
}

void ParallaxProfilesHandler::OnJavascriptDisallowed() {
  storage_observation_.Reset();
  weak_factory_.InvalidateWeakPtrs();
}

void ParallaxProfilesHandler::OnProfileAdded(const base::FilePath&) {
  PushProfiles();
}

void ParallaxProfilesHandler::OnProfileWasRemoved(const base::FilePath&,
                                                  const std::u16string&) {
  PushProfiles();
}

void ParallaxProfilesHandler::OnProfileNameChanged(const base::FilePath&,
                                                   const std::u16string&) {
  PushProfiles();
}

void ParallaxProfilesHandler::OnProfileIsOmittedChanged(
    const base::FilePath&) {
  PushProfiles();
}

base::ListValue ParallaxProfilesHandler::ProfilesList() const {
  const base::FilePath current = profile_->GetOriginalProfile()->GetPath();
  base::ListValue list;
  for (ProfileAttributesEntry* entry :
       Storage().GetAllProfilesAttributesSortedForDisplay()) {
    // Omitted profiles are half-made ones the user never finished.
    if (entry->IsOmitted()) {
      continue;
    }
    const std::u16string name = entry->GetLocalProfileName();
    list.Append(
        base::DictValue()
            .Set("path", base::FilePathToValue(entry->GetPath()))
            .Set("name", name)
            // The toolbar avatar's letter (avatar_toolbar_button_state_manager).
            .Set("initial", name.empty() ? u"P"
                                         : base::i18n::ToUpper(name.substr(0, 1)))
            .Set("isCurrent", entry->GetPath() == current));
  }
  return list;
}

void ParallaxProfilesHandler::PushProfiles() {
  if (!IsJavascriptAllowed()) {
    return;
  }
  FireWebUIListener("parallax-profiles-changed", ProfilesList());
}

void ParallaxProfilesHandler::HandleGetProfiles(const base::ListValue& args) {
  AllowJavascript();
  CHECK_EQ(1U, args.size());
  ResolveJavascriptCallback(args[0], ProfilesList());
}

// args: [name]. An empty name gets the next "Profile N". The new profile
// opens in its own window, as Chrome's picker does.
void ParallaxProfilesHandler::HandleCreateProfile(const base::ListValue& args) {
  if (args.empty() || !args[0].is_string() ||
      !profiles::IsProfileCreationAllowed()) {
    return;
  }
  std::u16string name = CleanName(args[0].GetString());
  if (name.empty()) {
    name = Storage().ChooseNameForNewProfile();
  }
  ProfileManager::CreateMultiProfileAsync(
      name, profiles::GetPlaceholderAvatarIndex(), /*is_hidden=*/false,
      base::BindOnce([](Profile* profile) {
        if (profile) {
          profiles::SwitchToProfile(profile->GetPath(),
                                    /*always_create=*/true);
        }
      }));
}

// args: [path, name]. An empty name keeps the old one.
void ParallaxProfilesHandler::HandleRenameProfile(const base::ListValue& args) {
  std::optional<base::FilePath> path = PathArg(args, 0);
  if (!path || args.size() < 2 || !args[1].is_string()) {
    return;
  }
  const std::u16string name = CleanName(args[1].GetString());
  if (name.empty()) {
    PushProfiles();
    return;
  }
  Storage().GetProfileAttributesWithPath(*path)->SetLocalProfileName(
      name, /*is_default_name=*/false);
}

// args: [path]. Brings up a window of that profile, opening one if needed.
void ParallaxProfilesHandler::HandleOpenProfile(const base::ListValue& args) {
  if (std::optional<base::FilePath> path = PathArg(args, 0)) {
    profiles::SwitchToProfile(*path, /*always_create=*/false);
  }
}

// args: [path]. Closes the profile's windows and erases its data, as the
// picker's Delete does. The last profile stays.
void ParallaxProfilesHandler::HandleDeleteProfile(const base::ListValue& args) {
  std::optional<base::FilePath> path = PathArg(args, 0);
  if (!path || ProfilesList().size() < 2) {
    return;
  }
  // Deleting the profile this page belongs to closes this page, and `this`
  // with it. Don't touch `this` afterwards.
  webui::DeleteProfileAtPath(*path,
                             ProfileMetrics::DELETE_PROFILE_SETTINGS);
}

}  // namespace settings
