// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_VIEWS_PARALLAX_ASSISTANT_PARALLAX_ASSISTANT_UI_H_
#define CHROME_BROWSER_UI_VIEWS_PARALLAX_ASSISTANT_PARALLAX_ASSISTANT_UI_H_

#include "content/public/browser/web_ui_controller.h"
#include "content/public/browser/webui_config.h"

class BrowserWindowInterface;

namespace content {
class WebContents;
}

class ParallaxAssistantUI;

// chrome://parallax-assistant: the assistant column's page. It shows in the
// docked side panel (ParallaxAssistantPanel) and can open in a tab. Its
// files (assistant/ui) are read from Parallax.app's Resources at runtime, so
// the column's look and logic change without a Chromium rebuild.
class ParallaxAssistantUIConfig
    : public content::DefaultWebUIConfig<ParallaxAssistantUI> {
 public:
  ParallaxAssistantUIConfig();
};

class ParallaxAssistantUI : public content::WebUIController {
 public:
  explicit ParallaxAssistantUI(content::WebUI* web_ui);
  ParallaxAssistantUI(const ParallaxAssistantUI&) = delete;
  ParallaxAssistantUI& operator=(const ParallaxAssistantUI&) = delete;
  ~ParallaxAssistantUI() override;

  WEB_UI_CONTROLLER_TYPE_DECL();
};

// The side panel tells the column page which window it works in. A page
// opened in a tab finds its window through the tab.
void SetParallaxAssistantWindow(content::WebContents* contents,
                                BrowserWindowInterface* browser);

#endif  // CHROME_BROWSER_UI_VIEWS_PARALLAX_ASSISTANT_PARALLAX_ASSISTANT_UI_H_
