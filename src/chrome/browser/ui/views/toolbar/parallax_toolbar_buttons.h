// Copyright 2026 Parallax. Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_VIEWS_TOOLBAR_PARALLAX_TOOLBAR_BUTTONS_H_
#define CHROME_BROWSER_UI_VIEWS_TOOLBAR_PARALLAX_TOOLBAR_BUTTONS_H_

#include <string>
#include <string_view>

#include "base/memory/raw_ref.h"
#include "base/memory/weak_ptr.h"
#include "chrome/browser/ui/views/toolbar/toolbar_button.h"
#include "ui/base/metadata/metadata_header_macros.h"

class BrowserWindowInterface;

namespace gfx {
struct VectorIcon;
}

// Parallax's labeled toolbar buttons at the right end of the toolbar, as in
// Parallax WebKit: an icon and a word ("Grok", "Assistant"). While what the
// button opens is showing, the icon turns into an ×.
class ParallaxLabeledToolbarButton : public ToolbarButton {
  METADATA_HEADER(ParallaxLabeledToolbarButton, ToolbarButton)

 public:
  ParallaxLabeledToolbarButton(PressedCallback callback,
                               const gfx::VectorIcon& icon,
                               std::u16string_view text,
                               std::u16string_view tooltip);
  ParallaxLabeledToolbarButton(const ParallaxLabeledToolbarButton&) = delete;
  ParallaxLabeledToolbarButton& operator=(const ParallaxLabeledToolbarButton&) =
      delete;
  ~ParallaxLabeledToolbarButton() override;

  void SetOpen(bool open);
  bool open() const { return open_; }
  base::WeakPtr<ParallaxLabeledToolbarButton> GetWeakPtr() {
    return weak_ptr_factory_.GetWeakPtr();
  }

  // ToolbarButton:
  void UpdateIcon() override;
  void OnThemeChanged() override;

 private:
  const raw_ref<const gfx::VectorIcon> icon_;
  bool open_ = false;
  base::WeakPtrFactory<ParallaxLabeledToolbarButton> weak_ptr_factory_{this};
};

// Grok: opens grok.com.
std::unique_ptr<ParallaxLabeledToolbarButton> CreateParallaxGrokButton(
    BrowserWindowInterface* browser);

// Assistant: the assistant column.
std::unique_ptr<ParallaxLabeledToolbarButton> CreateParallaxAssistantButton(
    BrowserWindowInterface* browser);

#endif  // CHROME_BROWSER_UI_VIEWS_TOOLBAR_PARALLAX_TOOLBAR_BUTTONS_H_
