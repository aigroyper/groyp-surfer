// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/ui/webui/new_tab_page_third_party/parallax_site_art_source.h"

#include <algorithm>
#include <map>
#include <memory>
#include <optional>
#include <utility>
#include <vector>

#include "base/base64.h"
#include "base/containers/span.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/functional/callback.h"
#include "base/hash/sha1.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/memory/ref_counted_memory.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_split.h"
#include "base/strings/string_util.h"
#include "base/strings/stringprintf.h"
#include "base/supports_user_data.h"
#include "base/task/thread_pool.h"
#include "base/time/time.h"
#include "base/values.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/common/webui_url_constants.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/storage_partition.h"
#include "net/base/ip_address.h"
#include "net/base/load_flags.h"
#include "net/base/url_util.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/cpp/shared_url_loader_factory.h"
#include "services/network/public/cpp/simple_url_loader.h"
#include "services/network/public/mojom/url_response_head.mojom.h"
#include "third_party/skia/include/core/SkBitmap.h"
#include "third_party/skia/include/core/SkColor.h"
#include "ui/gfx/codec/png_codec.h"
#include "url/gurl.h"

namespace {

constexpr char kSourceName[] = "parallax-site-art";
constexpr base::TimeDelta kRefreshAfter = base::Days(14);
constexpr base::TimeDelta kRetryEmptyAfter = base::Days(3);
constexpr size_t kMaxPageBytes = 768 * 1024;
constexpr size_t kMaxHeroBytes = 5 * 1024 * 1024;
constexpr size_t kMaxIconBytes = 1024 * 1024;

constexpr net::NetworkTrafficAnnotationTag kTrafficAnnotation =
    net::DefineNetworkTrafficAnnotation("parallax_site_art", R"(
        semantics {
          sender: "Parallax New Tab shortcut cards"
          description:
            "Fetches a New Tab shortcut's own page, share image and icon so "
            "the card can show the site's art."
          trigger: "A New Tab page shows a shortcut with no recent art."
          data: "None. Requests carry no cookies or credentials."
          destination: WEBSITE
        }
        policy {
          cookies_allowed: NO
          setting: "Settings > General > New Tab page > Show site images."
          policy_exception_justification: "Parallax-only feature."
        })");

std::string CacheKey(const GURL& url) {
  return base::ToLowerASCII(
             base::HexEncode(base::SHA1Hash(base::as_byte_span(url.spec()))))
      .substr(0, 24);
}

bool IsLocalHost(const GURL& url) {
  if (net::IsLocalhost(url)) {
    return true;
  }
  const std::string host(url.host());
  if (base::EndsWith(host, ".local") || base::EndsWith(host, ".lan") ||
      base::EndsWith(host, ".internal") || host.find('.') == std::string::npos) {
    return true;
  }
  net::IPAddress ip;
  return ip.AssignFromIPLiteral(url.HostNoBrackets()) && !ip.IsPubliclyRoutable();
}

// Attributes of one tag, lower-cased names.
std::map<std::string, std::string> ParseAttributes(std::string_view tag) {
  std::map<std::string, std::string> attrs;
  size_t i = 0;
  while (i < tag.size() && !base::IsAsciiWhitespace(tag[i])) {
    ++i;  // Tag name.
  }
  while (i < tag.size()) {
    while (i < tag.size() &&
           (base::IsAsciiWhitespace(tag[i]) || tag[i] == '/')) {
      ++i;
    }
    size_t name_start = i;
    while (i < tag.size() && tag[i] != '=' && !base::IsAsciiWhitespace(tag[i]) &&
           tag[i] != '/') {
      ++i;
    }
    std::string name =
        base::ToLowerASCII(tag.substr(name_start, i - name_start));
    while (i < tag.size() && base::IsAsciiWhitespace(tag[i])) {
      ++i;
    }
    std::string value;
    if (i < tag.size() && tag[i] == '=') {
      ++i;
      while (i < tag.size() && base::IsAsciiWhitespace(tag[i])) {
        ++i;
      }
      if (i < tag.size() && (tag[i] == '"' || tag[i] == '\'')) {
        const char quote = tag[i++];
        size_t end = tag.find(quote, i);
        if (end == std::string_view::npos) {
          end = tag.size();
        }
        value = std::string(tag.substr(i, end - i));
        i = end + 1;
      } else {
        size_t start = i;
        while (i < tag.size() && !base::IsAsciiWhitespace(tag[i])) {
          ++i;
        }
        value = std::string(tag.substr(start, i - start));
      }
    }
    if (!name.empty()) {
      attrs.emplace(name, value);
    }
  }
  return attrs;
}

std::string DecodeEntities(std::string value) {
  base::ReplaceSubstringsAfterOffset(&value, 0, "&amp;", "&");
  base::ReplaceSubstringsAfterOffset(&value, 0, "&#38;", "&");
  base::ReplaceSubstringsAfterOffset(&value, 0, "&quot;", "\"");
  return value;
}

struct Metadata {
  std::vector<GURL> heroes;
  std::vector<GURL> icons;  // Largest first.
  std::optional<SkColor> brand;
};

std::optional<SkColor> ParseColor(std::string value) {
  value = std::string(base::TrimWhitespaceASCII(value, base::TRIM_ALL));
  if (value.size() == 7 && value[0] == '#') {
    uint32_t rgb = 0;
    if (base::HexStringToUInt(value.substr(1), &rgb)) {
      return SkColorSetRGB((rgb >> 16) & 0xff, (rgb >> 8) & 0xff, rgb & 0xff);
    }
  }
  if (value.size() == 4 && value[0] == '#') {
    uint32_t rgb = 0;
    if (base::HexStringToUInt(value.substr(1), &rgb)) {
      return SkColorSetRGB(((rgb >> 8) & 0xf) * 17, ((rgb >> 4) & 0xf) * 17,
                           (rgb & 0xf) * 17);
    }
  }
  return std::nullopt;
}

Metadata ParseMetadata(const std::string& html, const GURL& base) {
  Metadata meta;
  std::vector<std::pair<int, GURL>> icons;
  const std::string lower = base::ToLowerASCII(html);
  const size_t head_end = lower.find("</head");
  const size_t limit = head_end == std::string::npos ? lower.size() : head_end;
  size_t pos = 0;
  while ((pos = lower.find('<', pos)) != std::string::npos && pos < limit) {
    const size_t end = lower.find('>', pos);
    if (end == std::string::npos) {
      break;
    }
    std::string_view tag = std::string_view(html).substr(pos + 1, end - pos - 1);
    std::string_view lower_tag =
        std::string_view(lower).substr(pos + 1, end - pos - 1);
    pos = end + 1;
    const bool is_meta = base::StartsWith(lower_tag, "meta");
    const bool is_link = base::StartsWith(lower_tag, "link");
    if (!is_meta && !is_link) {
      continue;
    }
    auto attrs = ParseAttributes(tag);
    if (is_meta) {
      const std::string key =
          base::ToLowerASCII(attrs.count("property") ? attrs["property"]
                                                     : attrs["name"]);
      const std::string content = DecodeEntities(attrs["content"]);
      if (key == "og:image" || key == "og:image:secure_url" ||
          key == "og:image:url" || key == "twitter:image" ||
          key == "twitter:image:src") {
        GURL url = base.Resolve(content);
        if (url.SchemeIsHTTPOrHTTPS()) {
          meta.heroes.push_back(url);
        }
      } else if (key == "theme-color" && !meta.brand) {
        meta.brand = ParseColor(content);
      }
    } else {
      const std::string rel = base::ToLowerASCII(attrs["rel"]);
      if (rel.find("icon") == std::string::npos ||
          rel.find("mask-icon") != std::string::npos) {
        continue;
      }
      GURL url = base.Resolve(DecodeEntities(attrs["href"]));
      if (!url.SchemeIsHTTPOrHTTPS()) {
        continue;
      }
      int size = rel.find("apple-touch-icon") != std::string::npos ? 180 : 16;
      for (const auto& part : base::SplitString(
               attrs["sizes"], " ", base::TRIM_WHITESPACE,
               base::SPLIT_WANT_NONEMPTY)) {
        int w = 0;
        if (base::StringToInt(part.substr(0, part.find_first_of("xX")), &w)) {
          size = std::max(size, w);
        }
      }
      if (base::EndsWith(url.path(), ".svg")) {
        size = std::max(size, 96);
      }
      icons.emplace_back(size, url);
    }
  }
  std::stable_sort(icons.begin(), icons.end(),
                   [](const auto& a, const auto& b) { return a.first > b.first; });
  for (auto& icon : icons) {
    meta.icons.push_back(icon.second);
  }
  meta.icons.push_back(base.Resolve("/apple-touch-icon.png"));
  meta.icons.push_back(base.Resolve("/favicon.ico"));
  return meta;
}

std::optional<SkColor> AverageColor(const std::string& png) {
  SkBitmap bitmap = gfx::PNGCodec::Decode(base::as_byte_span(png));
  if (bitmap.isNull() || bitmap.width() <= 0) {
    return std::nullopt;
  }
  uint64_t r = 0, g = 0, b = 0, n = 0;
  const int step = std::max(1, bitmap.width() / 32);
  for (int y = 0; y < bitmap.height(); y += step) {
    for (int x = 0; x < bitmap.width(); x += step) {
      SkColor c = bitmap.getColor(x, y);
      if (SkColorGetA(c) < 128) {
        continue;
      }
      r += SkColorGetR(c);
      g += SkColorGetG(c);
      b += SkColorGetB(c);
      ++n;
    }
  }
  if (!n) {
    return std::nullopt;
  }
  return SkColorSetRGB(r / n, g / n, b / n);
}

std::string DataUrl(const std::string& mime, const std::string& body) {
  return base::StrCat({"data:", mime, ";base64,", base::Base64Encode(body)});
}

std::optional<std::string> ReadCache(const base::FilePath& path) {
  std::string json;
  if (!base::ReadFileToString(path, &json)) {
    return std::nullopt;
  }
  return json;
}

void WriteCache(const base::FilePath& path, const std::string& json) {
  base::CreateDirectory(path.DirName());
  base::WriteFile(path, json);
}

// Fetches and caches art for one profile. Lives on the profile so loads in
// flight survive a New Tab page reload.
class SiteArtFetcher : public base::SupportsUserData::Data {
 public:
  using Callback = base::OnceCallback<void(std::string)>;

  explicit SiteArtFetcher(Profile* profile)
      : profile_(profile),
        cache_dir_(profile->GetPath().Append(FILE_PATH_LITERAL(
            "Parallax Site Art"))) {}

  static SiteArtFetcher* Get(Profile* profile) {
    static const char kKey[] = "ParallaxSiteArtFetcher";
    auto* fetcher = static_cast<SiteArtFetcher*>(profile->GetUserData(kKey));
    if (!fetcher) {
      auto owned = std::make_unique<SiteArtFetcher>(profile);
      fetcher = owned.get();
      profile->SetUserData(kKey, std::move(owned));
    }
    return fetcher;
  }

  void Request(const GURL& url, Callback callback) {
    if (!url.SchemeIsHTTPOrHTTPS() || IsLocalHost(url)) {
      std::move(callback).Run("{}");
      return;
    }
    const std::string key = CacheKey(url);
    auto& waiting = pending_[key];
    waiting.push_back(std::move(callback));
    if (waiting.size() > 1) {
      return;
    }
    base::ThreadPool::PostTaskAndReplyWithResult(
        FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE},
        base::BindOnce(&ReadCache, CachePath(key)),
        base::BindOnce(&SiteArtFetcher::OnCacheRead,
                       weak_factory_.GetWeakPtr(), url, key));
  }

 private:
  struct Job {
    GURL url;
    std::string key;
    Metadata meta;
    size_t hero_index = 0;
    size_t icon_index = 0;
    std::string hero;
    std::string icon;
    std::unique_ptr<network::SimpleURLLoader> loader;
  };

  base::FilePath CachePath(const std::string& key) const {
    return cache_dir_.AppendASCII(key + ".json");
  }

  void OnCacheRead(const GURL& url,
                   const std::string& key,
                   std::optional<std::string> json) {
    if (json) {
      std::optional<base::DictValue> dict = base::JSONReader::ReadDict(
          *json, base::JSON_PARSE_CHROMIUM_EXTENSIONS);
      if (dict) {
        const double fetched = dict->FindDouble("fetched").value_or(0);
        const bool empty =
            !dict->FindString("hero") && !dict->FindString("icon");
        const base::TimeDelta age =
            base::Time::Now() -
            base::Time::FromMillisecondsSinceUnixEpoch(fetched);
        if (age < (empty ? kRetryEmptyAfter : kRefreshAfter)) {
          Finish(key, *json);
          return;
        }
      }
    }
    auto job = std::make_unique<Job>();
    job->url = url;
    job->key = key;
    Load(std::move(job), url, "text/html,application/xhtml+xml",
         kMaxPageBytes, &SiteArtFetcher::OnPage);
  }

  using Step = void (SiteArtFetcher::*)(std::unique_ptr<Job>,
                                        std::optional<std::string>);

  void Load(std::unique_ptr<Job> job,
            const GURL& url,
            const char* accept,
            size_t max_bytes,
            Step next) {
    auto request = std::make_unique<network::ResourceRequest>();
    request->url = url;
    request->credentials_mode = network::mojom::CredentialsMode::kOmit;
    request->load_flags = net::LOAD_DO_NOT_SAVE_COOKIES;
    request->headers.SetHeader("Accept", accept);
    job->loader =
        network::SimpleURLLoader::Create(std::move(request), kTrafficAnnotation);
    job->loader->SetTimeoutDuration(base::Seconds(20));
    network::SimpleURLLoader* loader = job->loader.get();
    loader->DownloadToString(
        profile_->GetDefaultStoragePartition()
            ->GetURLLoaderFactoryForBrowserProcess()
            .get(),
        base::BindOnce(
            [](base::WeakPtr<SiteArtFetcher> self, std::unique_ptr<Job> job,
               Step next, std::optional<std::string> body) {
              if (self) {
                (self.get()->*next)(std::move(job), std::move(body));
              }
            },
            weak_factory_.GetWeakPtr(), std::move(job), next),
        max_bytes);
  }

  static std::string ResponseMime(const Job& job) {
    const network::mojom::URLResponseHead* head = job.loader->ResponseInfo();
    return head ? base::ToLowerASCII(head->mime_type) : std::string();
  }

  void OnPage(std::unique_ptr<Job> job, std::optional<std::string> body) {
    const GURL base = job->loader->GetFinalURL().is_valid()
                          ? job->loader->GetFinalURL()
                          : job->url;
    job->meta = ParseMetadata(body.value_or(std::string()), base);
    NextHero(std::move(job));
  }

  void NextHero(std::unique_ptr<Job> job) {
    if (job->hero_index < job->meta.heroes.size()) {
      const GURL url = job->meta.heroes[job->hero_index++];
      Load(std::move(job), url, "image/*", kMaxHeroBytes,
           &SiteArtFetcher::OnHero);
      return;
    }
    NextIcon(std::move(job));
  }

  void OnHero(std::unique_ptr<Job> job, std::optional<std::string> body) {
    const std::string mime = ResponseMime(*job);
    if (body && body->size() > 1024 && base::StartsWith(mime, "image/") &&
        mime != "image/svg+xml") {
      job->hero = DataUrl(mime, *body);
      NextIcon(std::move(job));
      return;
    }
    NextHero(std::move(job));
  }

  void NextIcon(std::unique_ptr<Job> job) {
    if (job->icon_index < job->meta.icons.size()) {
      const GURL url = job->meta.icons[job->icon_index++];
      Load(std::move(job), url, "image/*", kMaxIconBytes,
           &SiteArtFetcher::OnIcon);
      return;
    }
    Done(std::move(job));
  }

  void OnIcon(std::unique_ptr<Job> job, std::optional<std::string> body) {
    std::string mime = ResponseMime(*job);
    if (body && !body->empty() &&
        (base::StartsWith(mime, "image/") || mime.empty())) {
      if (mime.empty() || mime == "image/vnd.microsoft.icon") {
        mime = "image/x-icon";
      }
      job->icon = DataUrl(mime, *body);
      if (!job->meta.brand && mime == "image/png") {
        job->meta.brand = AverageColor(*body);
      }
      Done(std::move(job));
      return;
    }
    NextIcon(std::move(job));
  }

  void Done(std::unique_ptr<Job> job) {
    base::DictValue dict;
    dict.Set("fetched",
             base::Time::Now().InMillisecondsFSinceUnixEpoch());
    if (!job->hero.empty()) {
      dict.Set("hero", job->hero);
    }
    if (!job->icon.empty()) {
      dict.Set("icon", job->icon);
    }
    if (job->meta.brand && (!job->hero.empty() || !job->icon.empty())) {
      dict.Set("brand", base::StringPrintf(
                            "#%02x%02x%02x", SkColorGetR(*job->meta.brand),
                            SkColorGetG(*job->meta.brand),
                            SkColorGetB(*job->meta.brand)));
    }
    std::string json = base::WriteJson(dict).value_or("{}");
    base::ThreadPool::PostTask(
        FROM_HERE, {base::MayBlock(), base::TaskPriority::BEST_EFFORT},
        base::BindOnce(&WriteCache, CachePath(job->key), json));
    Finish(job->key, json);
  }

  void Finish(const std::string& key, const std::string& json) {
    auto it = pending_.find(key);
    if (it == pending_.end()) {
      return;
    }
    std::vector<Callback> callbacks = std::move(it->second);
    pending_.erase(it);
    for (auto& callback : callbacks) {
      std::move(callback).Run(json);
    }
  }

  raw_ptr<Profile> profile_;
  const base::FilePath cache_dir_;
  std::map<std::string, std::vector<Callback>> pending_;
  base::WeakPtrFactory<SiteArtFetcher> weak_factory_{this};
};

}  // namespace

ParallaxSiteArtSource::ParallaxSiteArtSource(Profile* profile)
    : profile_(profile) {}

ParallaxSiteArtSource::~ParallaxSiteArtSource() = default;

std::string ParallaxSiteArtSource::GetSource() {
  return kSourceName;
}

void ParallaxSiteArtSource::StartDataRequest(
    const GURL& url,
    const content::WebContents::Getter& wc_getter,
    GotDataCallback callback) {
  std::string target;
  net::GetValueForKeyInQuery(url, "url", &target);
  SiteArtFetcher::Get(profile_)->Request(
      GURL(target),
      base::BindOnce(
          [](GotDataCallback callback, std::string json) {
            std::move(callback).Run(
                base::MakeRefCounted<base::RefCountedString>(std::move(json)));
          },
          std::move(callback)));
}

std::string ParallaxSiteArtSource::GetMimeType(const GURL& url) {
  return "application/json";
}

bool ParallaxSiteArtSource::AllowCaching() {
  return false;
}

std::string ParallaxSiteArtSource::GetAccessControlAllowOriginForOrigin(
    const std::string& origin) {
  const std::string ntp = base::StrCat(
      {"chrome://", chrome::kChromeUINewTabPageThirdPartyHost});
  return origin == ntp ? origin : std::string();
}
