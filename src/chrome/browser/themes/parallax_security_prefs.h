// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_THEMES_PARALLAX_SECURITY_PREFS_H_
#define CHROME_BROWSER_THEMES_PARALLAX_SECURITY_PREFS_H_

#include "components/prefs/pref_change_registrar.h"

class Profile;

namespace user_prefs {
class PrefRegistrySyncable;
}

namespace parallax {

// Per-profile prefs for Settings > Privacy and Settings > Advanced security
// measures, ported from Parallax WebKit. Most are read where they apply
// (pop-up blocker, permission contexts, external protocols, the frame
// throttle, autoplay policy, renderer prefs).
void RegisterPrivacyAndSecurityPrefs(
    user_prefs::PrefRegistrySyncable* registry);

// Applies the measures that work through content settings (Lockdown Mode's
// JavaScript optimizer switch and JavaScript on HTTP pages) now and whenever
// they change.
class SecurityPrefsApplier {
 public:
  explicit SecurityPrefsApplier(Profile* profile);
  SecurityPrefsApplier(const SecurityPrefsApplier&) = delete;
  SecurityPrefsApplier& operator=(const SecurityPrefsApplier&) = delete;
  ~SecurityPrefsApplier();

 private:
  void ApplyLockdown();
  void ApplyJavaScriptOnHttp();

  raw_ptr<Profile> profile_;
  PrefChangeRegistrar registrar_;
};

}  // namespace parallax

#endif  // CHROME_BROWSER_THEMES_PARALLAX_SECURITY_PREFS_H_
