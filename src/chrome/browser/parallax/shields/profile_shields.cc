// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/parallax/shields/profile_shields.h"

#include "base/functional/bind.h"
#include "base/task/sequenced_task_runner.h"
#include "chrome/browser/browsing_data/chrome_browsing_data_remover_constants.h"
#include "chrome/browser/content_settings/host_content_settings_map_factory.h"
#include "chrome/browser/parallax/shields/shields_settings.h"
#include "chrome/browser/profiles/profile.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/prefs/pref_registry_simple.h"
#include "components/prefs/pref_service.h"
#include "components/prefs/scoped_user_pref_update.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/browsing_data_filter_builder.h"
#include "content/public/browser/browsing_data_remover.h"
#include "content/public/browser/page.h"
#include "components/subresource_filter/content/browser/parallax_page_activation_throttle.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"

namespace parallax::shields {

namespace {

const char kUserDataKey[] = "parallax_profile_shields";
// Sites waiting to be forgotten, so a quit doesn't skip them.
constexpr char kPendingPref[] = "parallax.shields.forget_pending";
// Set while Shields own JavaScript's default, so turning Block scripts off
// doesn't undo a choice made in Site settings.
constexpr char kScriptsOwnedPref[] = "parallax.shields.block_scripts_applied";

// Grace period, so moving between pages on a site in one tab, or closing a
// tab and reopening it, doesn't sign you out.
constexpr base::TimeDelta kForgetDelay = base::Seconds(15);

}  // namespace

// static
ProfileShields* ProfileShields::Get(Profile* profile) {
  if (!profile || profile->IsOffTheRecord()) {
    // Private windows forget everything on their own.
    return nullptr;
  }
  auto* shields =
      static_cast<ProfileShields*>(profile->GetUserData(kUserDataKey));
  if (!shields) {
    auto owned = std::make_unique<ProfileShields>(profile);
    shields = owned.get();
    profile->SetUserData(kUserDataKey, std::move(owned));
  }
  return shields;
}

ProfileShields::ProfileShields(Profile* profile) : profile_(profile) {
  profile_->AddObserver(this);
  registrar_.Init(profile_->GetPrefs());
  registrar_.Add(kBlockScriptsPref,
                 base::BindRepeating(&ProfileShields::ApplyBlockScripts,
                                     base::Unretained(this)));
  ApplyBlockScripts();
  base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
      FROM_HERE,
      base::BindOnce(&ProfileShields::ForgetPending,
                     weak_factory_.GetWeakPtr()),
      base::Seconds(3));
}

ProfileShields::~ProfileShields() {
  if (profile_) {
    profile_->RemoveObserver(this);
  }
}

void ProfileShields::OnProfileWillBeDestroyed(Profile* profile) {
  weak_factory_.InvalidateWeakPtrs();
  registrar_.RemoveAll();
  profile_->RemoveObserver(this);
  profile_ = nullptr;
}

void ProfileShields::ApplyBlockScripts() {
  PrefService* prefs = profile_->GetPrefs();
  HostContentSettingsMap* map =
      HostContentSettingsMapFactory::GetForProfile(profile_);
  if (!map) {
    return;
  }
  const bool on = prefs->GetBoolean(kBlockScriptsPref);
  const bool owned = prefs->GetBoolean(kScriptsOwnedPref);
  if (on && !owned) {
    map->SetDefaultContentSetting(ContentSettingsType::JAVASCRIPT,
                                  CONTENT_SETTING_BLOCK);
    prefs->SetBoolean(kScriptsOwnedPref, true);
  } else if (!on && owned) {
    map->SetDefaultContentSetting(ContentSettingsType::JAVASCRIPT,
                                  CONTENT_SETTING_DEFAULT);
    prefs->SetBoolean(kScriptsOwnedPref, false);
  }
}

void ProfileShields::AddTab(const std::string& site) {
  if (!profile_) {
    return;
  }
  if (!site.empty()) {
    ++open_tabs_[site];
  }
}

void ProfileShields::RemoveTab(const std::string& site, const GURL& last_url) {
  if (!profile_) {
    return;
  }
  auto it = open_tabs_.find(site);
  if (site.empty() || it == open_tabs_.end()) {
    return;
  }
  if (--it->second > 0) {
    return;
  }
  open_tabs_.erase(it);
  if (!ShouldForgetSite(profile_->GetPrefs(), last_url)) {
    return;
  }
  {
    ScopedListPrefUpdate update(profile_->GetPrefs(), kPendingPref);
    if (!std::ranges::contains(*update, base::Value(site))) {
      update->Append(site);
    }
  }
  base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
      FROM_HERE,
      base::BindOnce(&ProfileShields::ForgetIfStillClosed,
                     weak_factory_.GetWeakPtr(), site),
      kForgetDelay);
}

void ProfileShields::ForgetIfStillClosed(const std::string& site) {
  if (open_tabs_.contains(site)) {
    return;
  }
  ForgetSite(site);
}

void ProfileShields::ForgetPending() {
  std::vector<std::string> sites;
  for (const base::Value& value :
       profile_->GetPrefs()->GetList(kPendingPref)) {
    if (value.is_string() && !open_tabs_.contains(value.GetString())) {
      sites.push_back(value.GetString());
    }
  }
  for (const std::string& site : sites) {
    ForgetSite(site);
  }
}

void ProfileShields::ForgetSite(const std::string& site) {
  {
    ScopedListPrefUpdate update(profile_->GetPrefs(), kPendingPref);
    update->EraseValue(base::Value(site));
  }
  auto filter = content::BrowsingDataFilterBuilder::Create(
      content::BrowsingDataFilterBuilder::Mode::kDelete);
  filter->AddRegisterableDomain(site);
  profile_->GetBrowsingDataRemover()->RemoveWithFilter(
      base::Time(), base::Time::Max(),
      chrome_browsing_data_remover::DATA_TYPE_SITE_DATA,
      content::BrowsingDataRemover::ORIGIN_TYPE_UNPROTECTED_WEB |
          content::BrowsingDataRemover::ORIGIN_TYPE_PROTECTED_WEB,
      std::move(filter));
}

ShieldsTabHelper::ShieldsTabHelper(content::WebContents* web_contents)
    : content::WebContentsObserver(web_contents),
      content::WebContentsUserData<ShieldsTabHelper>(*web_contents) {
  // Make sure the profile's Shields (Block scripts) are set up early.
  ProfileShields::Get(
      Profile::FromBrowserContext(web_contents->GetBrowserContext()));
}

ShieldsTabHelper::~ShieldsTabHelper() {
  for (Observer& observer : observers_) {
    observer.OnShieldsTabHelperDestroying();
  }
}

void ShieldsTabHelper::SetSite(const GURL& url) {
  std::string site = SiteKey(url);
  if (site == site_) {
    last_url_ = url;
    return;
  }
  ProfileShields* shields = ProfileShields::Get(
      Profile::FromBrowserContext(web_contents()->GetBrowserContext()));
  if (shields) {
    shields->AddTab(site);
    shields->RemoveTab(site_, last_url_);
  }
  site_ = site;
  last_url_ = url;
}

void ShieldsTabHelper::PrimaryPageChanged(content::Page& page) {
  SetSite(page.GetMainDocument().GetLastCommittedURL());
  SetBlockedCount(0);
}

void ShieldsTabHelper::SetBlockedCount(int count) {
  if (count == blocked_count_) {
    return;
  }
  blocked_count_ = count;
  for (Observer& observer : observers_) {
    observer.OnShieldsCountChanged();
  }
}

// static
void ShieldsTabHelper::InstallCountHook() {
  subresource_filter::SetParallaxBlockedCountCallback(
      base::BindRepeating([](content::Page& page, int count) {
        if (!page.IsPrimary()) {
          return;
        }
        content::WebContents* web_contents =
            content::WebContents::FromRenderFrameHost(&page.GetMainDocument());
        if (auto* helper = ShieldsTabHelper::FromWebContents(web_contents)) {
          helper->SetBlockedCount(count);
        }
      }));
}

void ShieldsTabHelper::WebContentsDestroyed() {
  SetSite(GURL());
}

WEB_CONTENTS_USER_DATA_KEY_IMPL(ShieldsTabHelper);

}  // namespace parallax::shields
