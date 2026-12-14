// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_VIEWS_TOOLBAR_PARALLAX_SHIELDS_BUTTON_H_
#define CHROME_BROWSER_UI_VIEWS_TOOLBAR_PARALLAX_SHIELDS_BUTTON_H_

#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/scoped_observation.h"
#include "chrome/browser/parallax/shields/profile_shields.h"
#include "chrome/browser/ui/views/toolbar/toolbar_button.h"
#include "components/prefs/pref_change_registrar.h"
#include "ui/base/metadata/metadata_header_macros.h"

class BrowserWindowInterface;

namespace content {
class WebContents;
}

namespace views {
class BubbleDialogDelegate;
class Widget;
}

// Parallax Shields' toolbar button, after the address field as in Brave: the
// shield, with the number of ads and trackers blocked on this page. It opens
// the Shields panel for the site: the master switch and the site's own
// trackers & ads, scripts, fingerprinting, cookies and Forget me settings.
class ParallaxShieldsButton
    : public ToolbarButton,
      public parallax::shields::ShieldsTabHelper::Observer {
  METADATA_HEADER(ParallaxShieldsButton, ToolbarButton)

 public:
  explicit ParallaxShieldsButton(BrowserWindowInterface* browser);
  ParallaxShieldsButton(const ParallaxShieldsButton&) = delete;
  ParallaxShieldsButton& operator=(const ParallaxShieldsButton&) = delete;
  ~ParallaxShieldsButton() override;
  // Defined in the .cc file, where the bubble types are complete.

  // The active tab changed or navigated.
  void SetWebContents(content::WebContents* web_contents);

  // ToolbarButton:
  void UpdateIcon() override;
  void OnThemeChanged() override;

  // ShieldsTabHelper::Observer:
  void OnShieldsCountChanged() override;
  void OnShieldsTabHelperDestroying() override;

 private:
  void OnPressed();
  void Refresh();

  raw_ptr<BrowserWindowInterface> browser_;
  base::WeakPtr<content::WebContents> web_contents_;
  base::ScopedObservation<parallax::shields::ShieldsTabHelper,
                          parallax::shields::ShieldsTabHelper::Observer>
      helper_observation_{this};
  PrefChangeRegistrar registrar_;
  bool shields_up_ = true;
  // The open panel. The delegate outlives its widget.
  std::unique_ptr<views::BubbleDialogDelegate> bubble_delegate_;
  std::unique_ptr<views::Widget> bubble_widget_;
  base::WeakPtrFactory<ParallaxShieldsButton> weak_factory_{this};
};

#endif  // CHROME_BROWSER_UI_VIEWS_TOOLBAR_PARALLAX_SHIELDS_BUTTON_H_
