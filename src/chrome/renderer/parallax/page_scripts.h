// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_RENDERER_PARALLAX_PAGE_SCRIPTS_H_
#define CHROME_RENDERER_PARALLAX_PAGE_SCRIPTS_H_

namespace content {
class RenderFrame;
}

namespace parallax {

// Parallax Shields scripts that run at document start in their own isolated
// world: the cookie banner rejecter (Settings > Shields > Reject cookie
// banners) and De-AMP (leave an AMP page for the publisher's own). Skipped
// on sites whose Shields are down.
void InjectShieldsPageScripts(content::RenderFrame* render_frame);

// Whether Shields are up for the page |render_frame| belongs to.
bool AreShieldsUpForFrame(content::RenderFrame* render_frame);

}  // namespace parallax

#endif  // CHROME_RENDERER_PARALLAX_PAGE_SCRIPTS_H_
