// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_PARALLAX_SHIELDS_PROFILE_SHIELDS_H_
#define CHROME_BROWSER_PARALLAX_SHIELDS_PROFILE_SHIELDS_H_

#include <map>
#include <string>

#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/observer_list.h"
#include "base/observer_list_types.h"
#include "base/supports_user_data.h"
#include "chrome/browser/profiles/profile_observer.h"
#include "components/prefs/pref_change_registrar.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/browser/web_contents_user_data.h"

class Profile;

namespace parallax::shields {

// Per-profile Shields work that isn't tied to one page:
//  - "Block scripts": JavaScript's default in Site settings follows it.
//  - "Forget me when I close this site", as in Brave: once the last tab on a
//    site closes or leaves it, that site's cookies and storage are deleted.
//    Sites still waiting when Parallax quits are cleared at the next start.
class ProfileShields : public base::SupportsUserData::Data,
                       public ProfileObserver {
 public:
  static ProfileShields* Get(Profile* profile);

  explicit ProfileShields(Profile* profile);
  ProfileShields(const ProfileShields&) = delete;
  ProfileShields& operator=(const ProfileShields&) = delete;
  ~ProfileShields() override;

  // A tab started or stopped showing |site| (a registrable domain).
  void AddTab(const std::string& site);
  void RemoveTab(const std::string& site, const GURL& last_url);

  // Clears |site|'s data now.
  void ForgetSite(const std::string& site);

  // ProfileObserver: user data outlives the profile's prefs, so let go of
  // them first.
  void OnProfileWillBeDestroyed(Profile* profile) override;

 private:
  void ApplyBlockScripts();
  void ForgetIfStillClosed(const std::string& site);
  void ForgetPending();

  raw_ptr<Profile> profile_;
  PrefChangeRegistrar registrar_;
  std::map<std::string, int> open_tabs_;
  base::WeakPtrFactory<ProfileShields> weak_factory_{this};
};

// Tells ProfileShields which site each tab shows, and keeps the tab's count
// of blocked items for the Shields button.
class ShieldsTabHelper
    : public content::WebContentsObserver,
      public content::WebContentsUserData<ShieldsTabHelper> {
 public:
  class Observer : public base::CheckedObserver {
   public:
    virtual void OnShieldsCountChanged() = 0;
    // The tab is going away: stop observing it.
    virtual void OnShieldsTabHelperDestroying() {}
  };

  ShieldsTabHelper(const ShieldsTabHelper&) = delete;
  ShieldsTabHelper& operator=(const ShieldsTabHelper&) = delete;
  ~ShieldsTabHelper() override;

  // Routes the subresource filter's per-page counts to tabs. Call once.
  static void InstallCountHook();

  int blocked_count() const { return blocked_count_; }
  void SetBlockedCount(int count);
  void AddObserver(Observer* observer) { observers_.AddObserver(observer); }
  void RemoveObserver(Observer* observer) {
    observers_.RemoveObserver(observer);
  }

  // content::WebContentsObserver:
  void PrimaryPageChanged(content::Page& page) override;
  void WebContentsDestroyed() override;

 private:
  friend class content::WebContentsUserData<ShieldsTabHelper>;
  explicit ShieldsTabHelper(content::WebContents* web_contents);
  void SetSite(const GURL& url);

  std::string site_;
  GURL last_url_;
  int blocked_count_ = 0;
  base::ObserverList<Observer> observers_;
  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

}  // namespace parallax::shields

#endif  // CHROME_BROWSER_PARALLAX_SHIELDS_PROFILE_SHIELDS_H_
