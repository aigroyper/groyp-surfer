// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/renderer/parallax/cosmetic_filter.h"

#include <string_view>

#include "base/functional/bind.h"
#include "base/strings/strcat.h"
#include "chrome/common/chrome_isolated_world_ids.h"
#include "components/subresource_filter/content/renderer/subresource_filter_agent.h"
#include "components/subresource_filter/content/renderer/web_document_subresource_filter_impl.h"
#include "components/subresource_filter/core/common/indexed_ruleset.h"
#include "content/public/renderer/render_frame.h"
#include "gin/converter.h"
#include "gin/function_template.h"
#include "third_party/blink/public/platform/scheduler/web_agent_group_scheduler.h"
#include "third_party/blink/public/platform/web_string.h"
#include "third_party/blink/public/web/web_document.h"
#include "third_party/blink/public/web/web_local_frame.h"
#include "third_party/blink/public/web/web_script_source.h"
#include "v8/include/v8-context.h"
#include "v8/include/v8-function.h"
#include "v8/include/v8-object.h"

namespace parallax {

namespace {

constexpr char kQueryFunction[] = "__parallaxCosmetic";

// Collects class names and ids as the page builds itself and hands new ones
// to the browser-built index in small batches. Runs in its own world, so the
// page can't see or tamper with it.
constexpr char kScannerScript[] = R"JS((function () {
  var report = globalThis.__parallaxCosmetic;
  if (typeof report !== "function" || globalThis.__parallaxCosmeticRunning) return;
  globalThis.__parallaxCosmeticRunning = true;
  var seenClasses = new Set(), seenIds = new Set();
  var classes = [], ids = [], queued = false;
  function note(el) {
    var id = el.id;
    if (id && typeof id === "string" && !seenIds.has(id)) { seenIds.add(id); ids.push(id); }
    var list = el.classList;
    if (list) {
      for (var i = 0; i < list.length; i++) {
        var c = list[i];
        if (!seenClasses.has(c)) { seenClasses.add(c); classes.push(c); }
      }
    }
  }
  function flush() {
    queued = false;
    if (!classes.length && !ids.length) return;
    var c = classes, d = ids;
    classes = []; ids = [];
    try { report(c, d); } catch (e) {}
  }
  function queue() {
    if (!queued) { queued = true; Promise.resolve().then(flush); }
  }
  function scan(root) {
    if (!root || root.nodeType !== 1) return;
    note(root);
    var all = root.querySelectorAll("[id],[class]");
    for (var i = 0; i < all.length; i++) note(all[i]);
  }
  var root = document.documentElement;
  if (!root) return;
  scan(root);
  flush();
  new MutationObserver(function (records) {
    for (var i = 0; i < records.length; i++) {
      var r = records[i];
      if (r.type === "attributes") { note(r.target); continue; }
      var added = r.addedNodes;
      for (var j = 0; j < added.length; j++) scan(added[j]);
    }
    queue();
  }).observe(root, { childList: true, subtree: true, attributes: true,
                     attributeFilter: ["id", "class"] });
})();)JS";

subresource_filter::WebDocumentSubresourceFilterImpl* ActiveFilter(
    subresource_filter::SubresourceFilterAgent* agent) {
  if (!agent) {
    return nullptr;
  }
  subresource_filter::WebDocumentSubresourceFilterImpl* filter =
      agent->GetFilterForCurrentDocument();
  if (!filter || filter->activation_state().activation_level !=
                     subresource_filter::mojom::ActivationLevel::kEnabled) {
    return nullptr;
  }
  return filter;
}

}  // namespace

CosmeticFilter::CosmeticFilter(
    content::RenderFrame* render_frame,
    subresource_filter::SubresourceFilterAgent* agent)
    : content::RenderFrameObserver(render_frame),
      agent_(agent ? agent->GetWeakPtr() : nullptr) {}

CosmeticFilter::~CosmeticFilter() = default;

void CosmeticFilter::DidCreateNewDocument() {
  active_ = false;
  inserted_.clear();
}

void CosmeticFilter::DidCreateDocumentElement() {
  subresource_filter::WebDocumentSubresourceFilterImpl* filter =
      ActiveFilter(agent_.get());
  if (!filter) {
    return;
  }
  const GURL url = render_frame()->GetWebFrame()->GetDocument().Url();
  if (!url.SchemeIsHTTPOrHTTPS()) {
    return;
  }
  active_ = true;

  std::vector<std::string_view> selectors;
  filter->GetDomainSelectors(selectors);
  InsertSelectors(selectors);

  // Generic rules, by class and id.
  render_frame()->GetWebFrame()->ExecuteScriptInIsolatedWorld(
      ISOLATED_WORLD_ID_PARALLAX_SHIELDS,
      blink::WebScriptSource(blink::WebString::FromUtf8(kScannerScript)),
      blink::BackForwardCacheAware::kAllow);
}

void CosmeticFilter::DidCreateScriptContext(v8::Local<v8::Context> context,
                                            int32_t world_id) {
  if (world_id != ISOLATED_WORLD_ID_PARALLAX_SHIELDS || !active_) {
    return;
  }
  v8::Isolate* isolate =
      render_frame()->GetWebFrame()->GetAgentGroupScheduler()->Isolate();
  v8::HandleScope handle_scope(isolate);
  v8::Context::Scope context_scope(context);
  context->Global()
      ->Set(context, gin::StringToSymbol(isolate, kQueryFunction),
            gin::CreateFunctionTemplate(
                isolate, base::BindRepeating(&CosmeticFilter::OnClassesAndIds,
                                             weak_factory_.GetWeakPtr()))
                ->GetFunction(context)
                .ToLocalChecked())
      .Check();
}

void CosmeticFilter::OnClassesAndIds(const std::vector<std::string>& classes,
                                     const std::vector<std::string>& ids) {
  if (!active_) {
    return;
  }
  subresource_filter::WebDocumentSubresourceFilterImpl* filter =
      ActiveFilter(agent_.get());
  if (!filter) {
    return;
  }
  std::vector<std::string_view> selectors;
  for (const std::string& name : classes) {
    uint32_t hash = subresource_filter::GetStyleRuleHash(name);
    if (filter->MaybeHasStyleRule(hash)) {
      filter->GetSelectorsByClass(name, hash, selectors);
    }
  }
  for (const std::string& name : ids) {
    uint32_t hash = subresource_filter::GetStyleRuleHash(name);
    if (filter->MaybeHasStyleRule(hash)) {
      filter->GetSelectorsById(name, hash, selectors);
    }
  }
  InsertSelectors(selectors);
}

void CosmeticFilter::InsertSelectors(
    const std::vector<std::string_view>& selectors) {
  std::string css;
  for (std::string_view selector : selectors) {
    if (selector.empty() || !inserted_.emplace(selector).second) {
      continue;
    }
    // One rule per selector: a selector Blink can't parse drops only itself.
    base::StrAppend(&css, {selector, "{display:none!important}\n"});
  }
  if (css.empty()) {
    return;
  }
  render_frame()->GetWebFrame()->GetDocument().InsertStyleSheet(
      blink::WebString::FromUtf8(css), nullptr, blink::WebCssOrigin::kUser);
}

void CosmeticFilter::OnDestruct() {
  delete this;
}

}  // namespace parallax
