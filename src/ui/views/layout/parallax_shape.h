// Copyright 2026 Parallax. Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

#ifndef UI_VIEWS_LAYOUT_PARALLAX_SHAPE_H_
#define UI_VIEWS_LAYOUT_PARALLAX_SHAPE_H_

#include <string>

#include "ui/views/views_export.h"

namespace views {

// Parallax corner radii all come from one base radius, like Parallax's theme
// `cornerRadius` (0 = square, default 10, up to 16). Set from the
// "Corner radius" setting in Settings > Appearance.
inline constexpr int kParallaxDefaultCornerRadius = 10;
inline constexpr int kParallaxMaxCornerRadius = 16;

// How far the card holding the toolbar and page sits inside the window edge
// (left, right and bottom), so the window background frames it. As in
// Parallax WebKit (Theme.frameInset), 8 DIP reach the card's 1 DIP border;
// the card's contents start inside that border.
inline constexpr int kParallaxFrameInset = 8;
inline constexpr int kParallaxCardBorder = 1;
inline constexpr int kParallaxCardContentInset =
    kParallaxFrameInset + kParallaxCardBorder;

enum class ParallaxShape {
  kBadge,    // Small badges and dots.
  kControl,  // Fields, chips, buttons, tabs, row highlights.
  kCard,     // Cards, menus, bubbles, the toolbar.
  kPanel,    // Popups, dialogs, sheets, side panels.
  kLarge,    // The window frame.
};

VIEWS_EXPORT int GetParallaxCornerRadius();
// Returns true if the value changed.
VIEWS_EXPORT bool SetParallaxCornerRadius(int radius);
VIEWS_EXPORT int ParallaxRadius(ParallaxShape shape);

// True unless the base radius is 0 (square).
VIEWS_EXPORT bool UseRoundedCorners();

// Parallax density (Settings > Appearance > Shape > Density): how much taller
// or shorter than standard the toolbar, tabs and address field are, in DIPs.
enum class ParallaxDensity { kCompact, kStandard, kComfortable };
VIEWS_EXPORT ParallaxDensity GetParallaxDensity();
// Returns true if the value changed.
VIEWS_EXPORT bool SetParallaxDensity(ParallaxDensity density);
VIEWS_EXPORT int ParallaxDensityDelta();  // -4, 0 or +4.

// Parallax fonts (Settings > Appearance > Fonts), passed to WebUI pages as
// CSS vars. Empty families mean the system font.
struct VIEWS_EXPORT ParallaxFonts {
  std::string display;
  std::string body;
  std::string mono;
  int scale_percent = 100;  // 85-130.
  bool uppercase_labels = false;

  bool operator==(const ParallaxFonts&) const = default;
};
VIEWS_EXPORT const ParallaxFonts& GetParallaxFonts();
// Returns true if the value changed.
VIEWS_EXPORT bool SetParallaxFonts(const ParallaxFonts& fonts);

}  // namespace views

#endif  // UI_VIEWS_LAYOUT_PARALLAX_SHAPE_H_
