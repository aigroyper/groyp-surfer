// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import {html} from '//resources/lit/v3_0/lit.rollup.js';

import type {SettingsParallaxSecurityPageElement} from './parallax_security_page.js';

export function getHtml(this: SettingsParallaxSecurityPageElement) {
  // clang-format off
  return html`<!--_html_template_start_-->
<settings-section page-title="Advanced security measures" parallax-cards>
  <div class="parallax-intro">
    Stricter protections for this profile. Each one can stop parts of some
    sites from working, so they are all off until you turn them on.
  </div>

  <div class="parallax-card-title">Downloads</div>
  <div class="parallax-card">
    <settings-toggle-button id="blockDownloads"
        pref-key="download_restrictions"
        .numericCheckedValue="${3}" .numericUncheckedValues="${[0]}"
        label="Block all downloads"
        sub-label="No file is saved from the web: links, files started by scripts or hidden frames, Save Link As, Save Image As and Save Page As. Printing to PDF still works.">
    </settings-toggle-button>
  </div>

  <div class="parallax-card-title">Pages</div>
  <div class="parallax-card">
    <settings-toggle-button id="blockPopups"
        pref-key="parallax.security.block_popups"
        label="Block pop-ups without a click"
        sub-label="A page opens a new tab or window only when you click, even on sites you allowed pop-ups for.">
    </settings-toggle-button>
    <settings-toggle-button id="blockFrames" class="hr"
        pref-key="parallax.security.block_third_party_frames"
        label="Block frames from other sites"
        sub-label="Embedded content from another site doesn't load: ads, videos, maps, comment boxes, sign-in and payment widgets. Applies on the next load.">
    </settings-toggle-button>
    <settings-toggle-button id="lockdown" class="hr"
        pref-key="parallax.security.lockdown"
        label="Lockdown mode for web pages"
        sub-label="Turns off V8's optimizing compilers on every site, the same as blocking the V8 optimizer in Site settings. Pages are slower. Applies on the next load.">
    </settings-toggle-button>
  </div>

  <div class="parallax-card-title">Connections</div>
  <div class="parallax-card">
    <settings-toggle-button id="httpsOnly"
        pref-key="https_only_mode_enabled"
        label="HTTPS only, no exceptions"
        sub-label="Plain HTTP pages show a warning before they load, even when typed. Same as Always use secure connections on the Security page.">
    </settings-toggle-button>
    <settings-toggle-button id="noJsOnHttp" class="hr"
        pref-key="parallax.security.no_js_on_http"
        label="Turn off JavaScript on HTTP pages"
        sub-label="Pages that load over plain HTTP run without scripts. localhost, 127.0.0.1 and .local addresses are not affected.">
    </settings-toggle-button>
  </div>

  <div class="parallax-card-title">Device and app access</div>
  <div class="parallax-card">
    <settings-toggle-button id="blockDevices"
        pref-key="parallax.security.block_device_access"
        label="Block camera, microphone and location"
        sub-label="Sites are refused without being asked, including sites you allowed before.">
    </settings-toggle-button>
    <settings-toggle-button id="blockExternalApps" class="hr"
        pref-key="parallax.security.block_external_apps"
        label="Block links that open other apps"
        sub-label="Links such as zoommtg:, mailto: or steam: on a page do nothing instead of asking to open an app.">
    </settings-toggle-button>
    <settings-toggle-button id="blockClipboard" class="hr"
        pref-key="parallax.security.block_clipboard_read"
        label="Block pages from reading the clipboard"
        sub-label="Scripts can't read what you copied. Pasting with &#8984;V still works.">
    </settings-toggle-button>
  </div>
  <div class="parallax-card-footer">Camera, microphone, location and clipboard choices you made for single sites are kept, and apply again when these are off.</div>

  ${this.enabledCount_ > 0 ? html`
    <div class="parallax-card-title">Reset</div>
    <div class="parallax-card">
      <div class="cr-row">
        <div class="flex cr-padded-text">
          ${this.enabledCount_} of ${this.measureCount_()} measures on
        </div>
        <cr-button id="turnAllOff" @click="${this.onTurnAllOffClick_}">
          Turn all off
        </cr-button>
      </div>
    </div>
  ` : ''}
</settings-section>
<!--_html_template_end_-->`;
  // clang-format on
}
