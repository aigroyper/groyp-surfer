// Copyright 2026 Parallax. Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

#ifndef CHROME_BROWSER_UI_COLOR_PARALLAX_COLOR_MIXER_H_
#define CHROME_BROWSER_UI_COLOR_PARALLAX_COLOR_MIXER_H_

#include <string_view>

#include "base/values.h"
#include "ui/color/color_provider_key.h"

namespace ui {
class ColorProvider;
}

// Parallax's look: Comet's colors with a lavender accent.
// Added last so every Chrome color that refers to a system token picks it up.
// The two setters below are the fallback palette, for keys with no profile
// palette (the startup profile picker, web app windows): the last one a
// profile applied.
// Picks the built-in Parallax theme by id ("parallax", "monolith", ...).
// Unknown ids fall back to "parallax". Returns true if the theme changed.
bool SetParallaxThemeId(std::string_view id);

// Per-color edits on top of the theme ("dark.accent" -> "#RRGGBB[AA]").
// Returns true if they changed.
bool SetParallaxPaletteOverrides(const base::DictValue& overrides);

// The palette for one profile: a built-in theme plus its per-color edits.
// ThemeService puts it on ColorProviderKey::app_controller so each profile's
// windows and pages get their own colors. Equal palettes return the same
// pointer; it lives for the rest of the process.
ui::ColorProviderKey::InitializerSupplier* GetParallaxPaletteSupplier(
    std::string_view theme_id,
    const base::DictValue& overrides);

void AddParallaxColorMixer(ui::ColorProvider* provider,
                           const ui::ColorProviderKey& key);

#endif  // CHROME_BROWSER_UI_COLOR_PARALLAX_COLOR_MIXER_H_
