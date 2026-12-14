// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_PARALLAX_SHIELDS_SHIELDS_RENDERER_PARAMS_H_
#define CHROME_BROWSER_PARALLAX_SHIELDS_SHIELDS_RENDERER_PARAMS_H_

#include "chrome/common/renderer_configuration.mojom.h"

class Profile;

namespace parallax::shields {

// The Shields settings |profile|'s renderers apply themselves (social
// blocking, fingerprinting noise, De-AMP, cookie banners), for DynamicParams.
chrome::mojom::ParallaxShieldsParamsPtr CreateRendererParams(Profile* profile);

// Prefs that change those params; RendererUpdater watches them.
const char* const* RendererParamPrefs(size_t* count);

}  // namespace parallax::shields

#endif  // CHROME_BROWSER_PARALLAX_SHIELDS_SHIELDS_RENDERER_PARAMS_H_
