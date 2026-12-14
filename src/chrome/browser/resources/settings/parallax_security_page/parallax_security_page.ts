// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/**
 * @fileoverview
 * 'settings-parallax-security-page' is Settings > Advanced security measures,
 * from Parallax WebKit: opt-in switches that make some sites stop working in
 * exchange for less exposure. Everything is off until turned on. Per profile.
 */
import 'chrome://resources/cr_elements/cr_button/cr_button.js';
import '../controls/settings_toggle_button.js';
import '../settings_page/settings_section.js';

import {PrefService} from '/shared/settings/prefs2/pref_service.js';
import {PrefServiceObserverMixinLit} from '/shared/settings/prefs2/pref_service_observer_mixin_lit.js';
import {getCss as getCrSharedStyleCss} from 'chrome://resources/cr_elements/cr_shared_style_lit.css.js';
import {CrLitElement} from 'chrome://resources/lit/v3_0/lit.rollup.js';

import {getSearchManager} from '../search_settings.js';
import type {SettingsPlugin} from '../settings_main/settings_plugin.js';
import {getCss as getSettingsSharedCss} from '../settings_shared_lit.css.js';

import {getCss} from './parallax_security_page.css.js';
import {getHtml} from './parallax_security_page.html.js';

/** Each measure's pref and the value that means "on". */
export const SECURITY_MEASURES: Array<{key: string, on: boolean|number}> = [
  {key: 'download_restrictions', on: 3},
  {key: 'parallax.security.block_popups', on: true},
  {key: 'parallax.security.block_third_party_frames', on: true},
  {key: 'parallax.security.lockdown', on: true},
  {key: 'https_only_mode_enabled', on: true},
  {key: 'parallax.security.no_js_on_http', on: true},
  {key: 'parallax.security.block_device_access', on: true},
  {key: 'parallax.security.block_external_apps', on: true},
  {key: 'parallax.security.block_clipboard_read', on: true},
];

const SettingsParallaxSecurityPageElementBase =
    PrefServiceObserverMixinLit(CrLitElement);

export class SettingsParallaxSecurityPageElement extends
    SettingsParallaxSecurityPageElementBase implements SettingsPlugin {
  static get is() {
    return 'settings-parallax-security-page';
  }

  static override get styles() {
    return [getCrSharedStyleCss(), getSettingsSharedCss(), getCss()];
  }

  override render() {
    return getHtml.bind(this)();
  }

  static override get properties() {
    return {
      enabledCount_: {type: Number},
    };
  }

  protected accessor enabledCount_: number = 0;
  private values_: Map<string, unknown> = new Map();

  override connectedCallback() {
    super.connectedCallback();
    for (const measure of SECURITY_MEASURES) {
      this.addPrefObserver<unknown>(measure.key, pref => {
        this.values_.set(measure.key, pref?.value);
        this.enabledCount_ =
            SECURITY_MEASURES.filter(m => this.values_.get(m.key) === m.on)
                .length;
      });
    }
  }

  protected measureCount_(): number {
    return SECURITY_MEASURES.length;
  }

  protected onTurnAllOffClick_() {
    const prefs = PrefService.getInstance();
    for (const measure of SECURITY_MEASURES) {
      if (this.values_.get(measure.key) === measure.on) {
        prefs.setPrefValue(
            measure.key, typeof measure.on === 'number' ? 0 : false);
      }
    }
  }

  // SettingsPlugin implementation
  async searchContents(query: string) {
    const searchRequest = await getSearchManager().search(query, this);
    return searchRequest.getSearchResult();
  }
}

declare global {
  interface HTMLElementTagNameMap {
    'settings-parallax-security-page': SettingsParallaxSecurityPageElement;
  }
}

customElements.define(
    SettingsParallaxSecurityPageElement.is,
    SettingsParallaxSecurityPageElement);
