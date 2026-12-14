// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/ui/views/parallax_sitemap/parallax_sitemap_ui.h"

#include <map>
#include <memory>
#include <optional>
#include <string>
#include <utility>

#include "base/base64.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/ref_counted.h"
#include "base/memory/ref_counted_memory.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/utf_string_conversions.h"
#include "base/task/thread_pool.h"
#include "base/time/time.h"
#include "base/values.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/navigator/browser_navigator.h"
#include "chrome/browser/ui/navigator/browser_navigator_params.h"
#include "chrome/browser/ui/side_panel/side_panel_entry.h"
#include "chrome/browser/ui/side_panel/side_panel_entry_id.h"
#include "chrome/browser/ui/side_panel/side_panel_entry_key.h"
#include "chrome/browser/ui/side_panel/side_panel_entry_scope.h"
#include "chrome/browser/ui/side_panel/side_panel_enums.h"
#include "chrome/browser/ui/side_panel/side_panel_registry.h"
#include "chrome/browser/ui/side_panel/side_panel_ui.h"
#include "chrome/browser/ui/views/parallax_assistant/parallax_assistant_bridge.h"
#include "chrome/browser/ui/webui/theme_source.h"
#include "chrome/common/chrome_isolated_world_ids.h"
#include "components/tabs/public/tab_interface.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/storage_partition.h"
#include "content/public/browser/url_data_source.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/browser/web_contents_user_data.h"
#include "content/public/browser/web_ui.h"
#include "content/public/browser/web_ui_data_source.h"
#include "content/public/browser/web_ui_message_handler.h"
#include "content/public/common/url_constants.h"
#include "net/base/load_flags.h"
#include "net/base/net_errors.h"
#include "net/base/registry_controlled_domains/registry_controlled_domain.h"
#include "net/http/http_response_headers.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/cpp/shared_url_loader_factory.h"
#include "services/network/public/cpp/simple_url_loader.h"
#include "services/network/public/mojom/content_security_policy.mojom.h"
#include "services/network/public/mojom/url_response_head.mojom.h"
#include "ui/base/page_transition_types.h"
#include "ui/base/window_open_disposition.h"
#include "ui/views/controls/webview/webview.h"
#include "url/gurl.h"
#include "url/url_constants.h"

namespace {

constexpr char kHost[] = "parallax-sitemap";
constexpr char kPanelURL[] = "chrome://parallax-sitemap/";
// The side panel entry Site Map uses. About This Page needs Google's
// optimization guide, which Parallax doesn't have, so it's never registered.
constexpr SidePanelEntryId kEntryId = SidePanelEntryId::kAboutThisSite;
constexpr int kPanelWidth = 380;

// Sitemaps can be big: Google's limit is 50 MB uncompressed, most are far
// smaller. Pages for the crawl are capped lower.
constexpr size_t kMaxFetchBytes = 20 * 1024 * 1024;
constexpr size_t kMaxRunningFetches = 12;

constexpr net::NetworkTrafficAnnotationTag kTrafficAnnotation =
    net::DefineNetworkTrafficAnnotation("parallax_site_map", R"(
        semantics {
          sender: "Parallax Site Map"
          description:
            "Lists the pages of the site in the active tab: reads its "
            "robots.txt and sitemaps, and with Scan, fetches its pages to "
            "follow their links."
          trigger: "The person opens Site Map, or presses Scan in it."
          data: "None. Requests carry no cookies or credentials."
          destination: WEBSITE
        }
        policy {
          cookies_allowed: NO
          setting: "Only runs while the Site Map panel is used."
        })");

// Which window a Site Map page works in. Set by the side panel.
class SiteMapWindow : public content::WebContentsUserData<SiteMapWindow> {
 public:
  ~SiteMapWindow() override = default;
  BrowserWindowInterface* browser() const { return browser_; }

 private:
  friend class content::WebContentsUserData<SiteMapWindow>;
  SiteMapWindow(content::WebContents* contents, BrowserWindowInterface* browser)
      : content::WebContentsUserData<SiteMapWindow>(*contents),
        browser_(browser) {}

  raw_ptr<BrowserWindowInterface> browser_;
  WEB_CONTENTS_USER_DATA_KEY_DECL();
};

WEB_CONTENTS_USER_DATA_KEY_IMPL(SiteMapWindow);

BrowserWindowInterface* WindowFor(content::WebContents* contents) {
  if (SiteMapWindow* data = SiteMapWindow::FromWebContents(contents)) {
    return data->browser();
  }
  if (tabs::TabInterface* tab =
          tabs::TabInterface::MaybeGetFromContents(contents)) {
    return tab->GetBrowserWindowInterface();
  }
  return nullptr;
}

bool IsWeb(const GURL& url) {
  return url.is_valid() && url.SchemeIsHTTPOrHTTPS();
}

// Serves assistant/sitemap/* from disk.
bool ShouldServe(const std::string& path) {
  return true;
}

void Serve(const std::string& raw_path,
           content::WebUIDataSource::GotDataCallback callback) {
  std::string path = raw_path.substr(0, raw_path.find_first_of("?#"));
  if (path.empty()) {
    path = "index.html";
  }
  if (path.find("..") != std::string::npos || path.front() == '/') {
    std::move(callback).Run(nullptr);
    return;
  }
  base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
      base::BindOnce(
          [](base::FilePath fallback,
             std::string path) -> scoped_refptr<base::RefCountedMemory> {
            base::FilePath file =
                ParallaxAssistantBridge::ResolveResourcesDir(fallback)
                    .Append("sitemap")
                    .AppendASCII(path);
            std::string data;
            if (!base::ReadFileToString(file, &data)) {
              return nullptr;
            }
            return base::MakeRefCounted<base::RefCountedString>(
                std::move(data));
          },
          ParallaxAssistantBridge::SourceFallbackDir(), path),
      std::move(callback));
}

// Runs in every frame of the page, in Chrome's own isolated world, so the
// page's scripts can't see or change it. Answers JSON: [[url, text], ...].
constexpr char16_t kLinksScript[] = uR"JS((() => {
  const out = [];
  const seen = new Set();
  const add = (href, text) => {
    if (!href || out.length >= 5000) return;
    let url;
    try { url = new URL(href, document.baseURI); } catch (e) { return; }
    if (url.protocol !== 'http:' && url.protocol !== 'https:') return;
    url.hash = '';
    if (seen.has(url.href)) return;
    seen.add(url.href);
    out.push([url.href, (text || '').replace(/\s+/g, ' ').trim().slice(0, 120)]);
  };
  const walk = (root) => {
    for (const a of root.querySelectorAll('a[href], area[href]')) {
      add(a.getAttribute('href'),
          a.innerText || a.getAttribute('aria-label') || a.title || '');
    }
    for (const l of root.querySelectorAll(
        'link[rel~="canonical"][href], link[rel~="alternate"][href], ' +
        'link[rel~="next"][href], link[rel~="prev"][href]')) {
      add(l.getAttribute('href'), '');
    }
    for (const el of root.querySelectorAll('*')) {
      if (el.shadowRoot) walk(el.shadowRoot);
    }
  };
  walk(document);
  return JSON.stringify(out);
})())JS";

// Gathers every frame's answer. Replies when the last frame answers or goes
// away (a dead frame drops its callback, which drops its reference).
class LinkGather : public base::RefCounted<LinkGather> {
 public:
  using Done = base::OnceCallback<void(base::ListValue)>;
  explicit LinkGather(Done done) : done_(std::move(done)) {}

  void Add(std::string json) { answers_.Append(std::move(json)); }

 private:
  friend class base::RefCounted<LinkGather>;
  ~LinkGather() { std::move(done_).Run(std::move(answers_)); }

  Done done_;
  base::ListValue answers_;
};

// Talks to the page (assistant/sitemap/app.js):
//   page -> C++  chrome.send(name, [...])
//     ready []                 start; pushes the active tab
//     links [id]               the active tab's links, all frames
//     fetch [id, url]          GET without cookies; same site as the tab
//     open  [url, how]         how: "current" | "tab" | "background"
//     close []                 close the panel
//   C++ -> page
//     pxSiteMap.tab({url, title, loading})
//     pxSiteMap.reply(id, value)
class SiteMapHandler : public content::WebUIMessageHandler,
                       public content::WebContentsObserver {
 public:
  SiteMapHandler() = default;
  SiteMapHandler(const SiteMapHandler&) = delete;
  SiteMapHandler& operator=(const SiteMapHandler&) = delete;
  ~SiteMapHandler() override = default;

  // content::WebUIMessageHandler:
  void RegisterMessages() override {
    auto on = [this](const char* name,
                     void (SiteMapHandler::*method)(const base::ListValue&)) {
      web_ui()->RegisterMessageCallback(
          name, base::BindRepeating(method, base::Unretained(this)));
    };
    on("ready", &SiteMapHandler::HandleReady);
    on("links", &SiteMapHandler::HandleLinks);
    on("fetch", &SiteMapHandler::HandleFetch);
    on("open", &SiteMapHandler::HandleOpen);
    on("close", &SiteMapHandler::HandleClose);
  }

  void OnJavascriptAllowed() override {
    if (BrowserWindowInterface* browser = Browser()) {
      tab_subscription_ = browser->RegisterActiveTabDidChange(
          base::BindRepeating(&SiteMapHandler::OnActiveTabChanged,
                              base::Unretained(this)));
    }
    ObserveActiveTab();
  }

  void OnJavascriptDisallowed() override {
    tab_subscription_ = {};
    Observe(nullptr);
    fetches_.clear();
    weak_factory_.InvalidateWeakPtrs();
  }

  // content::WebContentsObserver, on the active tab:
  void DidFinishNavigation(content::NavigationHandle* handle) override {
    if (handle->IsInPrimaryMainFrame() && handle->HasCommitted()) {
      PushTab();
    }
  }
  void DidStopLoading() override { PushTab(); }
  void TitleWasSet(content::NavigationEntry* entry) override { PushTab(); }
  void WebContentsDestroyed() override { Observe(nullptr); }

 private:
  BrowserWindowInterface* Browser() {
    return WindowFor(web_ui()->GetWebContents());
  }

  // The page Site Map is about: the window's active tab, unless that is
  // Site Map itself (opened in a tab).
  content::WebContents* Target() {
    BrowserWindowInterface* browser = Browser();
    tabs::TabInterface* tab = browser ? browser->GetActiveTabInterface()
                                      : nullptr;
    content::WebContents* contents = tab ? tab->GetContents() : nullptr;
    return contents == web_ui()->GetWebContents() ? nullptr : contents;
  }

  void OnActiveTabChanged(BrowserWindowInterface* browser) {
    ObserveActiveTab();
  }

  void ObserveActiveTab() {
    Observe(Target());
    PushTab();
  }

  void PushTab() {
    if (!IsJavascriptAllowed()) {
      return;
    }
    base::DictValue tab;
    content::WebContents* contents = web_contents();
    if (contents) {
      tab.Set("url", contents->GetLastCommittedURL().spec());
      tab.Set("title", contents->GetTitle());
      tab.Set("loading", contents->IsLoading());
    }
    CallJavascriptFunction("pxSiteMap.tab", tab);
  }

  void Reply(int id, base::Value value) {
    if (IsJavascriptAllowed()) {
      CallJavascriptFunction("pxSiteMap.reply", base::Value(id), value);
    }
  }

  void HandleReady(const base::ListValue& args) {
    AllowJavascript();
    PushTab();
  }

  void HandleLinks(const base::ListValue& args) {
    AllowJavascript();
    if (args.empty() || !args[0].is_int()) {
      return;
    }
    const int id = args[0].GetInt();
    content::WebContents* contents = Target();
    if (!contents) {
      Reply(id, base::Value(base::ListValue()));
      return;
    }
    auto gather = base::MakeRefCounted<LinkGather>(base::BindOnce(
        [](base::WeakPtr<SiteMapHandler> self, int id, base::ListValue list) {
          if (self) {
            self->Reply(id, base::Value(std::move(list)));
          }
        },
        weak_factory_.GetWeakPtr(), id));
    const std::u16string script(kLinksScript);
    contents->ForEachRenderFrameHost(
        [&](content::RenderFrameHost* frame) {
          if (!frame->IsRenderFrameLive() || !frame->IsActive()) {
            return;
          }
          frame->ExecuteJavaScriptInIsolatedWorld(
              script,
              base::BindOnce(
                  [](scoped_refptr<LinkGather> gather, base::Value value) {
                    if (value.is_string()) {
                      gather->Add(value.GetString());
                    }
                  },
                  gather),
              ISOLATED_WORLD_ID_CHROME_INTERNAL);
        });
  }

  void HandleFetch(const base::ListValue& args) {
    AllowJavascript();
    if (args.size() < 2 || !args[0].is_int() || !args[1].is_string()) {
      return;
    }
    const int id = args[0].GetInt();
    const GURL url(args[1].GetString());
    content::WebContents* contents = Target();
    // Only the site in the tab (any of its subdomains): this page has no
    // business fetching anything else.
    if (!IsWeb(url) || !contents ||
        !net::registry_controlled_domains::SameDomainOrHost(
            url, contents->GetLastCommittedURL(),
            net::registry_controlled_domains::INCLUDE_PRIVATE_REGISTRIES)) {
      base::DictValue error;
      error.Set("ok", false);
      error.Set("error", "not the site in the tab");
      Reply(id, base::Value(std::move(error)));
      return;
    }
    if (fetches_.size() >= kMaxRunningFetches) {
      base::DictValue error;
      error.Set("ok", false);
      error.Set("error", "busy");
      Reply(id, base::Value(std::move(error)));
      return;
    }

    auto request = std::make_unique<network::ResourceRequest>();
    request->url = url;
    request->method = "GET";
    // No cookies: a crawl that's signed in could follow a "Sign out" or
    // "Delete" link. Sitemaps and public pages don't need them, and the links
    // on the page in the tab already show what a signed-in person sees.
    request->credentials_mode = network::mojom::CredentialsMode::kOmit;
    request->load_flags = net::LOAD_DO_NOT_SAVE_COOKIES;
    request->headers.SetHeader(
        "Accept",
        "text/html,application/xhtml+xml,application/xml;q=0.9,"
        "text/xml;q=0.9,text/plain;q=0.8,*/*;q=0.5");
    std::unique_ptr<network::SimpleURLLoader> loader =
        network::SimpleURLLoader::Create(std::move(request),
                                         kTrafficAnnotation);
    loader->SetTimeoutDuration(base::Seconds(20));
    loader->SetAllowHttpErrorResults(true);
    network::SimpleURLLoader* raw = loader.get();
    fetches_[id] = std::move(loader);
    raw->DownloadToString(
        contents->GetBrowserContext()
            ->GetDefaultStoragePartition()
            ->GetURLLoaderFactoryForBrowserProcess()
            .get(),
        base::BindOnce(&SiteMapHandler::OnFetched, weak_factory_.GetWeakPtr(),
                       id),
        kMaxFetchBytes);
  }

  void OnFetched(int id, std::optional<std::string> body) {
    auto it = fetches_.find(id);
    if (it == fetches_.end()) {
      return;
    }
    std::unique_ptr<network::SimpleURLLoader> loader = std::move(it->second);
    fetches_.erase(it);

    base::DictValue result;
    const network::mojom::URLResponseHead* head = loader->ResponseInfo();
    result.Set("ok", body.has_value());
    result.Set("status", head && head->headers
                             ? head->headers->response_code()
                             : 0);
    result.Set("url", loader->GetFinalURL().spec());
    result.Set("type", head ? head->mime_type : std::string());
    if (!body) {
      result.Set("error", net::ErrorToShortString(loader->NetError()));
    } else if (body->size() >= 2 && static_cast<uint8_t>((*body)[0]) == 0x1f &&
               static_cast<uint8_t>((*body)[1]) == 0x8b) {
      // A .gz sitemap: the page unpacks it (DecompressionStream).
      result.Set("gzip", base::Base64Encode(*body));
    } else {
      result.Set("body", std::move(*body));
    }
    Reply(id, base::Value(std::move(result)));
  }

  void HandleOpen(const base::ListValue& args) {
    if (args.size() < 2 || !args[0].is_string() || !args[1].is_string()) {
      return;
    }
    const GURL url(args[0].GetString());
    BrowserWindowInterface* browser = Browser();
    if (!IsWeb(url) || !browser) {
      return;
    }
    const std::string& how = args[1].GetString();
    NavigateParams params(browser, url, ui::PAGE_TRANSITION_LINK);
    params.disposition =
        how == "tab"          ? WindowOpenDisposition::NEW_FOREGROUND_TAB
        : how == "background" ? WindowOpenDisposition::NEW_BACKGROUND_TAB
                              : WindowOpenDisposition::CURRENT_TAB;
    if (params.disposition == WindowOpenDisposition::CURRENT_TAB) {
      params.source_contents = Target();
      if (!params.source_contents) {
        params.disposition = WindowOpenDisposition::NEW_FOREGROUND_TAB;
      }
    }
    Navigate(&params);
  }

  void HandleClose(const base::ListValue& args) {
    BrowserWindowInterface* browser = Browser();
    SidePanelUI* side_panel_ui = browser ? SidePanelUI::From(browser) : nullptr;
    if (side_panel_ui &&
        side_panel_ui->IsSidePanelEntryShowing(SidePanelEntryKey(kEntryId))) {
      side_panel_ui->Close();
    }
  }

  base::CallbackListSubscription tab_subscription_;
  std::map<int, std::unique_ptr<network::SimpleURLLoader>> fetches_;
  base::WeakPtrFactory<SiteMapHandler> weak_factory_{this};
};

// One per window, owned by its side panel entry. Keeps the page (and what
// it has found) while the panel is closed.
class SiteMapPanel {
 public:
  explicit SiteMapPanel(BrowserWindowInterface* browser) : browser_(browser) {}

  std::unique_ptr<views::View> CreateView(SidePanelEntryScope& scope) {
    Profile* const profile = browser_->GetProfile();
    if (!contents_) {
      contents_ = content::WebContents::Create(
          content::WebContents::CreateParams(profile));
      SiteMapWindow::CreateForWebContents(contents_.get(), browser_);
      Load();
    } else if (contents_->IsCrashed()) {
      Load();
    }
    auto web_view = std::make_unique<views::WebView>(profile);
    web_view->SetWebContents(contents_.get());
    return web_view;
  }

 private:
  void Load() {
    contents_->GetController().LoadURL(GURL(kPanelURL), content::Referrer(),
                                       ui::PAGE_TRANSITION_AUTO_TOPLEVEL,
                                       std::string());
  }

  const raw_ptr<BrowserWindowInterface> browser_;
  std::unique_ptr<content::WebContents> contents_;
};

}  // namespace

ParallaxSiteMapUIConfig::ParallaxSiteMapUIConfig()
    : DefaultWebUIConfig(content::kChromeUIScheme, kHost) {}

ParallaxSiteMapUI::ParallaxSiteMapUI(content::WebUI* web_ui)
    : content::WebUIController(web_ui) {
  Profile* profile = Profile::FromWebUI(web_ui);
  content::WebUIDataSource* source =
      content::WebUIDataSource::CreateAndAdd(profile, kHost);
  source->SetRequestFilter(base::BindRepeating(&ShouldServe),
                           base::BindRepeating(&Serve));
  source->DisableTrustedTypesCSP();
  source->OverrideContentSecurityPolicy(
      network::mojom::CSPDirectiveName::ScriptSrc, "script-src 'self';");
  source->OverrideContentSecurityPolicy(
      network::mojom::CSPDirectiveName::StyleSrc,
      "style-src 'self' 'unsafe-inline' chrome://theme;");
  source->OverrideContentSecurityPolicy(
      network::mojom::CSPDirectiveName::ImgSrc,
      "img-src 'self' data: chrome://theme chrome://favicon2;");
  // chrome://theme/colors.css: the window's theme colors as CSS variables.
  content::URLDataSource::Add(profile, std::make_unique<ThemeSource>(profile));
  web_ui->AddMessageHandler(std::make_unique<SiteMapHandler>());
}

ParallaxSiteMapUI::~ParallaxSiteMapUI() = default;

WEB_UI_CONTROLLER_TYPE_IMPL(ParallaxSiteMapUI)

void ToggleParallaxSiteMap(BrowserWindowInterface* browser) {
  SidePanelRegistry* const registry = SidePanelRegistry::From(browser);
  SidePanelUI* const side_panel_ui = SidePanelUI::From(browser);
  if (!registry || !side_panel_ui) {
    return;
  }
  const SidePanelEntryKey key(kEntryId);
  if (!registry->GetEntryForKey(key)) {
    auto entry = std::make_unique<SidePanelEntry>(
        SidePanelType::kToolbar, key,
        base::BindRepeating(
            &SiteMapPanel::CreateView,
            base::Owned(std::make_unique<SiteMapPanel>(browser))),
        base::BindRepeating([] { return kPanelWidth; }));
    entry->set_should_show_header(false);
    entry->set_should_show_ephemerally_in_toolbar(false);
    registry->Register(std::move(entry));
  }
  side_panel_ui->Toggle(key, SidePanelOpenTrigger::kAppMenu);
}
