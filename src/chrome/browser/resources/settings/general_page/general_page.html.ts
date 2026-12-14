// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import {html} from '//resources/lit/v3_0/lit.rollup.js';

import type {SettingsParallaxGeneralPageElement} from './general_page.js';

export function getHtml(this: SettingsParallaxGeneralPageElement) {
  // clang-format off
  return html`<!--_html_template_start_-->
<settings-search-page-index class="general-plugin"
    ?in-search-mode="${this.inSearchMode}">
</settings-search-page-index>
<settings-on-startup-page class="general-plugin" ?hidden="${this.inSubpage_}">
</settings-on-startup-page>
<settings-default-browser-page class="general-plugin"
    ?hidden="${this.inSubpage_}">
</settings-default-browser-page>
<settings-downloads-page class="general-plugin" ?hidden="${this.inSubpage_}">
</settings-downloads-page>
<settings-section id="newTabPage" class="general-plugin"
    page-title="New Tab page" ?hidden="${this.inSubpage_}">
  <settings-toggle-button id="showSiteArt" class="first"
      pref-key="parallax.ntp.show_site_art"
      label="Show site images on shortcut cards"
      sub-label="Each card shows its site's own share image or icon. Groyp Surfer asks only that site, without cookies, keeps the image on this Mac and checks again every two weeks. Add, edit, remove and drag shortcuts on the New Tab page itself.">
  </settings-toggle-button>
</settings-section>
<!--_html_template_end_-->`;
  // clang-format on
}
