// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_WEBUI_NEW_TAB_PAGE_THIRD_PARTY_PARALLAX_SITE_ART_SOURCE_H_
#define CHROME_BROWSER_UI_WEBUI_NEW_TAB_PAGE_THIRD_PARTY_PARALLAX_SITE_ART_SOURCE_H_

#include <string>

#include "base/memory/raw_ptr.h"
#include "content/public/browser/url_data_source.h"

class Profile;

// Parallax: chrome://parallax-site-art/?url=<shortcut url> answers with JSON
// {"hero": data URL, "icon": data URL, "brand": "#rrggbb"} for a New Tab
// shortcut card, like Parallax WebKit's SiteArtStore. The art comes from the
// site itself (share image, touch icon, theme color), fetched without
// cookies, kept on disk for two weeks. Empty results are retried after three
// days. Local-network hosts are skipped.
class ParallaxSiteArtSource : public content::URLDataSource {
 public:
  explicit ParallaxSiteArtSource(Profile* profile);
  ParallaxSiteArtSource(const ParallaxSiteArtSource&) = delete;
  ParallaxSiteArtSource& operator=(const ParallaxSiteArtSource&) = delete;
  ~ParallaxSiteArtSource() override;

  // content::URLDataSource:
  std::string GetSource() override;
  void StartDataRequest(const GURL& url,
                        const content::WebContents::Getter& wc_getter,
                        GotDataCallback callback) override;
  std::string GetMimeType(const GURL& url) override;
  bool AllowCaching() override;
  std::string GetAccessControlAllowOriginForOrigin(
      const std::string& origin) override;

 private:
  raw_ptr<Profile> profile_;
};

#endif  // CHROME_BROWSER_UI_WEBUI_NEW_TAB_PAGE_THIRD_PARTY_PARALLAX_SITE_ART_SOURCE_H_
