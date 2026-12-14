// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/parallax/shields/dangerous_sites.h"

#include <set>
#include <utility>

#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/no_destructor.h"
#include "base/path_service.h"
#include "base/strings/escape.h"
#include "base/strings/string_split.h"
#include "base/strings/string_util.h"
#include "base/strings/strcat.h"
#include "base/task/thread_pool.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/parallax/shields/shields_settings.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/common/chrome_paths.h"
#include "components/prefs/pref_service.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/navigation_throttle_registry.h"
#include "content/public/browser/web_contents.h"
#include "net/base/load_flags.h"
#include "net/base/net_errors.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/cpp/shared_url_loader_factory.h"
#include "services/network/public/cpp/simple_url_loader.h"

namespace parallax::shields {

namespace {

struct Source {
  const char* file;
  const char* url;
  bool phishing;
};

constexpr Source kSources[] = {
    {"phishing-domains.txt",
     "https://malware-filter.gitlab.io/malware-filter/"
     "phishing-filter-domains.txt",
     true},
    {"malware-domains.txt",
     "https://malware-filter.gitlab.io/malware-filter/"
     "urlhaus-filter-domains-online.txt",
     false},
};

constexpr base::TimeDelta kUpdateInterval = base::Hours(12);

const net::NetworkTrafficAnnotationTag kTrafficAnnotation =
    net::DefineNetworkTrafficAnnotation("parallax_dangerous_sites", R"(
        semantics {
          sender: "Parallax dangerous site lists"
          description:
            "Downloads public lists of phishing and malware domains so pages "
            "on them can be checked locally."
          trigger: "Twice a day while Block dangerous sites is on."
          data: "None. Requests carry no cookies or credentials."
          destination: OTHER
        }
        policy {
          cookies_allowed: NO
          setting: "Settings > Privacy > Block dangerous sites."
          policy_exception_justification: "Parallax-only feature."
        })");

std::unordered_set<std::string> ParseHosts(const std::string& text) {
  std::unordered_set<std::string> hosts;
  for (std::string_view line : base::SplitStringPiece(
           text, "\n", base::TRIM_WHITESPACE, base::SPLIT_WANT_NONEMPTY)) {
    if (line.starts_with('#') || line.starts_with('!')) {
      continue;
    }
    hosts.insert(base::ToLowerASCII(line));
  }
  return hosts;
}

std::unordered_set<std::string> ReadHosts(base::FilePath path) {
  std::string text;
  if (!base::ReadFileToString(path, &text)) {
    return {};
  }
  return ParseHosts(text);
}

std::unordered_set<std::string> WriteAndParse(base::FilePath path,
                                              std::string body) {
  base::CreateDirectory(path.DirName());
  base::WriteFile(path, body);
  return ParseHosts(body);
}

bool Contains(const std::unordered_set<std::string>& set,
              std::string_view host) {
  // The host and each domain above it, but not a bare TLD.
  std::string candidate(host);
  while (!candidate.empty()) {
    if (set.contains(candidate)) {
      return true;
    }
    size_t dot = candidate.find('.');
    if (dot == std::string::npos ||
        candidate.find('.', dot + 1) == std::string::npos) {
      break;
    }
    candidate = candidate.substr(dot + 1);
  }
  return false;
}

// Hosts let through with "Visit anyway", per profile, until quit.
std::set<std::pair<const void*, std::string>>& Bypassed() {
  static base::NoDestructor<std::set<std::pair<const void*, std::string>>> set;
  return *set;
}

constexpr char kProceedRef[] = "parallax-proceed";

std::string WarningPage(const GURL& url, const std::string& kind) {
  GURL::Replacements add_ref;
  add_ref.SetRefStr(kProceedRef);
  std::string proceed =
      base::EscapeForHTML(url.ReplaceComponents(add_ref).spec());
  std::string host = base::EscapeForHTML(url.host());
  const char* what = kind == "phishing"
                         ? "pretend to be another site to get your passwords, "
                           "card numbers or other details"
                         : "spread malware: software that can steal your "
                           "information or damage your Mac";
  return base::StrCat({R"HTML(<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width">
<title>Dangerous site blocked</title>
<style>
:root{color-scheme:light dark;font:15px/1.5 -apple-system,system-ui,sans-serif}
body{margin:0;min-height:100vh;display:grid;place-items:center;
background:Canvas;color:CanvasText}
main{max-width:560px;padding:32px}
h1{font-size:22px;margin:0 0 12px}
.host{font-weight:600}
p{margin:0 0 12px;opacity:.85}
.actions{display:flex;gap:12px;margin-top:24px;align-items:center}
button{font:inherit;padding:8px 16px;border-radius:8px;border:0;
background:#5B47C9;color:#fff;cursor:pointer}
a{color:inherit;opacity:.7}
</style></head><body><main>
<h1>Groyp Surfer blocked a dangerous site</h1>
<p><span class="host">)HTML",
                      host, R"HTML(</span> is on a public list of sites that )HTML",
                      what, R"HTML(.</p>
<p>The check happened on this Mac. The lists come from URLhaus, OpenPhish
and PhishTank, and update twice a day. You can turn this off in Settings &gt;
Privacy.</p>
<div class="actions">
<button onclick="history.length>1?history.back():window.close()">Go back</button>
<a href=")HTML",
                      proceed, R"HTML(">Visit anyway</a>
</div></main></body></html>)HTML"});
}

}  // namespace

// static
DangerousSites* DangerousSites::Get() {
  static base::NoDestructor<DangerousSites> instance;
  return instance.get();
}

DangerousSites::DangerousSites() {
  base::FilePath user_data_dir;
  base::PathService::Get(chrome::DIR_USER_DATA, &user_data_dir);
  dir_ = user_data_dir.AppendASCII("Parallax Shields")
             .AppendASCII("Dangerous Sites");
}

DangerousSites::~DangerousSites() = default;

void DangerousSites::Start() {
  if (started_) {
    return;
  }
  started_ = true;
  for (size_t i = 0; i < std::size(kSources); ++i) {
    base::ThreadPool::PostTaskAndReplyWithResult(
        FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
        base::BindOnce(&ReadHosts, dir_.AppendASCII(kSources[i].file)),
        base::BindOnce(&DangerousSites::OnLoaded, weak_factory_.GetWeakPtr(),
                       i));
  }
  timer_.Start(FROM_HERE, kUpdateInterval,
               base::BindRepeating(&DangerousSites::Update,
                                   weak_factory_.GetWeakPtr()));
  base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
      FROM_HERE,
      base::BindOnce(&DangerousSites::Update, weak_factory_.GetWeakPtr()),
      base::Seconds(20));
}

void DangerousSites::Update() {
  for (size_t i = 0; i < std::size(kSources); ++i) {
    auto request = std::make_unique<network::ResourceRequest>();
    request->url = GURL(kSources[i].url);
    request->credentials_mode = network::mojom::CredentialsMode::kOmit;
    request->load_flags = net::LOAD_BYPASS_CACHE;
    auto loader = network::SimpleURLLoader::Create(std::move(request),
                                                   kTrafficAnnotation);
    loader->SetTimeoutDuration(base::Minutes(2));
    network::SimpleURLLoader* raw = loader.get();
    // DownloadToString caps at 5 MB (a DCHECK); the size is checked on
    // arrival instead.
    raw->DownloadToStringOfUnboundedSizeUntilCrashAndDie(
        g_browser_process->shared_url_loader_factory().get(),
        base::BindOnce(&DangerousSites::OnDownloaded,
                       weak_factory_.GetWeakPtr(), i, std::move(loader)));
  }
}

void DangerousSites::OnDownloaded(
    size_t index,
    std::unique_ptr<network::SimpleURLLoader> loader,
    std::optional<std::string> body) {
  if (!body || body->size() < 100 || body->size() > 32 * 1024 * 1024) {
    return;
  }
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
      base::BindOnce(&WriteAndParse, dir_.AppendASCII(kSources[index].file),
                     std::move(*body)),
      base::BindOnce(&DangerousSites::OnLoaded, weak_factory_.GetWeakPtr(),
                     index));
}

void DangerousSites::OnLoaded(size_t index,
                              std::unordered_set<std::string> hosts) {
  if (hosts.empty()) {
    return;
  }
  (kSources[index].phishing ? phishing_ : malware_) = std::move(hosts);
  updated_ = base::Time::Now();
}

std::string DangerousSites::Check(std::string_view host) const {
  if (host.empty()) {
    return std::string();
  }
  std::string lower = base::ToLowerASCII(host);
  if (Contains(phishing_, lower)) {
    return "phishing";
  }
  if (Contains(malware_, lower)) {
    return "malware";
  }
  return std::string();
}

// static
void DangerousSiteThrottle::MaybeCreateAndAdd(
    content::NavigationThrottleRegistry& registry) {
  content::NavigationHandle& handle = registry.GetNavigationHandle();
  if (!handle.IsInOutermostMainFrame()) {
    return;
  }
  Profile* profile = Profile::FromBrowserContext(
      handle.GetWebContents()->GetBrowserContext());
  if (!profile->GetPrefs()->GetBoolean(kBlockDangerousSitesPref)) {
    return;
  }
  registry.AddThrottle(std::make_unique<DangerousSiteThrottle>(registry));
}

DangerousSiteThrottle::DangerousSiteThrottle(
    content::NavigationThrottleRegistry& registry)
    : content::NavigationThrottle(registry) {}

DangerousSiteThrottle::~DangerousSiteThrottle() = default;

content::NavigationThrottle::ThrottleCheckResult
DangerousSiteThrottle::WillStartRequest() {
  return Check();
}

content::NavigationThrottle::ThrottleCheckResult
DangerousSiteThrottle::WillRedirectRequest() {
  return Check();
}

const char* DangerousSiteThrottle::GetNameForLogging() {
  return "ParallaxDangerousSiteThrottle";
}

content::NavigationThrottle::ThrottleCheckResult DangerousSiteThrottle::Check() {
  const GURL& url = navigation_handle()->GetURL();
  if (!url.SchemeIsHTTPOrHTTPS()) {
    return PROCEED;
  }
  std::string kind = DangerousSites::Get()->Check(url.host());
  if (kind.empty()) {
    return PROCEED;
  }
  const void* profile =
      navigation_handle()->GetWebContents()->GetBrowserContext();
  auto key = std::make_pair(profile, std::string(url.host()));
  if (url.ref() == kProceedRef) {
    Bypassed().insert(key);
  }
  if (Bypassed().contains(key)) {
    return PROCEED;
  }
  return ThrottleCheckResult(CANCEL, net::ERR_BLOCKED_BY_CLIENT,
                             WarningPage(url, kind));
}

}  // namespace parallax::shields
