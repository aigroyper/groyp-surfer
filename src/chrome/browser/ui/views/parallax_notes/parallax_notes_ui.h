// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_VIEWS_PARALLAX_NOTES_PARALLAX_NOTES_UI_H_
#define CHROME_BROWSER_UI_VIEWS_PARALLAX_NOTES_PARALLAX_NOTES_UI_H_

#include "content/public/browser/web_ui_controller.h"
#include "content/public/browser/webui_config.h"

class BrowserWindowInterface;
class ParallaxNotesUI;

// chrome://parallax-notes: Markdown notes kept as plain .md files in a folder
// on disk (~/Documents/Parallax unless the person picks another), edited in a
// rich-text editor. Shows in the side panel (More Tools > Notes) or in a tab;
// the panel's Expand button moves the note to a tab. Export to PDF, HTML and
// Markdown. The page's files (assistant/notes) are read from Parallax.app's
// Resources at runtime, like the assistant column's, so the editor changes
// without a Chromium rebuild.
class ParallaxNotesUIConfig
    : public content::DefaultWebUIConfig<ParallaxNotesUI> {
 public:
  ParallaxNotesUIConfig();
};

class ParallaxNotesUI : public content::WebUIController {
 public:
  explicit ParallaxNotesUI(content::WebUI* web_ui);
  ParallaxNotesUI(const ParallaxNotesUI&) = delete;
  ParallaxNotesUI& operator=(const ParallaxNotesUI&) = delete;
  ~ParallaxNotesUI() override;

  WEB_UI_CONTROLLER_TYPE_DECL();
};

// Opens or closes the Notes side panel in `browser`.
void ToggleParallaxNotes(BrowserWindowInterface* browser);

// Opens chrome://parallax-notes in a new tab of `browser`.
void OpenParallaxNotesTab(BrowserWindowInterface* browser);

#endif  // CHROME_BROWSER_UI_VIEWS_PARALLAX_NOTES_PARALLAX_NOTES_UI_H_
