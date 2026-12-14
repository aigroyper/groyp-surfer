// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_RENDERER_PARALLAX_COSMETIC_FILTER_H_
#define CHROME_RENDERER_PARALLAX_COSMETIC_FILTER_H_

#include <set>
#include <string>
#include <vector>

#include "base/memory/weak_ptr.h"
#include "content/public/renderer/render_frame_observer.h"

namespace subresource_filter {
class SubresourceFilterAgent;
}

namespace parallax {

// Parallax Shields element hiding ("cosmetic filtering"), per frame.
//
// Chromium's subresource filter already indexes element hiding rules
// ("example.com##.ad", "##.ad-banner") next to its network rules, but
// nothing in Chromium applies them yet. This does, the way uBlock Origin
// and Brave do:
//  - selectors for the document's own site go in as a user style sheet as
//    soon as the document element exists;
//  - generic selectors are indexed by class and id, so an isolated-world
//    script reports the classes and ids that appear in the page and only
//    the selectors that can match them are added.
// It runs only where Shields activated the filter for the page.
class CosmeticFilter : public content::RenderFrameObserver {
 public:
  CosmeticFilter(content::RenderFrame* render_frame,
                 subresource_filter::SubresourceFilterAgent* agent);
  CosmeticFilter(const CosmeticFilter&) = delete;
  CosmeticFilter& operator=(const CosmeticFilter&) = delete;
  ~CosmeticFilter() override;

 private:
  // content::RenderFrameObserver:
  void DidCreateNewDocument() override;
  void DidCreateDocumentElement() override;
  void DidCreateScriptContext(v8::Local<v8::Context> context,
                              int32_t world_id) override;
  void OnDestruct() override;

  // Called by the page scanner with classes and ids it hasn't reported.
  void OnClassesAndIds(const std::vector<std::string>& classes,
                       const std::vector<std::string>& ids);
  void InsertSelectors(const std::vector<std::string_view>& selectors);

  base::WeakPtr<subresource_filter::SubresourceFilterAgent> agent_;
  bool active_ = false;
  std::set<std::string> inserted_;
  base::WeakPtrFactory<CosmeticFilter> weak_factory_{this};
};

}  // namespace parallax

#endif  // CHROME_RENDERER_PARALLAX_COSMETIC_FILTER_H_
