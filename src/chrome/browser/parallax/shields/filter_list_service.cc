// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/browser/parallax/shields/filter_list_service.h"

#include <algorithm>
#include <set>
#include <string_view>
#include <utility>

#include "base/check_is_test.h"
#include "base/files/file_enumerator.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/hash/hash.h"
#include "base/json/values_util.h"
#include "base/logging.h"
#include "base/no_destructor.h"
#include "base/path_service.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_split.h"
#include "base/strings/string_util.h"
#include "base/strings/strcat.h"
#include "base/task/sequenced_task_runner.h"
#include "base/task/thread_pool.h"
#include "chrome/browser/browser_process.h"
#include "chrome/common/chrome_paths.h"
#include "components/prefs/pref_registry_simple.h"
#include "components/prefs/pref_service.h"
#include "components/prefs/scoped_user_pref_update.h"
#include "components/subresource_filter/content/browser/ruleset_service.h"
#include "components/subresource_filter/core/browser/ruleset_version.h"
#include "components/subresource_filter/core/common/unindexed_ruleset.h"
#include "components/subresource_filter/tools/rule_parser/rule_parser.h"
#include "components/url_pattern_index/proto/rules.pb.h"
#include "net/base/load_flags.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/cpp/shared_url_loader_factory.h"
#include "services/network/public/cpp/simple_url_loader.h"
#include "services/network/public/mojom/url_response_head.mojom.h"
#include "net/http/http_response_headers.h"
#include "third_party/protobuf/src/google/protobuf/io/zero_copy_stream_impl_lite.h"

namespace parallax::shields {

namespace {

constexpr char kListEnabledPref[] = "parallax.shields.list_enabled";
constexpr char kCustomListsPref[] = "parallax.shields.custom_lists";
constexpr char kCustomFiltersPref[] = "parallax.shields.custom_filters";
constexpr char kListStatePref[] = "parallax.shields.list_state";

constexpr char kCustomFiltersId[] = "custom-filters";

// Lists are fetched again once they are this old.
constexpr base::TimeDelta kUpdateInterval = base::Hours(24);
// A failed download is tried again after this long.
constexpr base::TimeDelta kRetryInterval = base::Hours(1);
constexpr size_t kMaxListSize = 40 * 1024 * 1024;
// Nested !#include directives followed, as uBlock Origin does.
constexpr int kMaxIncludeDepth = 2;
// The subresource filter indexes at most 65535 explicit element hiding
// selectors. Leave room for its implicit ones.
constexpr size_t kMaxExplicitStyleRules = 60000;

struct BuiltInList {
  const char* id;
  const char* title;
  const char* description;
  const char* url;
  bool default_on;
};

// Brave's default lists, plus the opt-in ones it offers, from their
// publishers. None is hosted by Google.
constexpr BuiltInList kBuiltInLists[] = {
    {"easylist", "EasyList", "The main list of ads.",
     "https://easylist.to/easylist/easylist.txt", true},
    {"easyprivacy", "EasyPrivacy", "Trackers, analytics and web beacons.",
     "https://easylist.to/easylist/easyprivacy.txt", true},
    {"ublock-filters", "uBlock filters",
     "uBlock Origin's own ad and tracker rules.",
     "https://ublockorigin.github.io/uAssets/filters/filters.txt", true},
    {"ublock-privacy", "uBlock filters – Privacy",
     "More trackers, including ones EasyPrivacy misses.",
     "https://ublockorigin.github.io/uAssets/filters/privacy.txt", true},
    {"ublock-badware", "uBlock filters – Badware risks",
     "Sites known for scams, fake downloads and malware.",
     "https://ublockorigin.github.io/uAssets/filters/badware.txt", true},
    {"ublock-unbreak", "uBlock filters – Unbreak",
     "Exceptions that keep sites working with the other lists on.",
     "https://ublockorigin.github.io/uAssets/filters/unbreak.txt", true},
    {"peter-lowe", "Peter Lowe's Ad and tracking server list",
     "A short list of ad and tracking servers.",
     "https://pgl.yoyo.org/adservers/"
     "serverlist.php?hostformat=adblockplus&showintro=1&mimetype=plaintext",
     true},
    {"easylist-cookie", "EasyList Cookie List",
     "Hides cookie consent notices.",
     "https://secure.fanboy.co.nz/fanboy-cookiemonster.txt", true},
    {"adguard-app-banners", "AdGuard Mobile App Banners",
     "Hides \"Open in the app\" and \"Get the app\" notices.",
     "https://filters.adtidy.org/extension/ublock/filters/20.txt", false},
    {"fanboy-social", "Fanboy's Social Blocking List",
     "Share buttons, like boxes and social widgets.",
     "https://easylist.to/easylist/fanboy-social.txt", false},
    {"fanboy-annoyances", "Fanboy's Annoyance List",
     "Pop-overs, newsletter boxes, chat widgets and other clutter. Includes "
     "the cookie and social lists.",
     "https://secure.fanboy.co.nz/fanboy-annoyance.txt", false},
    {"ublock-annoyances", "uBlock filters – Annoyances",
     "uBlock Origin's clutter rules.",
     "https://ublockorigin.github.io/uAssets/filters/annoyances.txt", false},
    {"adguard-base", "AdGuard Base filter",
     "AdGuard's main list. Overlaps EasyList and is large.",
     "https://filters.adtidy.org/extension/ublock/filters/2.txt", false},
    {"adguard-tracking", "AdGuard Tracking Protection",
     "AdGuard's tracker list. Very large.",
     "https://filters.adtidy.org/extension/ublock/filters/3.txt", false},
    {"urlhaus", "Online Malicious URL Blocklist",
     "Addresses that currently spread malware (URLhaus).",
     "https://malware-filter.gitlab.io/malware-filter/urlhaus-filter-online.txt",
     false},
    {"phishing", "Phishing URL Blocklist",
     "Known phishing pages (OpenPhish, PhishTank).",
     "https://malware-filter.gitlab.io/malware-filter/phishing-filter.txt",
     false},
};

const net::NetworkTrafficAnnotationTag kTrafficAnnotation =
    net::DefineNetworkTrafficAnnotation("parallax_shields_filter_lists", R"(
        semantics {
          sender: "Parallax Shields"
          description:
            "Downloads the ad and tracker filter lists turned on in Settings "
            "> Shields > Filter lists, from each list's publisher."
          trigger: "Once a day, at startup, or Update now in Settings."
          data: "None. Requests carry no cookies or credentials."
          destination: OTHER
        }
        policy {
          cookies_allowed: NO
          setting: "Settings > Shields > Filter lists."
          policy_exception_justification: "Parallax-only feature."
        })");

// ---- Filter text handling (runs on the file sequence) ----

bool IsHostnameChar(char c) {
  return base::IsAsciiAlpha(c) || base::IsAsciiDigit(c) || c == '-' ||
         c == '.' || c == '_';
}

// uBlock Origin's short option names, as the subresource filter's parser
// (Adblock Plus syntax) spells them. Empty means drop the option.
std::string_view CanonicalOption(std::string_view option) {
  static constexpr std::pair<std::string_view, std::string_view> kAliases[] = {
      {"3p", "third-party"},
      {"~3p", "~third-party"},
      {"1p", "~third-party"},
      {"~1p", "third-party"},
      {"first-party", "~third-party"},
      {"~first-party", "third-party"},
      {"strict3p", "third-party"},
      {"strict1p", "~third-party"},
      {"xhr", "xmlhttprequest"},
      {"~xhr", "~xmlhttprequest"},
      {"frame", "subdocument"},
      {"~frame", "~subdocument"},
      {"css", "stylesheet"},
      {"~css", "~stylesheet"},
      {"doc", "document"},
      {"ghide", "generichide"},
      {"ehide", "elemhide"},
      {"important", ""},
      {"all", ""},
  };
  for (const auto& [alias, canonical] : kAliases) {
    if (option == alias) {
      return canonical;
    }
  }
  return option;
}

// Selectors that need uBlock Origin's or AdGuard's own engines (procedural
// filters, scriptlets, HTML filtering). The subresource filter can't apply
// them, and as CSS they would only fail to parse.
bool IsUnsupportedCosmeticRule(std::string_view line) {
  static constexpr std::string_view kMarkers[] = {
      "#?#",          "#$#",          "#@?#",       "#@$#",
      "##+js",        "#@#+js",       "##^",        "#%#",
      "$$",           ":has-text(",   ":-abp-",     ":xpath(",
      ":matches-css", ":upward(",     ":remove(",   ":style(",
      ":min-text-length", ":watch-attr", ":matches-path", ":others(",
      ":matches-attr", ":matches-prop", ":nth-ancestor", ":contains(",
      ":remove-attr(", ":remove-class(", ":matches-media("};
  for (std::string_view marker : kMarkers) {
    if (line.find(marker) != std::string_view::npos) {
      return true;
    }
  }
  return false;
}

// Rewrites one list line into the Adblock Plus syntax the parser reads, or
// returns false to skip it.
bool NormalizeLine(std::string_view line, std::string& out) {
  if (line.empty() || line[0] == '!' ||
      (line[0] == '#' && line.size() > 1 && line[1] == ' ')) {
    return false;
  }
  if (line[0] == '[') {
    return false;  // "[Adblock Plus 2.0]" headers.
  }

  // Cosmetic rules.
  if (line.find("##") != std::string_view::npos ||
      line.find("#@#") != std::string_view::npos) {
    if (IsUnsupportedCosmeticRule(line)) {
      return false;
    }
    out.assign(line);
    return true;
  }
  if (line.find("#?#") != std::string_view::npos ||
      line.find("#$#") != std::string_view::npos ||
      line.find("#%#") != std::string_view::npos) {
    return false;
  }

  // hosts files: "0.0.0.0 example.com".
  for (std::string_view prefix : {"0.0.0.0 ", "127.0.0.1 ", "0.0.0.0\t",
                                  "127.0.0.1\t"}) {
    if (line.starts_with(prefix)) {
      std::string_view host =
          base::TrimWhitespaceASCII(line.substr(prefix.size()), base::TRIM_ALL);
      size_t comment = host.find('#');
      if (comment != std::string_view::npos) {
        host = base::TrimWhitespaceASCII(host.substr(0, comment),
                                         base::TRIM_ALL);
      }
      if (host.empty() || host == "0.0.0.0" || host == "localhost" ||
          !std::ranges::all_of(host, IsHostnameChar)) {
        return false;
      }
      out = base::StrCat({"||", host, "^"});
      return true;
    }
  }

  // A bare hostname means that host, as in uBlock Origin. (As a plain
  // pattern it would match any address that merely contains it.)
  if (line.find('.') != std::string_view::npos &&
      std::ranges::all_of(line, IsHostnameChar) && line.front() != '.' &&
      line.back() != '.') {
    out = base::StrCat({"||", line, "^"});
    return true;
  }

  // Network rules: canonicalize uBlock Origin's option aliases.
  size_t dollar = std::string_view::npos;
  if (line.size() > 2 && line.front() == '/') {
    size_t end = line.rfind("/$");
    if (end != std::string_view::npos && end > 0) {
      dollar = end + 1;
    }
  } else {
    dollar = line.rfind('$');
  }
  if (dollar == std::string_view::npos || dollar + 1 >= line.size()) {
    out.assign(line);
    return true;
  }
  std::string_view options = line.substr(dollar + 1);
  // A '$' followed by something that isn't an option list is part of the
  // pattern.
  if (options.find_first_of("/?&=") != std::string_view::npos &&
      options.find("domain=") == std::string_view::npos &&
      options.find("from=") == std::string_view::npos) {
    out.assign(line);
    return true;
  }
  std::vector<std::string> kept;
  for (std::string_view option : base::SplitStringPiece(
           options, ",", base::TRIM_WHITESPACE, base::SPLIT_WANT_NONEMPTY)) {
    if (option.starts_with("from=")) {
      kept.push_back(base::StrCat({"domain=", option.substr(5)}));
      continue;
    }
    std::string_view canonical = CanonicalOption(option);
    if (!canonical.empty()) {
      kept.emplace_back(canonical);
    }
  }
  out.assign(line.substr(0, dollar));
  if (!kept.empty()) {
    out += '$';
    out += base::JoinString(kept, ",");
  }
  return true;
}

// Evaluates a uBlock Origin "!#if" condition for a Chromium browser.
class ConditionParser {
 public:
  explicit ConditionParser(std::string_view text) : text_(text) {}

  bool Parse() { return ParseOr(); }

 private:
  void SkipSpace() {
    while (pos_ < text_.size() && base::IsAsciiWhitespace(text_[pos_])) {
      ++pos_;
    }
  }
  bool ParseOr() {
    bool value = ParseAnd();
    SkipSpace();
    while (text_.substr(pos_).starts_with("||")) {
      pos_ += 2;
      value = ParseAnd() || value;
      SkipSpace();
    }
    return value;
  }
  bool ParseAnd() {
    bool value = ParseUnary();
    SkipSpace();
    while (text_.substr(pos_).starts_with("&&")) {
      pos_ += 2;
      value = ParseUnary() && value;
      SkipSpace();
    }
    return value;
  }
  bool ParseUnary() {
    SkipSpace();
    if (pos_ < text_.size() && text_[pos_] == '!') {
      ++pos_;
      return !ParseUnary();
    }
    if (pos_ < text_.size() && text_[pos_] == '(') {
      ++pos_;
      bool value = ParseOr();
      SkipSpace();
      if (pos_ < text_.size() && text_[pos_] == ')') {
        ++pos_;
      }
      return value;
    }
    size_t start = pos_;
    while (pos_ < text_.size() &&
           (base::IsAsciiAlpha(text_[pos_]) ||
            base::IsAsciiDigit(text_[pos_]) || text_[pos_] == '_')) {
      ++pos_;
    }
    std::string_view token = text_.substr(start, pos_ - start);
    if (token.empty()) {
      ++pos_;  // Skip a stray character rather than loop.
      return false;
    }
    return token == "env_chromium" || token == "cap_user_stylesheet";
  }

  std::string_view text_;
  size_t pos_ = 0;
};

std::string IncludeFileName(const std::string& list_id, const GURL& url) {
  return base::StrCat(
      {list_id, "-inc-",
       base::NumberToString(base::PersistentHash(url.spec())), ".txt"});
}

// Same-origin "!#include" targets of a list, as uBlock Origin allows.
std::vector<GURL> FindIncludes(std::string_view text, const GURL& base_url) {
  std::vector<GURL> includes;
  for (std::string_view line : base::SplitStringPiece(
           text, "\n", base::TRIM_WHITESPACE, base::SPLIT_WANT_NONEMPTY)) {
    if (!line.starts_with("!#include ")) {
      continue;
    }
    GURL url = base_url.Resolve(
        base::TrimWhitespaceASCII(line.substr(10), base::TRIM_ALL));
    if (url.is_valid() &&
        url::Origin::Create(url).IsSameOriginWith(base_url)) {
      includes.push_back(url);
    }
  }
  return includes;
}

struct ListInput {
  std::string id;
  base::FilePath path;
  GURL url;
  std::string text;  // Used instead of |path| when set (custom filters).
};

struct Rules {
  std::vector<url_pattern_index::proto::UrlRule> url_rules;
  std::vector<url_pattern_index::proto::StyleRule> site_style_rules;
  std::vector<url_pattern_index::proto::StyleRule> generic_style_rules;
  std::set<std::string> generic_selectors;
};

int AddRulesFromText(std::string_view text,
                     const ListInput& list,
                     const base::FilePath& dir,
                     int include_depth,
                     subresource_filter::RuleParser& parser,
                     Rules& rules) {
  int count = 0;
  // Each entry: whether lines are kept at this !#if depth.
  std::vector<bool> conditions;
  std::string normalized;
  for (std::string_view line : base::SplitStringPiece(
           text, "\n", base::TRIM_WHITESPACE, base::SPLIT_WANT_NONEMPTY)) {
    if (line.starts_with("!#if ")) {
      bool outer = conditions.empty() || conditions.back();
      conditions.push_back(outer &&
                           ConditionParser(line.substr(5)).Parse());
      continue;
    }
    if (line.starts_with("!#else")) {
      if (!conditions.empty()) {
        bool outer = conditions.size() < 2 || conditions[conditions.size() - 2];
        conditions.back() = outer && !conditions.back();
      }
      continue;
    }
    if (line.starts_with("!#endif")) {
      if (!conditions.empty()) {
        conditions.pop_back();
      }
      continue;
    }
    if (!conditions.empty() && !conditions.back()) {
      continue;
    }
    if (line.starts_with("!#include ")) {
      if (include_depth >= kMaxIncludeDepth || !list.url.is_valid()) {
        continue;
      }
      for (const GURL& url : FindIncludes(line, list.url)) {
        std::string included;
        if (base::ReadFileToString(dir.AppendASCII(IncludeFileName(list.id, url)),
                                   &included)) {
          ListInput nested = list;
          nested.url = url;
          count += AddRulesFromText(included, nested, dir, include_depth + 1,
                                    parser, rules);
        }
      }
      continue;
    }
    if (!NormalizeLine(line, normalized)) {
      continue;
    }
    switch (parser.Parse(normalized)) {
      case url_pattern_index::proto::RULE_TYPE_URL:
        rules.url_rules.push_back(parser.url_rule().ToProtobuf());
        ++count;
        break;
      case url_pattern_index::proto::RULE_TYPE_STYLE: {
        url_pattern_index::proto::StyleRule rule =
            parser.style_rule().ToProtobuf();
        if (rule.domains().empty()) {
          if (rule.semantics() ==
                  url_pattern_index::proto::RULE_SEMANTICS_ALLOWLIST ||
              (rule.classes().empty() && rule.ids().empty()) ||
              !rules.generic_selectors.insert(rule.selector()).second) {
            break;
          }
          rules.generic_style_rules.push_back(std::move(rule));
        } else {
          rules.site_style_rules.push_back(std::move(rule));
        }
        ++count;
        break;
      }
      default:
        break;
    }
  }
  return count;
}

}  // namespace

struct FilterListService::CompileResult {
  std::string version;
  base::FilePath ruleset_path;
  std::map<std::string, int> rules_per_list;
  int network_rules = 0;
  int cosmetic_rules = 0;
  // Lists whose downloaded file was gone; they're downloaded again.
  std::vector<std::string> missing;
};

namespace {

std::unique_ptr<FilterListService::CompileResult> CompileOnFileSequence(
    std::vector<ListInput> lists,
    base::FilePath dir) {
  auto result = std::make_unique<FilterListService::CompileResult>();
  base::CreateDirectory(dir);

  Rules rules;
  subresource_filter::RuleParser parser;
  for (const ListInput& list : lists) {
    std::string text = list.text;
    if (text.empty() && !base::ReadFileToString(list.path, &text)) {
      if (list.id != kCustomFiltersId) {
        result->missing.push_back(list.id);
      }
      continue;
    }
    result->rules_per_list[list.id] =
        AddRulesFromText(text, list, dir, 0, parser, rules);
  }

  // The subresource filter wants site-specific element hiding rules before
  // generic ones, and has a cap on how many it keeps.
  size_t style_budget = kMaxExplicitStyleRules;
  std::string serialized;
  {
    google::protobuf::io::StringOutputStream stream(&serialized);
    subresource_filter::UnindexedRulesetWriter writer(&stream);
    for (const auto& rule : rules.url_rules) {
      writer.AddUrlRule(rule);
    }
    for (const auto& rule : rules.site_style_rules) {
      if (style_budget == 0) {
        break;
      }
      --style_budget;
      writer.AddStyleRule(rule);
    }
    for (const auto& rule : rules.generic_style_rules) {
      // ".class" and "#id" alone are indexed without using up a slot.
      bool implicit = rule.classes_size() + rule.ids_size() == 1 &&
                      (rule.selector() == "." + (rule.classes_size()
                                                     ? rule.classes(0)
                                                     : std::string()) ||
                       rule.selector() ==
                           "#" + (rule.ids_size() ? rule.ids(0)
                                                  : std::string()));
      if (!implicit) {
        if (style_budget == 0) {
          continue;
        }
        --style_budget;
      }
      writer.AddStyleRule(rule);
    }
    writer.Finish();
  }

  result->network_rules = static_cast<int>(rules.url_rules.size());
  result->cosmetic_rules = static_cast<int>(rules.site_style_rules.size() +
                                            rules.generic_style_rules.size());
  // Bump the leading tag when the conversion itself changes, so a new build
  // reindexes lists that didn't change.
  result->version = base::StrCat(
      {"parallax1.", base::NumberToString(base::PersistentHash(serialized)),
       ".", base::NumberToString(serialized.size())});
  result->ruleset_path =
      dir.AppendASCII(base::StrCat({"ruleset-", result->version, ".pb"}));
  if (!base::PathExists(result->ruleset_path) &&
      !base::WriteFile(result->ruleset_path, serialized)) {
    LOG(ERROR) << "Parallax Shields: can't write " << result->ruleset_path;
    result->version.clear();
    return result;
  }

  // Keep the new ruleset and the one before it (it may still be indexing).
  std::vector<std::pair<base::Time, base::FilePath>> old;
  base::FileEnumerator files(dir, false, base::FileEnumerator::FILES,
                             FILE_PATH_LITERAL("ruleset-*.pb"));
  for (base::FilePath path = files.Next(); !path.empty();
       path = files.Next()) {
    if (path != result->ruleset_path) {
      old.emplace_back(files.GetInfo().GetLastModifiedTime(), path);
    }
  }
  std::ranges::sort(old, std::greater<>());
  for (size_t i = 1; i < old.size(); ++i) {
    base::DeleteFile(old[i].second);
  }
  return result;
}

bool WriteListFile(base::FilePath path, std::string body) {
  base::CreateDirectory(path.DirName());
  base::FilePath temp = path.AddExtensionASCII("part");
  return base::WriteFile(temp, body) && base::ReplaceFile(temp, path, nullptr);
}

}  // namespace

// static
void FilterListService::RegisterLocalStatePrefs(PrefRegistrySimple* registry) {
  registry->RegisterDictionaryPref(kListEnabledPref);
  registry->RegisterListPref(kCustomListsPref);
  registry->RegisterStringPref(kCustomFiltersPref, std::string());
  registry->RegisterDictionaryPref(kListStatePref);
}

// static
FilterListService* FilterListService::Get() {
  static base::NoDestructor<FilterListService> service;
  return service.get();
}

FilterListService::FilterListService()
    : file_task_runner_(base::ThreadPool::CreateSequencedTaskRunner(
          {base::MayBlock(), base::TaskPriority::USER_VISIBLE,
           base::TaskShutdownBehavior::SKIP_ON_SHUTDOWN})) {
  base::FilePath user_data_dir;
  base::PathService::Get(chrome::DIR_USER_DATA, &user_data_dir);
  dir_ = user_data_dir.AppendASCII("Parallax Shields");
}

FilterListService::~FilterListService() = default;

PrefService* FilterListService::local_state() const {
  return g_browser_process->local_state();
}

void FilterListService::Start() {
  if (started_) {
    return;
  }
  started_ = true;
  LoadState();
  ScheduleCompile();
  // Give startup a moment before downloading.
  update_timer_.Start(FROM_HERE, kRetryInterval,
                      base::BindRepeating(&FilterListService::CheckForUpdates,
                                          weak_factory_.GetWeakPtr(), false));
  base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
      FROM_HERE,
      base::BindOnce(&FilterListService::CheckForUpdates,
                     weak_factory_.GetWeakPtr(), false),
      base::Seconds(5));
}

std::vector<FilterList> FilterListService::AllLists() const {
  std::vector<FilterList> lists;
  for (const BuiltInList& built_in : kBuiltInLists) {
    lists.push_back({built_in.id, built_in.title, built_in.description,
                     GURL(built_in.url), built_in.default_on, false});
  }
  for (const base::Value& value : local_state()->GetList(kCustomListsPref)) {
    const base::DictValue* dict = value.GetIfDict();
    if (!dict) {
      continue;
    }
    const std::string* id = dict->FindString("id");
    const std::string* url = dict->FindString("url");
    if (!id || !url) {
      continue;
    }
    const std::string* title = dict->FindString("title");
    lists.push_back({*id, title && !title->empty() ? *title : *url,
                     std::string(), GURL(*url), true, true});
  }
  return lists;
}

const FilterList* FilterListService::FindList(const std::string& id) const {
  static base::NoDestructor<std::vector<FilterList>> cache;
  *cache = AllLists();
  for (const FilterList& list : *cache) {
    if (list.id == id) {
      return &list;
    }
  }
  return nullptr;
}

bool FilterListService::IsEnabled(const FilterList& list) const {
  std::optional<bool> enabled =
      local_state()->GetDict(kListEnabledPref).FindBool(list.id);
  return enabled.value_or(list.default_on);
}

base::FilePath FilterListService::ListPath(const FilterList& list) const {
  return dir_.AppendASCII(list.id + ".txt");
}

void FilterListService::LoadState() {
  for (const auto [id, value] : local_state()->GetDict(kListStatePref)) {
    const base::DictValue* dict = value.GetIfDict();
    if (!dict) {
      continue;
    }
    ListState& state = state_[id];
    if (const base::Value* updated = dict->Find("updated")) {
      state.updated = base::ValueToTime(updated).value_or(base::Time());
    }
    state.rules = dict->FindInt("rules").value_or(0);
    if (const std::string* error = dict->FindString("error")) {
      state.error = *error;
    }
  }
}

void FilterListService::SaveState() {
  base::DictValue dict;
  for (const auto& [id, state] : state_) {
    dict.Set(id, base::DictValue()
                     .Set("updated", base::TimeToValue(state.updated))
                     .Set("rules", state.rules)
                     .Set("error", state.error));
  }
  local_state()->SetDict(kListStatePref, std::move(dict));
}

base::ListValue FilterListService::GetListsForSettings() const {
  base::ListValue result;
  for (const FilterList& list : AllLists()) {
    auto it = state_.find(list.id);
    ListState state = it == state_.end() ? ListState() : it->second;
    result.Append(
        base::DictValue()
            .Set("id", list.id)
            .Set("title", list.title)
            .Set("description", list.description)
            .Set("url", list.url.spec())
            .Set("enabled", IsEnabled(list))
            .Set("custom", list.custom)
            .Set("rules", state.rules)
            .Set("error", state.error)
            .Set("downloading", state.downloading)
            .Set("updated", state.updated.is_null()
                                ? 0.0
                                : state.updated.InMillisecondsFSinceUnixEpoch()));
  }
  return result;
}

void FilterListService::SetListEnabled(const std::string& id, bool enabled) {
  const FilterList* list = FindList(id);
  if (!list) {
    return;
  }
  bool default_on = list->default_on;
  // No file checks here (the UI thread can't block): a list that was never
  // downloaded has no update time.
  bool needs_download = enabled && state_[id].updated.is_null();
  FilterList copy = *list;
  {
    ScopedDictPrefUpdate update(local_state(), kListEnabledPref);
    if (enabled == default_on) {
      update->Remove(id);
    } else {
      update->Set(id, enabled);
    }
  }
  if (needs_download) {
    Download(copy, copy.url, 0);
  }
  ScheduleCompile();
  NotifyChanged();
}

bool FilterListService::AddCustomList(const GURL& url) {
  if (!url.is_valid() || !url.SchemeIsHTTPOrHTTPS()) {
    return false;
  }
  for (const FilterList& list : AllLists()) {
    if (list.url == url) {
      return false;
    }
  }
  std::string id = base::StrCat(
      {"custom-", base::NumberToString(base::PersistentHash(url.spec()))});
  {
    ScopedListPrefUpdate update(local_state(), kCustomListsPref);
    update->Append(base::DictValue()
                       .Set("id", id)
                       .Set("url", url.spec())
                       .Set("title", base::StrCat({url.host(), url.path()})));
  }
  Download({id, url.spec(), std::string(), url, true, true}, url, 0);
  NotifyChanged();
  return true;
}

void FilterListService::RemoveCustomList(const std::string& id) {
  {
    ScopedListPrefUpdate update(local_state(), kCustomListsPref);
    update->EraseIf([&id](const base::Value& value) {
      const base::DictValue* dict = value.GetIfDict();
      const std::string* list_id = dict ? dict->FindString("id") : nullptr;
      return list_id && *list_id == id;
    });
  }
  {
    ScopedDictPrefUpdate update(local_state(), kListEnabledPref);
    update->Remove(id);
  }
  state_.erase(id);
  SaveState();
  file_task_runner_->PostTask(
      FROM_HERE, base::BindOnce(base::IgnoreResult(&base::DeleteFile),
                                dir_.AppendASCII(id + ".txt")));
  ScheduleCompile();
  NotifyChanged();
}

std::string FilterListService::GetCustomFilters() const {
  return local_state()->GetString(kCustomFiltersPref);
}

void FilterListService::SetCustomFilters(const std::string& filters) {
  local_state()->SetString(kCustomFiltersPref, filters);
  ScheduleCompile();
  NotifyChanged();
}

void FilterListService::UpdateNow() {
  CheckForUpdates(true);
}

void FilterListService::CheckForUpdates(bool force) {
  base::Time now = base::Time::Now();
  for (const FilterList& list : AllLists()) {
    if (!IsEnabled(list) || loaders_.contains(list.id)) {
      continue;
    }
    const ListState& state = state_[list.id];
    bool fresh = !state.updated.is_null() &&
                 now - state.updated < kUpdateInterval;
    if (!force && fresh) {
      continue;
    }
    Download(list, list.url, 0);
  }
}

void FilterListService::Download(const FilterList& list,
                                 GURL url,
                                 int include_depth) {
  std::string key = include_depth == 0 ? list.id
                                       : list.id + "|" + url.spec();
  if (loaders_.contains(key)) {
    return;
  }
  auto request = std::make_unique<network::ResourceRequest>();
  request->url = url;
  request->credentials_mode = network::mojom::CredentialsMode::kOmit;
  request->load_flags = net::LOAD_BYPASS_CACHE;
  auto loader = network::SimpleURLLoader::Create(std::move(request),
                                                 kTrafficAnnotation);
  loader->SetTimeoutDuration(base::Minutes(2));
  loader->SetRetryOptions(
      1, network::SimpleURLLoader::RETRY_ON_5XX |
             network::SimpleURLLoader::RETRY_ON_NETWORK_CHANGE);
  network::SimpleURLLoader* raw = loader.get();
  loaders_[key] = std::move(loader);
  ++pending_downloads_;
  if (include_depth == 0) {
    state_[list.id].downloading = true;
    NotifyChanged();
  }
  // DownloadToString caps at 5 MB (a DCHECK); some lists are bigger, so
  // download unbounded and enforce kMaxListSize here.
  raw->DownloadToStringOfUnboundedSizeUntilCrashAndDie(
      g_browser_process->shared_url_loader_factory().get(),
      base::BindOnce(
          [](base::WeakPtr<FilterListService> self, std::string id, GURL url,
             int depth, std::string key, std::optional<std::string> body) {
            if (!self) {
              return;
            }
            if (body && body->size() > kMaxListSize) {
              body.reset();
            }
            auto node = self->loaders_.extract(key);
            self->OnDownloaded(std::move(id), std::move(url), depth,
                               std::move(node.mapped()), std::move(body));
          },
          weak_factory_.GetWeakPtr(), list.id, url, include_depth, key));
}

void FilterListService::OnDownloaded(
    std::string id,
    GURL url,
    int include_depth,
    std::unique_ptr<network::SimpleURLLoader> loader,
    std::optional<std::string> body) {
  --pending_downloads_;
  ListState& state = state_[id];
  if (include_depth == 0) {
    state.downloading = false;
  }
  int response_code = 0;
  if (loader && loader->ResponseInfo() && loader->ResponseInfo()->headers) {
    response_code = loader->ResponseInfo()->headers->response_code();
  }
  if (!body || body->empty() || response_code >= 400) {
    if (include_depth == 0) {
      state.error = body ? base::StrCat({"HTTP error ",
                                         base::NumberToString(response_code)})
                         : "Couldn't download the list";
      SaveState();
      NotifyChanged();
    }
    if (pending_downloads_ == 0 && compile_after_downloads_) {
      compile_after_downloads_ = false;
      ScheduleCompile();
    }
    return;
  }

  base::FilePath path =
      include_depth == 0 ? dir_.AppendASCII(id + ".txt")
                         : dir_.AppendASCII(IncludeFileName(id, url));
  std::vector<GURL> includes;
  if (include_depth < kMaxIncludeDepth) {
    includes = FindIncludes(*body, url);
  }
  if (include_depth == 0) {
    state.error.clear();
    state.updated = base::Time::Now();
  }
  file_task_runner_->PostTaskAndReplyWithResult(
      FROM_HERE, base::BindOnce(&WriteListFile, path, std::move(*body)),
      base::BindOnce(
          [](base::WeakPtr<FilterListService> self, std::string id,
             std::vector<GURL> includes, int depth, bool) {
            if (self) {
              self->OnSaved(std::move(id), std::move(includes), depth);
            }
          },
          weak_factory_.GetWeakPtr(), id, std::move(includes), include_depth));
}

void FilterListService::OnSaved(std::string id,
                                std::vector<GURL> includes,
                                int include_depth) {
  const FilterList* list = FindList(id);
  if (list) {
    FilterList copy = *list;
    for (const GURL& include : includes) {
      Download(copy, include, include_depth + 1);
    }
  }
  SaveState();
  NotifyChanged();
  // Compile once the burst of downloads is over.
  compile_after_downloads_ = true;
  if (pending_downloads_ == 0) {
    compile_after_downloads_ = false;
    ScheduleCompile();
  }
}

void FilterListService::ScheduleCompile() {
  compile_timer_.Start(FROM_HERE, base::Seconds(1),
                       base::BindOnce(&FilterListService::Compile,
                                      weak_factory_.GetWeakPtr()));
}

void FilterListService::Compile() {
  std::vector<ListInput> inputs;
  for (const FilterList& list : AllLists()) {
    if (IsEnabled(list)) {
      inputs.push_back({list.id, ListPath(list), list.url, std::string()});
    }
  }
  std::string custom = GetCustomFilters();
  if (!base::TrimWhitespaceASCII(custom, base::TRIM_ALL).empty()) {
    inputs.push_back({kCustomFiltersId, base::FilePath(), GURL(), custom});
  }
  file_task_runner_->PostTaskAndReplyWithResult(
      FROM_HERE, base::BindOnce(&CompileOnFileSequence, std::move(inputs), dir_),
      base::BindOnce(&FilterListService::OnCompiled,
                     weak_factory_.GetWeakPtr()));
}

void FilterListService::OnCompiled(std::unique_ptr<CompileResult> result) {
  for (const auto& [id, rules] : result->rules_per_list) {
    if (id != kCustomFiltersId) {
      state_[id].rules = rules;
    }
  }
  for (const std::string& id : result->missing) {
    state_[id].updated = base::Time();
  }
  if (!result->missing.empty()) {
    CheckForUpdates(false);
  }
  network_rule_count_ = result->network_rules;
  cosmetic_rule_count_ = result->cosmetic_rules;
  SaveState();
  NotifyChanged();
  if (result->version.empty()) {
    return;
  }
  subresource_filter::RulesetService* ruleset_service =
      g_browser_process->subresource_filter_ruleset_service();
  if (!ruleset_service) {
    LOG(ERROR) << "Parallax Shields: no subresource filter ruleset service";
    return;
  }
  subresource_filter::UnindexedRulesetInfo info;
  info.content_version = result->version;
  info.ruleset_path = result->ruleset_path;
  ruleset_service->IndexAndStoreAndPublishRulesetIfNeeded(info);
}

void FilterListService::NotifyChanged() {
  for (Observer& observer : observers_) {
    observer.OnFilterListsChanged();
  }
}

void FilterListService::AddObserver(Observer* observer) {
  observers_.AddObserver(observer);
}

void FilterListService::RemoveObserver(Observer* observer) {
  observers_.RemoveObserver(observer);
}

}  // namespace parallax::shields
