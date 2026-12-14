// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/**
 * @fileoverview
 * 'settings-parallax-general-page' is Parallax's Settings > General: Chromium's
 * Search, On startup, Default browser and Downloads sections, stacked as
 * cards, plus the New Tab page card. Mirrors Parallax WebKit's
 * GeneralSettings.
 */
import '../controls/settings_toggle_button.js';
import '../default_browser_page/default_browser_page.js';
import '../on_startup_page/on_startup_page.js';
import '../search_page/search_page_index.js';
import '../settings_page/settings_section.js';

import {getCss as getCrSharedStyleCss} from 'chrome://resources/cr_elements/cr_shared_style_lit.css.js';
import {CrLitElement} from 'chrome://resources/lit/v3_0/lit.rollup.js';

import {ensureLazyLoaded} from '../ensure_lazy_loaded.js';
import {RouteObserverMixinLit} from '../router.js';
import type {Route} from '../router.js';
import {combineSearchResults, getSearchManager} from '../search_settings.js';
import type {SearchResult} from '../search_settings.js';
import type {SettingsPlugin} from '../settings_main/settings_plugin.js';
import {getCss as getSettingsSharedCss} from '../settings_shared_lit.css.js';

import {getCss} from './general_page.css.js';
import {getHtml} from './general_page.html.js';

const SettingsParallaxGeneralPageElementBase =
    RouteObserverMixinLit(CrLitElement);

export class SettingsParallaxGeneralPageElement extends
    SettingsParallaxGeneralPageElementBase implements SettingsPlugin {
  static get is() {
    return 'settings-parallax-general-page';
  }

  static override get styles() {
    return [getCrSharedStyleCss(), getSettingsSharedCss(), getCss()];
  }

  override render() {
    return getHtml.bind(this)();
  }

  static override get properties() {
    return {
      inSearchMode: {type: Boolean},
      inSubpage_: {type: Boolean},
    };
  }

  accessor inSearchMode: boolean = false;
  protected accessor inSubpage_: boolean = false;

  override connectedCallback() {
    super.connectedCallback();
    // Downloads is in the lazily loaded part of Settings.
    ensureLazyLoaded();
  }

  override currentRouteChanged(newRoute: Route) {
    // A subpage (Manage search engines) replaces the cards around it.
    this.inSubpage_ = newRoute.section === 'general' && newRoute.isSubpage();
  }

  // SettingsPlugin implementation
  async searchContents(query: string): Promise<SearchResult> {
    const plugins = Array.from(this.shadowRoot.querySelectorAll<
                               HTMLElement&Partial<SettingsPlugin>>(
        '.general-plugin'));
    const results = await Promise.all(plugins.map(async plugin => {
      await customElements.whenDefined(plugin.tagName.toLowerCase());
      if (plugin.searchContents) {
        const result = await plugin.searchContents(query);
        plugin.toggleAttribute(
            'hidden-by-search', !result.wasClearSearch && !result.matchCount);
        return result;
      }
      const request = await getSearchManager().search(query, plugin);
      const result = request.getSearchResult();
      plugin.toggleAttribute(
          'hidden-by-search', !result.wasClearSearch && !result.matchCount);
      return result;
    }));
    return combineSearchResults(results);
  }
}

declare global {
  interface HTMLElementTagNameMap {
    'settings-parallax-general-page': SettingsParallaxGeneralPageElement;
  }
}

customElements.define(
    SettingsParallaxGeneralPageElement.is, SettingsParallaxGeneralPageElement);
