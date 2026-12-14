// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/parallax/shields/navigation_privacy_throttle.h"

#include <string>
#include <string_view>
#include <vector>

#include "base/functional/callback.h"
#include "base/strings/escape.h"
#include "base/strings/string_split.h"
#include "base/strings/string_util.h"
#include "base/strings/strcat.h"
#include "chrome/browser/parallax/shields/shields_settings.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/common/parallax/social_blocking.h"
#include "components/prefs/pref_service.h"
#include "content/public/browser/web_contents.h"
#include "net/base/net_errors.h"
#include "net/base/registry_controlled_domains/registry_controlled_domain.h"
#include "net/base/url_util.h"
#include "net/url_request/redirect_info.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/mojom/fetch_api.mojom-shared.h"
#include "third_party/blink/public/common/loader/url_loader_throttle.h"
#include "url/origin.h"

namespace parallax::shields {

namespace {

// Brave's query filter list, plus a few newer click ids.
//
// Credit: the parameter names are adapted from Brave's query filter list in
// brave-core (https://github.com/brave/brave-core, components/query_filter),
// which is licensed under the Mozilla Public License 2.0
// (https://mozilla.org/MPL/2.0/). See THIRD_PARTY_NOTICES.md in the
// Groyp Surfer repository.
constexpr std::string_view kTrackingParams[] = {
    "__hsfp",       "__hssc",          "__hstc",
    "__s",          "_branch_match_id", "_branch_referrer",
    "_gl",          "_hsenc",          "_kx",
    "_openstat",    "at_recipient_id", "at_recipient_list",
    "bbeml",        "bsft_clkid",      "bsft_uid",
    "dclid",        "epik",            "et_rid",
    "fb_action_ids", "fb_comment_id",  "fbclid",
    "gbraid",       "gclid",           "guce_referrer",
    "guce_referrer_sig", "hsCtaTracking", "irclickid",
    "li_fat_id",    "mc_eid",          "ml_subscriber",
    "ml_subscriber_hash", "msclkid",   "mtm_cid",
    "oft_c",        "oft_ck",          "oft_d",
    "oft_id",       "oft_ids",         "oft_k",
    "oft_lk",       "oft_sk",          "oly_anon_id",
    "oly_enc_id",   "pk_cid",          "rb_clickid",
    "s_cid",        "sc_customer",     "sc_eh",
    "sc_uid",       "ss_email_id",     "ttclid",
    "twclid",       "unicorn_click_id", "vero_conv",
    "vero_id",      "vgo_ee",          "wbraid",
    "wickedid",     "yclid",           "ymclid",
    "ysclid",
};

std::string SiteOf(const GURL& url) {
  std::string domain = net::registry_controlled_domains::GetDomainAndRegistry(
      url, net::registry_controlled_domains::INCLUDE_PRIVATE_REGISTRIES);
  return domain.empty() ? std::string(url.host()) : domain;
}

bool HostIs(std::string_view host, std::string_view domain) {
  return host == domain ||
         (host.size() > domain.size() && host.ends_with(domain) &&
          host[host.size() - domain.size() - 1] == '.');
}

// Parameters some sites use for tracking only on that site.
bool IsSiteTrackingParam(std::string_view key, const GURL& url) {
  std::string_view host = url.host();
  if (key == "igshid" || key == "igsh") {
    return HostIs(host, "instagram.com");
  }
  if (key == "ref_src" || key == "ref_url") {
    return HostIs(host, "twitter.com") || HostIs(host, "x.com");
  }
  if (key == "mkt_tok") {
    // Marketo puts it on unsubscribe links too, where it's needed.
    return url.path().find("unsubscribe") == std::string_view::npos;
  }
  return false;
}

bool IsTrackingParam(std::string_view key, const GURL& url) {
  for (std::string_view param : kTrackingParams) {
    if (key == param) {
      return true;
    }
  }
  return IsSiteTrackingParam(key, url);
}

GURL ParseTarget(std::string value, bool add_scheme) {
  GURL target(value);
  if (!target.is_valid() && add_scheme) {
    target = GURL(base::StrCat({"https://", value}));
  }
  return target.is_valid() && target.SchemeIsHTTPOrHTTPS() ? target : GURL();
}

GURL QueryTarget(const GURL& url,
                 std::initializer_list<std::string_view> names,
                 bool add_scheme = false) {
  for (net::QueryIterator it(url); !it.IsAtEnd(); it.Advance()) {
    for (std::string_view name : names) {
      if (it.GetKey() == name) {
        return ParseTarget(std::string(it.GetUnescapedValue()), add_scheme);
      }
    }
  }
  return GURL();
}

// The destination of a known tracking redirector, or an empty GURL.
GURL RedirectorTarget(const GURL& url) {
  std::string_view host = url.host();
  std::string_view path = url.path();
  std::string site = SiteOf(url);

  if (site.starts_with("google.") &&
      (path == "/url" || path == "/imgres" || path == "/aclk")) {
    return path == "/imgres" ? QueryTarget(url, {"imgrefurl"})
                             : QueryTarget(url, {"q", "url", "adurl"});
  }
  if ((host == "l.facebook.com" || host == "lm.facebook.com" ||
       host == "l.messenger.com") &&
      path == "/l.php") {
    return QueryTarget(url, {"u"});
  }
  if (host == "l.instagram.com" || host == "l.threads.net" ||
      host == "l.threads.com") {
    return QueryTarget(url, {"u"});
  }
  if (host == "out.reddit.com") {
    return QueryTarget(url, {"url"});
  }
  if (HostIs(host, "youtube.com") && path == "/redirect") {
    return QueryTarget(url, {"q"});
  }
  if (host == "steamcommunity.com" && path.starts_with("/linkfilter")) {
    return QueryTarget(url, {"url", "u"});
  }
  if (host == "slack-redir.net" && path == "/link") {
    return QueryTarget(url, {"url"});
  }
  if (host == "t.umblr.com" && path == "/redirect") {
    return QueryTarget(url, {"z"});
  }
  if ((host == "away.vk.com" || HostIs(host, "vk.com")) &&
      path == "/away.php") {
    return QueryTarget(url, {"to"});
  }
  if (host == "www.linkedin.com" && path == "/redir/redirect") {
    return QueryTarget(url, {"url"});
  }
  if (HostIs(host, "safelinks.protection.outlook.com")) {
    return QueryTarget(url, {"url"});
  }
  if (host == "duckduckgo.com" && path == "/l/") {
    return QueryTarget(url, {"uddg"});
  }
  if (host == "go.redirectingat.com" || host == "go.skimresources.com") {
    return QueryTarget(url, {"url"});
  }
  if (host == "click.linksynergy.com") {
    return QueryTarget(url, {"murl", "RD_PARM1"});
  }
  if (HostIs(host, "awin1.com") && path == "/cread.php") {
    return QueryTarget(url, {"ued", "p"});
  }
  if (HostIs(host, "shareasale.com") && path == "/r.cfm") {
    return QueryTarget(url, {"urllink"}, /*add_scheme=*/true);
  }
  if (host == "exit.sc") {
    return QueryTarget(url, {"url"});
  }
  if (host == "href.li" || (HostIs(host, "deviantart.com") &&
                            path == "/users/outgoing")) {
    return ParseTarget(std::string(url.query()), false);
  }
  if (HostIs(host, "r.search.yahoo.com")) {
    // .../RU=<escaped destination>/RK=...
    size_t start = path.find("/RU=");
    if (start != std::string_view::npos) {
      std::string_view rest = path.substr(start + 4);
      rest = rest.substr(0, rest.find("/R"));
      return ParseTarget(
          base::UnescapeURLComponent(
              rest, base::UnescapeRule::URL_SPECIAL_CHARS_EXCEPT_PATH_SEPARATORS |
                        base::UnescapeRule::PATH_SEPARATORS),
          false);
    }
  }
  return GURL();
}

class NavigationPrivacyThrottle : public blink::URLLoaderThrottle {
 public:
  struct Settings {
    bool strip_params = false;
    bool debounce = false;
    bool de_amp = false;
    bool social_google = false;
    bool social_facebook = false;
    bool social_twitter = false;
    bool social_linkedin = false;
  };

  NavigationPrivacyThrottle(Settings settings,
                            bool is_main_frame,
                            std::optional<url::Origin> initiator,
                            std::string top_site)
      : settings_(settings),
        is_main_frame_(is_main_frame),
        initiator_(std::move(initiator)),
        top_site_(std::move(top_site)) {}
  ~NavigationPrivacyThrottle() override = default;

  // blink::URLLoaderThrottle:
  void DetachFromCurrentSequence() override {}

  void WillStartRequest(network::ResourceRequest* request,
                        bool* defer) override {
    if (!is_main_frame_) {
      if (BlocksSubframe(request->url)) {
        delegate_->CancelWithError(net::ERR_BLOCKED_BY_CLIENT);
      }
      return;
    }
    if (std::optional<GURL> cleaned = Clean(request->url, initiator_)) {
      request->url = *cleaned;
    }
  }

  void WillRedirectRequest(
      net::RedirectInfo* redirect_info,
      const network::mojom::URLResponseHead& response_head,
      bool* defer,
      network::HttpRequestHeadersUpdateParams* headers_update_params)
      override {
    if (!is_main_frame_) {
      if (BlocksSubframe(redirect_info->new_url)) {
        delegate_->CancelWithError(net::ERR_BLOCKED_BY_CLIENT);
      }
      return;
    }
    // A redirect hands the page to whoever redirected, so judge it as if
    // that site had linked here.
    if (std::optional<GURL> cleaned =
            Clean(redirect_info->new_url, last_url_origin_)) {
      redirect_info->new_url = *cleaned;
      redirect_info->new_site_for_cookies =
          net::SiteForCookies::FromUrl(*cleaned);
    }
    last_url_origin_ = url::Origin::Create(redirect_info->new_url);
  }

 private:
  bool BlocksSubframe(const GURL& url) const {
    switch (ClassifySocialRequest(url, top_site_)) {
      case SocialService::kGoogle:
        return settings_.social_google;
      case SocialService::kFacebook:
        return settings_.social_facebook;
      case SocialService::kTwitter:
        return settings_.social_twitter;
      case SocialService::kLinkedIn:
        return settings_.social_linkedin;
      case SocialService::kNone:
        return false;
    }
    return false;
  }

  std::optional<GURL> Clean(const GURL& url,
                            const std::optional<url::Origin>& from) {
    GURL current = url;
    bool changed = false;
    if (settings_.debounce) {
      // Nested redirectors (a Google link to a Facebook link) unwrap in turn.
      for (int i = 0; i < 4; ++i) {
        std::optional<GURL> next = DebounceURL(current);
        if (!next) {
          break;
        }
        current = *next;
        changed = true;
      }
    }
    if (settings_.de_amp) {
      if (std::optional<GURL> next = DeAmpURL(current)) {
        current = *next;
        changed = true;
      }
    }
    // Only on the way in from another site or from the address bar: a
    // site's own links keep their parameters.
    bool cross_site = !from || from->opaque() ||
                      SiteOf(from->GetURL()) != SiteOf(current);
    if (settings_.strip_params && (cross_site || changed)) {
      if (std::optional<GURL> next = StripTrackingParameters(current)) {
        current = *next;
        changed = true;
      }
    }
    if (!changed || current == url) {
      return std::nullopt;
    }
    return current;
  }

  const Settings settings_;
  const bool is_main_frame_;
  const std::optional<url::Origin> initiator_;
  const std::string top_site_;
  std::optional<url::Origin> last_url_origin_;
};

}  // namespace

std::optional<GURL> StripTrackingParameters(const GURL& url) {
  if (!url.SchemeIsHTTPOrHTTPS() || !url.has_query()) {
    return std::nullopt;
  }
  std::vector<std::string_view> kept;
  bool removed = false;
  for (std::string_view pair : base::SplitStringPiece(
           url.query(), "&", base::KEEP_WHITESPACE, base::SPLIT_WANT_ALL)) {
    std::string_view key = pair.substr(0, pair.find('='));
    if (IsTrackingParam(key, url)) {
      removed = true;
    } else {
      kept.push_back(pair);
    }
  }
  if (!removed) {
    return std::nullopt;
  }
  GURL::Replacements replacements;
  std::string query = base::JoinString(kept, "&");
  if (query.empty()) {
    replacements.ClearQuery();
  } else {
    replacements.SetQueryStr(query);
  }
  return url.ReplaceComponents(replacements);
}

std::optional<GURL> DebounceURL(const GURL& url) {
  if (!url.SchemeIsHTTPOrHTTPS()) {
    return std::nullopt;
  }
  GURL target = RedirectorTarget(url);
  // A redirector that sends you somewhere on its own site isn't tracking
  // you out of it.
  if (!target.is_valid() || SiteOf(target) == SiteOf(url)) {
    return std::nullopt;
  }
  return target;
}

std::optional<GURL> DeAmpURL(const GURL& url) {
  if (!url.SchemeIs(url::kHttpsScheme)) {
    return std::nullopt;
  }
  std::string_view host = url.host();
  std::string_view path = url.path();
  std::string rest;
  bool secure = true;
  if (SiteOf(url).starts_with("google.") && path.starts_with("/amp/")) {
    // google.com/amp/s/example.com/story -> https://example.com/story
    std::string_view tail = path.substr(5);
    if (tail.starts_with("s/")) {
      tail = tail.substr(2);
    } else {
      secure = false;
    }
    rest = std::string(tail);
  } else if (HostIs(host, "cdn.ampproject.org") &&
             (path.starts_with("/c/") || path.starts_with("/v/"))) {
    // <publisher>.cdn.ampproject.org/c/s/example.com/story
    std::string_view tail = path.substr(3);
    if (tail.starts_with("s/")) {
      tail = tail.substr(2);
    } else {
      secure = false;
    }
    rest = std::string(tail);
  } else {
    return std::nullopt;
  }
  if (rest.empty()) {
    return std::nullopt;
  }
  GURL target(base::StrCat({secure ? "https://" : "http://", rest}));
  if (!target.is_valid() || target.host().find('.') == std::string::npos) {
    return std::nullopt;
  }
  // Keep the article's own query, minus the AMP viewer's.
  if (url.has_query()) {
    std::vector<std::string_view> kept;
    for (std::string_view pair : base::SplitStringPiece(
             url.query(), "&", base::KEEP_WHITESPACE, base::SPLIT_WANT_ALL)) {
      std::string_view key = pair.substr(0, pair.find('='));
      if (!key.starts_with("amp_") && key != "usqp" && key != "outputType") {
        kept.push_back(pair);
      }
    }
    if (!kept.empty()) {
      GURL::Replacements replacements;
      std::string query = base::JoinString(kept, "&");
      replacements.SetQueryStr(query);
      target = target.ReplaceComponents(replacements);
    }
  }
  return target;
}

std::unique_ptr<blink::URLLoaderThrottle> MaybeCreateNavigationPrivacyThrottle(
    Profile* profile,
    const network::ResourceRequest& request,
    const base::RepeatingCallback<content::WebContents*()>& wc_getter) {
  if (!profile || !request.url.SchemeIsHTTPOrHTTPS()) {
    return nullptr;
  }
  const bool is_main_frame = request.is_outermost_main_frame;
  const bool is_subframe =
      !is_main_frame &&
      (request.destination == network::mojom::RequestDestination::kIframe ||
       request.destination == network::mojom::RequestDestination::kFrame);
  if (!is_main_frame && !is_subframe) {
    return nullptr;
  }

  const PrefService* prefs = profile->GetPrefs();
  content::WebContents* web_contents = wc_getter ? wc_getter.Run() : nullptr;
  GURL top_url = is_main_frame ? request.url
                 : web_contents ? web_contents->GetLastCommittedURL()
                                : GURL();
  // Shields down on the page this load is for: leave it alone. For a page
  // load that's the page being left, so its own links stay untouched too.
  if (web_contents &&
      !AreShieldsUp(prefs, web_contents->GetLastCommittedURL())) {
    return nullptr;
  }
  if (is_subframe && !AreShieldsUp(prefs, top_url)) {
    return nullptr;
  }

  NavigationPrivacyThrottle::Settings settings;
  if (is_main_frame) {
    settings.strip_params = prefs->GetBoolean(kStripParamsPref);
    settings.debounce = prefs->GetBoolean(kDebouncePref);
    settings.de_amp = prefs->GetBoolean(kDeAmpPref);
    if (!settings.strip_params && !settings.debounce && !settings.de_amp) {
      return nullptr;
    }
  } else {
    settings.social_google = prefs->GetBoolean(kSocialGooglePref);
    settings.social_facebook = prefs->GetBoolean(kSocialFacebookPref);
    settings.social_twitter = prefs->GetBoolean(kSocialTwitterPref);
    settings.social_linkedin = prefs->GetBoolean(kSocialLinkedInPref);
    if (!settings.social_google && !settings.social_facebook &&
        !settings.social_twitter && !settings.social_linkedin) {
      return nullptr;
    }
  }
  return std::make_unique<NavigationPrivacyThrottle>(
      settings, is_main_frame, request.request_initiator, SiteKey(top_url));
}

}  // namespace parallax::shields
