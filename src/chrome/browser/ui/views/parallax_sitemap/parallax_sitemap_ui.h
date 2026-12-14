// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_VIEWS_PARALLAX_SITEMAP_PARALLAX_SITEMAP_UI_H_
#define CHROME_BROWSER_UI_VIEWS_PARALLAX_SITEMAP_PARALLAX_SITEMAP_UI_H_

#include "content/public/browser/web_ui_controller.h"
#include "content/public/browser/webui_config.h"

class BrowserWindowInterface;
class ParallaxSiteMapUI;

// chrome://parallax-sitemap: the pages of the site in the active tab, as a
// folder tree of paths, from its sitemaps, the links on the page and a small
// crawl. Shows in the side panel (More Tools > Site Map). Its files
// (assistant/sitemap) are read from Parallax.app's Resources at runtime, like
// the assistant column's, so the page changes without a Chromium rebuild.
class ParallaxSiteMapUIConfig
    : public content::DefaultWebUIConfig<ParallaxSiteMapUI> {
 public:
  ParallaxSiteMapUIConfig();
};

class ParallaxSiteMapUI : public content::WebUIController {
 public:
  explicit ParallaxSiteMapUI(content::WebUI* web_ui);
  ParallaxSiteMapUI(const ParallaxSiteMapUI&) = delete;
  ParallaxSiteMapUI& operator=(const ParallaxSiteMapUI&) = delete;
  ~ParallaxSiteMapUI() override;

  WEB_UI_CONTROLLER_TYPE_DECL();
};

// Opens or closes the Site Map side panel in `browser`.
void ToggleParallaxSiteMap(BrowserWindowInterface* browser);

#endif  // CHROME_BROWSER_UI_VIEWS_PARALLAX_SITEMAP_PARALLAX_SITEMAP_UI_H_
