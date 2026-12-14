// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_WEBUI_SETTINGS_PARALLAX_UPDATE_HANDLER_H_
#define CHROME_BROWSER_UI_WEBUI_SETTINGS_PARALLAX_UPDATE_HANDLER_H_

#include <string>

#include "base/memory/weak_ptr.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "base/values.h"
#include "chrome/browser/ui/webui/settings/settings_page_ui_handler.h"

namespace settings {

// Parallax: About Parallax > Update from Source, in place of Comet's
// "Check for update". Runs <source>/scripts/update-from-source.sh, which
// builds while Parallax keeps running; on success Parallax quits, the script
// installs the new build into /Applications and reopens it.
class ParallaxUpdateHandler : public SettingsPageUIHandler {
 public:
  ParallaxUpdateHandler();
  ParallaxUpdateHandler(const ParallaxUpdateHandler&) = delete;
  ParallaxUpdateHandler& operator=(const ParallaxUpdateHandler&) = delete;
  ~ParallaxUpdateHandler() override;

  // SettingsPageUIHandler:
  void RegisterMessages() override;
  void OnJavascriptAllowed() override {}
  void OnJavascriptDisallowed() override;

 private:
  void HandleGetInfo(const base::ListValue& args);
  // source_build_number, then whether an update is already running, then the
  // ninja counts (done, total) and the current build step.
  void OnUpdateInfo(std::string callback_id,
                    int source_build_number,
                    bool updating,
                    int done,
                    int total,
                    std::string step);
  void HandleUpdate(const base::ListValue& args);
  void OnUpdateFinished(std::string callback_id, bool ok, std::string output);

  // While a build is running, read the newest `[done/total]` line from
  // build/rebuild.log about once a second and push it to the About page.
  void StartProgressWatch(base::Time not_before);
  void PollProgress();
  void OnProgress(bool active, int done, int total, std::string step);

  base::RepeatingTimer progress_timer_;
  // Ignore a rebuild.log left by an earlier build. A null time accepts the
  // log as it is, which is what a page opened mid-update wants.
  base::Time progress_not_before_;
  // The launchd job's plist appears a moment after Update is clicked. Don't
  // treat "not running yet" as "the build ended".
  bool saw_update_running_ = false;
  int last_done_ = -1;
  int last_total_ = -1;
  std::string last_step_;

  base::WeakPtrFactory<ParallaxUpdateHandler> weak_factory_{this};
};

}  // namespace settings

#endif  // CHROME_BROWSER_UI_WEBUI_SETTINGS_PARALLAX_UPDATE_HANDLER_H_
