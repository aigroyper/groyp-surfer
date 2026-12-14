// Copyright 2026 Parallax. Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

#include "chrome/browser/ui/color/parallax_color_mixer.h"

#include <array>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "base/no_destructor.h"
#include "base/strings/string_number_conversions.h"
#include "base/values.h"
#include "chrome/browser/ui/color/chrome_color_id.h"
#include "ui/color/color_id.h"
#include "ui/color/color_mixer.h"
#include "ui/color/color_provider.h"
#include "ui/color/color_recipe.h"
#include "ui/color/color_transform.h"
#include "ui/gfx/color_palette.h"
#include "ui/gfx/color_utils.h"

namespace {

// One mode of a Parallax theme.
struct ParallaxPalette {
  SkColor window;     // Behind the tabs and around the card.
  SkColor chrome;     // The card: toolbar, infobars, side panels.
  SkColor surface;    // Menus, dialogs, settings cards.
  SkColor raised;     // Raised controls, tonal buttons, selected rows.
  SkColor hover;      // Hovered rows and buttons.
  SkColor field;      // The address field and other text fields.
  SkColor tab;        // The active tab pill.
  SkColor text;
  SkColor text_secondary;
  SkColor text_tertiary;
  SkColor accent;     // Buttons, toggles, focus rings.
  SkColor stroke;     // Hairlines (ink at the theme's stroke alpha).
  SkColor stroke_strong;  // Borders (ink at the theme's strong alpha).
  SkColor danger;
  SkColor success;
  SkColor warning;
};

struct ParallaxTheme {
  std::string_view id;
  ParallaxPalette dark;
  ParallaxPalette light;
};

constexpr SkColor Rgb(uint32_t rgb) {
  return SkColorSetRGB((rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF);
}
constexpr SkColor Ink(uint32_t rgb, float alpha) {
  return SkColorSetARGB(static_cast<U8CPU>(alpha * 255 + 0.5f),
                        (rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF);
}

struct PaletteSpec {
  uint32_t window, chrome, surface, raised, hover, field, tab;
  uint32_t text, secondary, tertiary, accent, ink;
  float stroke_alpha, strong_alpha;
  // Status colors; 0 keeps the standard ones for the mode.
  uint32_t danger = 0, success = 0, warning = 0;
};

ParallaxPalette P(const PaletteSpec& s) {
  const bool dark = color_utils::IsDark(Rgb(s.window));
  return {Rgb(s.window),
          Rgb(s.chrome),
          Rgb(s.surface),
          Rgb(s.raised),
          Rgb(s.hover),
          Rgb(s.field),
          Rgb(s.tab),
          Rgb(s.text),
          Rgb(s.secondary),
          Rgb(s.tertiary),
          Rgb(s.accent),
          Ink(s.ink, s.stroke_alpha),
          Ink(s.ink, s.strong_alpha),
          Rgb(s.danger ? s.danger : (dark ? 0xFF6568 : 0xD62C30)),
          Rgb(s.success ? s.success : (dark ? 0x5EE6A8 : 0x12915A)),
          Rgb(s.warning ? s.warning : (dark ? 0xF99C00 : 0xB86E00))};
}

// The built-in themes. "parallax" is Parallax WebKit's preset
// (ThemePresets.parallax), graphite with a lavender accent; the active tab is
// WebKit's surfaceRaised and the address field its surfaceHover. Keep in step
// with parallax_palettes.ts and the tiles in appearance_page.ts.
const auto& Themes() {
  static const auto themes = std::to_array<ParallaxTheme>({
    {"parallax",
     P({.window = 0x161616, .chrome = 0x202020, .surface = 0x202020,
        .raised = 0x2C2C2C, .hover = 0x282828, .field = 0x282828,
        .tab = 0x2C2C2C, .text = 0xECECEA, .secondary = 0xA6A6A3,
        .tertiary = 0x8C8C89, .accent = 0xB5A5FF, .ink = 0xFFFFFF,
        .stroke_alpha = 0.08f, .strong_alpha = 0.16f}),
     P({.window = 0xE9E9E6, .chrome = 0xFBFBFA, .surface = 0xFBFBFA,
        .raised = 0xEDEDEA, .hover = 0xF2F2EF, .field = 0xF2F2EF,
        .tab = 0xEDEDEA, .text = 0x1A1A19, .secondary = 0x5B5B58,
        .tertiary = 0x6E6E6A, .accent = 0x5B47C9, .ink = 0x000000,
        .stroke_alpha = 0.08f, .strong_alpha = 0.16f})},
    {"groyper",
     P({.window = 0x0A1F0A, .chrome = 0x122B12, .surface = 0x122B12, .raised = 0x1A3A1A, .hover = 0x163316, .field = 0x163316, .tab = 0x1A3A1A, .text = 0xE8F5E9, .secondary = 0xA5D6A7, .tertiary = 0x7FA882, .accent = 0x22C55E, .ink = 0x2E7D32, .stroke_alpha = 0.55f, .strong_alpha = 1.0f, .warning = 0xFFE749}),
     P({.window = 0xE3EFE3, .chrome = 0xF6FBF6, .surface = 0xF6FBF6, .raised = 0xE6F2E6, .hover = 0xEDF6ED, .field = 0xEDF6ED, .tab = 0xE6F2E6, .text = 0x0A1F0A, .secondary = 0x2E5530, .tertiary = 0x4F7351, .accent = 0x069215, .ink = 0x2E7D32, .stroke_alpha = 0.2f, .strong_alpha = 0.4f})},
    {"america-first",
     P({.window = 0x0A1A3A, .chrome = 0x132A5A, .surface = 0x132A5A, .raised = 0x1B3A7A, .hover = 0x173268, .field = 0x173268, .tab = 0x1B3A7A, .text = 0xFFFFFF, .secondary = 0xC5D4F0, .tertiary = 0x93A6CC, .accent = 0xE11D48, .ink = 0x3B5BA8, .stroke_alpha = 0.6f, .strong_alpha = 1.0f}),
     P({.window = 0xE4E9F4, .chrome = 0xFAFBFE, .surface = 0xFAFBFE, .raised = 0xE9EEF8, .hover = 0xF0F3FA, .field = 0xF0F3FA, .tab = 0xE9EEF8, .text = 0x0A1A3A, .secondary = 0x3B4E78, .tertiary = 0x5A6B90, .accent = 0xBF0A30, .ink = 0x3B5BA8, .stroke_alpha = 0.22f, .strong_alpha = 0.4f})},
    {"classic-america",
     P({.window = 0x14142A, .chrome = 0x1E1D3A, .surface = 0x1E1D3A, .raised = 0x2A2950, .hover = 0x252446, .field = 0x252446, .tab = 0x2A2950, .text = 0xF5F5F5, .secondary = 0xB8BACB, .tertiary = 0x8F92A8, .accent = 0xE0485A, .ink = 0xFFFFFF, .stroke_alpha = 0.08f, .strong_alpha = 0.16f, .warning = 0xC5A572}),
     P({.window = 0xF8F9FA, .chrome = 0xFFFFFF, .surface = 0xFFFFFF, .raised = 0xF1F2F4, .hover = 0xF3F4F6, .field = 0xF3F4F6, .tab = 0xFFFFFF, .text = 0x1A1A1A, .secondary = 0x4B5563, .tertiary = 0x6B7280, .accent = 0x3C3B6E, .ink = 0x1F2937, .stroke_alpha = 0.1f, .strong_alpha = 0.2f, .danger = 0xB22234})},
  });
  return themes;
}

// User edits from Settings > Appearance > Colors, keyed "dark.accent",
// "light.window", ... with "#RRGGBB" or "#RRGGBBAA" values.
base::DictValue& Overrides() {
  static base::NoDestructor<base::DictValue> overrides;
  return *overrides;
}

std::optional<SkColor> ParseHex(const std::string& hex) {
  if (hex.size() != 7 && hex.size() != 9) {
    return std::nullopt;
  }
  if (hex[0] != '#') {
    return std::nullopt;
  }
  uint32_t value = 0;
  if (!base::HexStringToUInt(hex.substr(1), &value)) {
    return std::nullopt;
  }
  if (hex.size() == 7) {
    return SkColorSetRGB((value >> 16) & 0xFF, (value >> 8) & 0xFF,
                         value & 0xFF);
  }
  return SkColorSetARGB(value & 0xFF, (value >> 24) & 0xFF,
                        (value >> 16) & 0xFF, (value >> 8) & 0xFF);
}

ParallaxPalette WithOverrides(ParallaxPalette p,
                              bool dark,
                              const base::DictValue& overrides) {
  const std::string prefix = dark ? "dark." : "light.";
  const auto apply = [&](const char* role, SkColor& color) {
    if (const std::string* hex = overrides.FindString(prefix + role)) {
      if (auto parsed = ParseHex(*hex)) {
        color = *parsed;
      }
    }
  };
  apply("window", p.window);
  apply("chrome", p.chrome);
  apply("surface", p.surface);
  apply("surfaceRaised", p.raised);
  apply("surfaceHover", p.hover);
  apply("field", p.field);
  apply("tab", p.tab);
  apply("stroke", p.stroke);
  apply("strokeStrong", p.stroke_strong);
  apply("text", p.text);
  apply("textSecondary", p.text_secondary);
  apply("textTertiary", p.text_tertiary);
  apply("accent", p.accent);
  apply("danger", p.danger);
  apply("success", p.success);
  apply("warning", p.warning);
  return p;
}

std::string& ActiveThemeId() {
  static base::NoDestructor<std::string> id("parallax");
  return *id;
}

const ParallaxTheme& ThemeById(std::string_view id) {
  for (const ParallaxTheme& theme : Themes()) {
    if (theme.id == id) {
      return theme;
    }
  }
  return Themes()[0];
}

// One profile's colors, carried on ColorProviderKey::app_controller so the
// color provider cache keeps a provider per palette, not one for the whole
// app. The real work happens in AddParallaxColorMixer, at its place in the
// mixer order, so AddColorMixers (called again after the custom theme) adds
// nothing.
class ParallaxPaletteSupplier
    : public ui::ColorProviderKey::InitializerSupplier {
 public:
  ParallaxPaletteSupplier(std::string theme_id, base::DictValue overrides)
      : theme_id_(std::move(theme_id)), overrides_(std::move(overrides)) {}

  void AddColorMixers(ui::ColorProvider* provider,
                      const ui::ColorProviderKey& key) const override {}

  const std::string& theme_id() const { return theme_id_; }
  const base::DictValue& overrides() const { return overrides_; }

 private:
  const std::string theme_id_;
  const base::DictValue overrides_;
};

// Every palette handed out so far, by content. Never freed: cached keys keep
// raw pointers to them, and equal palettes in two profiles share one
// supplier (and so one cached provider).
std::vector<std::unique_ptr<ParallaxPaletteSupplier>>& Suppliers() {
  static base::NoDestructor<
      std::vector<std::unique_ptr<ParallaxPaletteSupplier>>>
      suppliers;
  return *suppliers;
}

const ParallaxPaletteSupplier* AsParallaxSupplier(
    const ui::ColorProviderKey::InitializerSupplier* supplier) {
  if (!supplier) {
    return nullptr;
  }
  for (const auto& known : Suppliers()) {
    if (known.get() == supplier) {
      return known.get();
    }
  }
  return nullptr;
}

// Text that reads on top of `accent`: the darker of the two modes' windows
// for light accents, white for dark ones.
SkColor OnAccent(SkColor accent) {
  return color_utils::IsDark(accent) ? SK_ColorWHITE
                                     : SkColorSetRGB(0x16, 0x16, 0x16);
}

}  // namespace

bool SetParallaxPaletteOverrides(const base::DictValue& overrides) {
  if (overrides == Overrides()) {
    return false;
  }
  Overrides() = overrides.Clone();
  return true;
}

bool SetParallaxThemeId(std::string_view id) {
  bool known = false;
  for (const ParallaxTheme& theme : Themes()) {
    known |= theme.id == id;
  }
  const std::string new_id = known ? std::string(id) : "parallax";
  if (new_id == ActiveThemeId()) {
    return false;
  }
  ActiveThemeId() = new_id;
  return true;
}

ui::ColorProviderKey::InitializerSupplier* GetParallaxPaletteSupplier(
    std::string_view theme_id,
    const base::DictValue& overrides) {
  const std::string id(ThemeById(theme_id).id);
  for (const auto& known : Suppliers()) {
    if (known->theme_id() == id && known->overrides() == overrides) {
      return known.get();
    }
  }
  Suppliers().push_back(
      std::make_unique<ParallaxPaletteSupplier>(id, overrides.Clone()));
  return Suppliers().back().get();
}

void AddParallaxColorMixer(ui::ColorProvider* provider,
                           const ui::ColorProviderKey& key) {
  // An installed (extension) theme wins. Chrome's own color picker
  // (user_color) does not: Parallax's themes replace it.
  if (key.custom_theme) {
    return;
  }
  const bool dark = key.color_mode == ui::ColorProviderKey::ColorMode::kDark;
  // The window's profile palette; surfaces with no profile (the profile
  // picker, web app windows) use the last one a profile applied.
  const ParallaxPaletteSupplier* own =
      AsParallaxSupplier(key.app_controller.get());
  const ParallaxTheme& theme =
      ThemeById(own ? std::string_view(own->theme_id())
                    : std::string_view(ActiveThemeId()));
  const ParallaxPalette p =
      WithOverrides(dark ? theme.dark : theme.light, dark,
                    own ? own->overrides() : Overrides());

  ui::ColorMixer& mixer = provider->AddMixer();

  for (ui::ColorId id :
       {ui::kColorSysBase, ui::kColorSysBaseContainer,
        ui::kColorSysBaseContainerElevated, ui::kColorSysHeaderContainer,
        ui::kColorSysHeaderContainerInactive}) {
    mixer[id] = {p.chrome};
  }
  for (ui::ColorId id :
       {ui::kColorSysSurface, ui::kColorSysSurface1, ui::kColorSysSurface2,
        ui::kColorSysSurface3, ui::kColorSysSurface4, ui::kColorSysSurface5,
        ui::kColorSysSurfaceContainerLowest, ui::kColorSysSurfaceContainerLow,
        ui::kColorSysSurfaceContainer, ui::kColorSysSurfaceSection}) {
    mixer[id] = {p.surface};
  }
  mixer[ui::kColorSysHeader] = {p.window};
  mixer[ui::kColorSysHeaderInactive] = {p.window};

  // Comet: the address bar is a filled rounded field on the toolbar.
  mixer[ui::kColorSysOmniboxContainer] = {p.field};
  mixer[kColorLocationBarBackground] = {p.field};
  mixer[kColorLocationBarBackgroundHovered] = {p.field};

  // Comet tabs: a lighter pill for the active tab on the window color;
  // inactive tabs have no fill until hovered.
  for (ui::ColorId id : {kColorTabBackgroundActiveFrameActive,
                         kColorTabBackgroundActiveFrameInactive}) {
    mixer[id] = {p.tab};
  }
  for (ui::ColorId id : {kColorTabBackgroundInactiveFrameActive,
                         kColorTabBackgroundInactiveFrameInactive}) {
    mixer[id] = {p.window};
  }
  // Parallax WebKit: a hovered tab (and tab strip button) is surfaceHover.
  for (ui::ColorId id : {kColorTabBackgroundInactiveHoverFrameActive,
                         kColorTabBackgroundInactiveHoverFrameInactive}) {
    mixer[id] = {p.hover};
  }
  // The active pill's 1px outline and the strip buttons' clear rest state.
  mixer[kColorTabStrokeFrameActive] = {p.stroke};
  mixer[kColorTabStrokeFrameInactive] = {p.stroke};
  for (ui::ColorId id : {kColorNewTabButtonBackgroundFrameActive,
                         kColorNewTabButtonBackgroundFrameInactive}) {
    mixer[id] = {SK_ColorTRANSPARENT};
  }
  for (ui::ColorId id : {kColorTabBackgroundSelectedFrameActive,
                         kColorTabBackgroundSelectedFrameInactive,
                         kColorTabBackgroundSelectedHoverFrameActive,
                         kColorTabBackgroundSelectedHoverFrameInactive}) {
    mixer[id] = {color_utils::AlphaBlend(p.tab, p.window, 0.75f)};
  }
  mixer[kColorTabForegroundActiveFrameActive] = {p.text};
  mixer[kColorTabForegroundActiveFrameInactive] = {p.text};
  mixer[kColorTabForegroundInactiveFrameActive] = {p.text_secondary};
  mixer[kColorTabForegroundInactiveFrameInactive] = {p.text_tertiary};

  // Hairlines: under the toolbar, around the card, between buttons.
  // Same weight as the card border, so the line under the toolbar doesn't
  // read as a double border.
  mixer[kColorToolbarContentAreaSeparator] = {p.stroke};
  // The card border, as Parallax WebKit's frame stroke.
  mixer[kColorToolbarTopSeparatorFrameActive] = {p.stroke};
  mixer[kColorToolbarTopSeparatorFrameInactive] = {p.stroke};
  mixer[kColorToolbarSeparator] = {p.stroke_strong};
  mixer[kColorInfoBarContentAreaSeparator] = {p.stroke_strong};
  mixer[ui::kColorSysSurfaceContainerHigh] = {p.hover};
  mixer[ui::kColorSysBaseContainerOnSurface] = {p.hover};
  mixer[ui::kColorSysSurfaceContainerHighest] = {p.raised};
  mixer[ui::kColorSysNeutralContainer] = {p.raised};

  mixer[ui::kColorSysOnSurface] = {p.text};
  mixer[ui::kColorSysOnSurfaceVariant] = {p.text_secondary};
  mixer[ui::kColorSysOnSurfaceSecondary] = {p.text_secondary};
  mixer[ui::kColorSysOnSurfaceSubtle] = {p.text_tertiary};
  mixer[ui::kColorSysOnSurfacePrimary] = {p.text};
  mixer[ui::kColorSysOnHeaderPrimary] = {p.text};
  mixer[ui::kColorSysOnHeaderPrimaryInactive] = {p.text_secondary};

  mixer[ui::kColorSysPrimary] = {p.accent};
  mixer[ui::kColorSysOnPrimary] = {OnAccent(p.accent)};
  mixer[ui::kColorSysPrimaryContainer] = {p.raised};
  mixer[ui::kColorSysOnPrimaryContainer] = {p.text};
  mixer[ui::kColorSysTonalContainer] = {p.raised};
  mixer[ui::kColorSysOnTonalContainer] = {p.text};
  mixer[ui::kColorSysBaseTonalContainer] = {p.raised};
  mixer[ui::kColorSysOnBaseTonalContainer] = {p.text};
  mixer[ui::kColorSysStateFocusRing] = {p.accent};
  mixer[ui::kColorSysGradientPrimary] = {p.accent};
  mixer[ui::kColorSysInversePrimary] = {OnAccent(p.accent)};

  // WebUI pages (Settings, History, ...): surface cards,
  // raised selected sidebar rows with the text color, like Parallax.
  // Comet: built-in pages continue the card's color under the toolbar.
  mixer[kColorWebuiPageBackground] = {p.chrome};
  mixer[kColorSettingsWebuiPageBackground] = {p.chrome};
  mixer[kColorWebuiCardBackground] = {p.surface};
  mixer[kColorNavMenuItem] = {p.text_secondary};
  mixer[kColorNavMenuItemSelected] = {p.text};
  mixer[kColorNavMenuItemBackgroundHover] = {p.hover};
  mixer[kColorNavMenuItemBackgroundSelected] = {p.raised};

  mixer[ui::kColorSysError] = {p.danger};
  mixer[ui::kColorSysOnError] = {OnAccent(p.danger)};

  mixer[ui::kColorSysOutline] = {p.stroke};
  mixer[ui::kColorSysTonalOutline] = {p.stroke};
  mixer[ui::kColorSysNeutralOutline] = {p.stroke_strong};
  mixer[ui::kColorSysDivider] = {p.stroke};
  mixer[ui::kColorSysOnHeaderDivider] = {p.stroke};
  mixer[ui::kColorSysOnHeaderDividerInactive] = {p.stroke};
}
