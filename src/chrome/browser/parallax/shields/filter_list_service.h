// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_PARALLAX_SHIELDS_FILTER_LIST_SERVICE_H_
#define CHROME_BROWSER_PARALLAX_SHIELDS_FILTER_LIST_SERVICE_H_

#include <map>
#include <optional>
#include <memory>
#include <string>
#include <vector>

#include "base/files/file_path.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/observer_list.h"
#include "base/observer_list_types.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "base/values.h"
#include "url/gurl.h"

class PrefRegistrySimple;
class PrefService;

namespace base {
class SequencedTaskRunner;
}

namespace network {
class SimpleURLLoader;
}

namespace parallax::shields {

// One subscription in Settings > Shields > Filter lists.
struct FilterList {
  std::string id;
  std::string title;
  std::string description;
  GURL url;
  bool default_on = false;
  bool custom = false;
};

// Parallax's built-in ad and tracker blocker, browser side. Like Brave's
// Shields it runs on a filter engine built into the browser rather than an
// extension: here, Chromium's own subresource filter, which Chromium ships
// but only ever turns on for abusive sites.
//
// This service keeps the filter lists (EasyList, EasyPrivacy, uBlock Origin's
// lists, ...) up to date, turns the enabled ones plus the person's own
// filters into one ruleset, and hands it to the subresource filter's
// RulesetService, which indexes it and sends it to every renderer. Network
// rules block requests; element hiding rules feed the cosmetic filter in the
// renderer (chrome/renderer/parallax/cosmetic_filter.cc). Which pages the
// ruleset applies to is decided per page by ShieldsActivation.
//
// Lists download from their publishers (easylist.to, GitHub Pages, ...)
// without cookies, once a day. Browser-wide, in Local State.
class FilterListService {
 public:
  class Observer : public base::CheckedObserver {
   public:
    // Lists, their state or the custom filters changed.
    virtual void OnFilterListsChanged() = 0;
  };

  static void RegisterLocalStatePrefs(PrefRegistrySimple* registry);

  // Created on first use; lives until the browser quits.
  static FilterListService* Get();

  FilterListService(const FilterListService&) = delete;
  FilterListService& operator=(const FilterListService&) = delete;

  // Called once the browser has started: compiles what's on disk and
  // schedules downloads.
  void Start();

  // Every list, built in and custom, with its state, for Settings.
  base::ListValue GetListsForSettings() const;
  void SetListEnabled(const std::string& id, bool enabled);
  // Adds a list by address. Returns false if it's not http(s) or already
  // there.
  bool AddCustomList(const GURL& url);
  void RemoveCustomList(const std::string& id);

  std::string GetCustomFilters() const;
  void SetCustomFilters(const std::string& filters);

  // Downloads every enabled list now, even ones that are fresh.
  void UpdateNow();

  // Number of rules in the last compiled ruleset (network, element hiding).
  int network_rule_count() const { return network_rule_count_; }
  int cosmetic_rule_count() const { return cosmetic_rule_count_; }

  void AddObserver(Observer* observer);
  void RemoveObserver(Observer* observer);

  // What a compile on the file sequence produced.
  struct CompileResult;

 private:
  friend class base::NoDestructor<FilterListService>;

  struct ListState {
    base::Time updated;
    int rules = 0;
    std::string error;
    bool downloading = false;
  };
  FilterListService();
  ~FilterListService();

  PrefService* local_state() const;
  std::vector<FilterList> AllLists() const;
  const FilterList* FindList(const std::string& id) const;
  bool IsEnabled(const FilterList& list) const;
  base::FilePath ListPath(const FilterList& list) const;

  void LoadState();
  void SaveState();

  void CheckForUpdates(bool force);
  void Download(const FilterList& list, GURL url, int include_depth);
  void OnDownloaded(std::string id,
                    GURL url,
                    int include_depth,
                    std::unique_ptr<network::SimpleURLLoader> loader,
                    std::optional<std::string> body);
  void OnSaved(std::string id, std::vector<GURL> includes, int include_depth);

  // Rebuilds the ruleset from the lists on disk, soon (coalesced).
  void ScheduleCompile();
  void Compile();
  void OnCompiled(std::unique_ptr<CompileResult> result);

  void NotifyChanged();

  base::FilePath dir_;
  scoped_refptr<base::SequencedTaskRunner> file_task_runner_;
  std::map<std::string, ListState> state_;
  std::map<std::string, std::unique_ptr<network::SimpleURLLoader>> loaders_;
  int pending_downloads_ = 0;
  bool compile_after_downloads_ = false;
  bool started_ = false;
  int network_rule_count_ = 0;
  int cosmetic_rule_count_ = 0;
  base::OneShotTimer compile_timer_;
  base::RepeatingTimer update_timer_;
  base::ObserverList<Observer> observers_;
  base::WeakPtrFactory<FilterListService> weak_factory_{this};
};

}  // namespace parallax::shields

#endif  // CHROME_BROWSER_PARALLAX_SHIELDS_FILTER_LIST_SERVICE_H_
