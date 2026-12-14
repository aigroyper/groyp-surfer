// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/parallax/tor/tor_window.h"

#include <string>
#include <vector>

#include "base/base64.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/escape.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/strcat.h"
#include "base/task/sequenced_task_runner.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/parallax/tor/tor_launcher.h"
#include "chrome/browser/preloading/preloading_prefs.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/browser.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface_iterator.h"
#include "chrome/browser/ui/navigator/browser_navigator.h"
#include "chrome/browser/ui/navigator/browser_navigator_params.h"
#include "chrome/browser/ui/browser_window.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "chrome/common/pref_names.h"
#include "chrome/common/webui_url_constants.h"
#include "components/prefs/pref_service.h"
#include "components/proxy_config/proxy_config_dictionary.h"
#include "components/proxy_config/proxy_config_pref_names.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/navigation_throttle.h"
#include "content/public/browser/navigation_throttle_registry.h"
#include "content/public/browser/web_contents.h"
#include "net/http/http_response_headers.h"
#include "ui/base/page_transition_types.h"
#include "ui/base/window_open_disposition.h"
#include "url/gurl.h"

namespace parallax::tor {

namespace {

// Nothing listens here (the discard port): connections fail at once.
constexpr char kClosedProxy[] = "socks5://127.0.0.1:9";

const Profile::OTRProfileID& TorID() {
  static base::NoDestructor<Profile::OTRProfileID> id(
      Profile::OTRProfileID::CreateUnique("Parallax::Tor"));
  return *id;
}

void SetProxy(Profile* tor_profile, const std::string& server) {
  tor_profile->GetPrefs()->SetDict(
      proxy_config::prefs::kProxy,
      ProxyConfigDictionary::CreateFixedServers(server, std::string()));
}

// Settings that would otherwise leak around Tor or identify the window.
void HardenProfile(Profile* tor_profile) {
  PrefService* prefs = tor_profile->GetPrefs();
  // WebRTC may only use the proxy, which it can't over SOCKS: no UDP leaks.
  prefs->SetString(prefs::kWebRTCIPHandlingPolicy, "disable_non_proxied_udp");
  // No DNS prefetching or preconnecting outside the proxy.
  prefetch::SetPreloadPagesState(prefs, prefetch::PreloadPagesState::kNoPreloading);
  prefs->SetBoolean("parallax.privacy.reduce_language", true);
}

std::string ConnectingPage() {
  TorLauncher* tor = TorLauncher::Get();
  const bool failed = tor->state() == TorLauncher::State::kFailed;
  std::string status = base::EscapeForHTML(tor->status());
  std::string html = base::StrCat({R"HTML(<!doctype html><html><head>
<meta charset="utf-8"><title>Connecting to Tor</title>
<style>
:root{color-scheme:dark;font:15px/1.5 -apple-system,system-ui,sans-serif}
body{margin:0;min-height:100vh;display:grid;place-items:center;
background:#161616;color:#eee}
main{max-width:460px;padding:32px;text-align:center}
h1{font-size:22px;margin:0 0 8px}
.bar{height:6px;border-radius:3px;background:#2c2c2c;overflow:hidden;
margin:20px 0 10px}
.bar div{height:100%;background:#B5A5FF;width:)HTML",
      base::NumberToString(tor->progress()), R"HTML(%}
p{opacity:.7;margin:0}
</style></head><body><main>
<h1>)HTML",
      failed ? "Couldn't connect to Tor" : "Connecting to Tor…",
      R"HTML(</h1>
<div class="bar"><div></div></div>
<p>)HTML",
      status, R"HTML(</p>
</main></body></html>)HTML"});
  return "data:text/html;charset=utf-8;base64," + base::Base64Encode(html);
}

// Keeps Tor windows' proxy and connecting pages in step with tor.
class TorWindowManager : public TorLauncher::Observer {
 public:
  static TorWindowManager* Get() {
    static base::NoDestructor<TorWindowManager> manager;
    return manager.get();
  }

  void Open(Profile* original) {
    Profile* tor_profile =
        original->GetOffTheRecordProfile(TorID(), /*create_if_needed=*/true);
    if (!tor_profile) {
      return;
    }
    HardenProfile(tor_profile);
    if (!observing_) {
      TorLauncher::Get()->AddObserver(this);
      observing_ = true;
    }
    TorLauncher* tor = TorLauncher::Get();
    if (tor->state() == TorLauncher::State::kReady) {
      SetProxy(tor_profile, base::StrCat({"socks5://127.0.0.1:",
                                          base::NumberToString(
                                              tor->socks_port())}));
    } else {
      // Fail closed until Tor is up.
      SetProxy(tor_profile, kClosedProxy);
      tor->Start();
    }
    profiles_.push_back(tor_profile->GetWeakPtr());

    GURL url = tor->state() == TorLauncher::State::kReady
                   ? GURL(chrome::kChromeUINewTabURL)
                   : GURL(ConnectingPage());
    NavigateParams params(tor_profile, url, ui::PAGE_TRANSITION_AUTO_TOPLEVEL);
    params.disposition = WindowOpenDisposition::NEW_WINDOW;
    Navigate(&params);
  }

  // TorLauncher::Observer:
  void OnTorStateChanged() override {
    TorLauncher* tor = TorLauncher::Get();
    const bool ready = tor->state() == TorLauncher::State::kReady;
    std::string proxy = ready ? base::StrCat({"socks5://127.0.0.1:",
                                              base::NumberToString(
                                                  tor->socks_port())})
                              : kClosedProxy;
    std::erase_if(profiles_, [](const base::WeakPtr<Profile>& p) { return !p; });
    for (const base::WeakPtr<Profile>& profile : profiles_) {
      SetProxy(profile.get(), proxy);
    }
    // Update the connecting pages, and replace them once Tor is ready.
    const std::string page = ready ? std::string() : ConnectingPage();
    for (BrowserWindowInterface* browser : GetAllBrowserWindowInterfaces()) {
      if (!IsTorProfile(browser->GetProfile())) {
        continue;
      }
      TabStripModel* tabs = browser->GetTabStripModel();
      for (int i = 0; i < tabs->count(); ++i) {
        content::WebContents* contents = tabs->GetWebContentsAt(i);
        if (!contents->GetLastCommittedURL().SchemeIs("data") &&
            !contents->GetVisibleURL().SchemeIs("data")) {
          continue;
        }
        contents->GetController().LoadURL(
            ready ? GURL(chrome::kChromeUINewTabURL) : GURL(page),
            content::Referrer(), ui::PAGE_TRANSITION_AUTO_TOPLEVEL,
            std::string());
      }
    }
  }

 private:
  friend class base::NoDestructor<TorWindowManager>;
  TorWindowManager() = default;
  ~TorWindowManager() override = default;

  bool observing_ = false;
  std::vector<base::WeakPtr<Profile>> profiles_;
};

// Onion-Location: https://community.torproject.org/onion-services/advanced/onion-location/
class OnionLocationThrottle : public content::NavigationThrottle {
 public:
  explicit OnionLocationThrottle(content::NavigationThrottleRegistry& registry)
      : content::NavigationThrottle(registry) {}

  ThrottleCheckResult WillProcessResponse() override {
    content::NavigationHandle* handle = navigation_handle();
    const net::HttpResponseHeaders* headers = handle->GetResponseHeaders();
    if (!headers || !handle->GetURL().SchemeIs(url::kHttpsScheme)) {
      return PROCEED;
    }
    std::optional<std::string> value = headers->GetNormalizedHeader(
        "Onion-Location");
    if (!value) {
      return PROCEED;
    }
    GURL onion(*value);
    if (!onion.is_valid() || !onion.SchemeIsHTTPOrHTTPS() ||
        !onion.host().ends_with(".onion")) {
      return PROCEED;
    }
    base::WeakPtr<content::WebContents> contents =
        handle->GetWebContents()->GetWeakPtr();
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(
                       [](base::WeakPtr<content::WebContents> contents,
                          GURL onion) {
                         if (contents) {
                           contents->GetController().LoadURL(
                               onion, content::Referrer(),
                               ui::PAGE_TRANSITION_CLIENT_REDIRECT,
                               std::string());
                         }
                       },
                       contents, onion));
    return CANCEL;
  }

  const char* GetNameForLogging() override {
    return "ParallaxOnionLocationThrottle";
  }
};

}  // namespace

void OpenTorWindow(Profile* profile) {
  if (!profile ||
      !g_browser_process->local_state()->GetBoolean(kEnabledPref)) {
    return;
  }
  TorWindowManager::Get()->Open(profile->GetOriginalProfile());
}

bool IsTorProfile(const Profile* profile) {
  return profile && profile->IsOffTheRecord() &&
         profile->GetOTRProfileID() == TorID();
}

void MaybeAddOnionLocationThrottle(
    content::NavigationThrottleRegistry& registry) {
  content::NavigationHandle& handle = registry.GetNavigationHandle();
  if (!handle.IsInPrimaryMainFrame()) {
    return;
  }
  Profile* profile =
      Profile::FromBrowserContext(handle.GetWebContents()->GetBrowserContext());
  if (!IsTorProfile(profile) ||
      !g_browser_process->local_state()->GetBoolean(kOnionRedirectPref)) {
    return;
  }
  registry.AddThrottle(std::make_unique<OnionLocationThrottle>(registry));
}

}  // namespace parallax::tor
