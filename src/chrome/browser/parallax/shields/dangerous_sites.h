// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_PARALLAX_SHIELDS_DANGEROUS_SITES_H_
#define CHROME_BROWSER_PARALLAX_SHIELDS_DANGEROUS_SITES_H_

#include <memory>
#include <string>
#include <unordered_set>

#include "base/files/file_path.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "content/public/browser/navigation_throttle.h"

namespace network {
class SimpleURLLoader;
}

namespace parallax::shields {

// Parallax's stand-in for Safe Browsing, which would send what you visit to
// Google: lists of phishing and malware domains from abuse.ch's URLhaus and
// the phishing feeds (OpenPhish, PhishTank) that malware-filter publishes,
// downloaded twice a day and checked locally. Nothing about the pages you
// open leaves the browser.
class DangerousSites {
 public:
  static DangerousSites* Get();

  DangerousSites(const DangerousSites&) = delete;
  DangerousSites& operator=(const DangerousSites&) = delete;

  // Loads the copies on disk and schedules downloads.
  void Start();

  // "phishing", "malware", or empty when |host| (or a domain it's under) is
  // on no list.
  std::string Check(std::string_view host) const;

  size_t size() const { return phishing_.size() + malware_.size(); }
  base::Time updated() const { return updated_; }

 private:
  friend class base::NoDestructor<DangerousSites>;
  DangerousSites();
  ~DangerousSites();

  void Update();
  void OnDownloaded(size_t index,
                    std::unique_ptr<network::SimpleURLLoader> loader,
                    std::optional<std::string> body);
  void OnLoaded(size_t index, std::unordered_set<std::string> hosts);

  base::FilePath dir_;
  std::unordered_set<std::string> phishing_;
  std::unordered_set<std::string> malware_;
  base::Time updated_;
  base::RepeatingTimer timer_;
  bool started_ = false;
  base::WeakPtrFactory<DangerousSites> weak_factory_{this};
};

// Shows a warning instead of a page on a dangerous-site list, when Settings >
// Privacy > Block dangerous sites is on. "Visit anyway" lets the site through
// for the rest of the session.
class DangerousSiteThrottle : public content::NavigationThrottle {
 public:
  static void MaybeCreateAndAdd(content::NavigationThrottleRegistry& registry);

  explicit DangerousSiteThrottle(content::NavigationThrottleRegistry& registry);
  ~DangerousSiteThrottle() override;

  ThrottleCheckResult WillStartRequest() override;
  ThrottleCheckResult WillRedirectRequest() override;
  const char* GetNameForLogging() override;

 private:
  ThrottleCheckResult Check();
};

}  // namespace parallax::shields

#endif  // CHROME_BROWSER_PARALLAX_SHIELDS_DANGEROUS_SITES_H_
