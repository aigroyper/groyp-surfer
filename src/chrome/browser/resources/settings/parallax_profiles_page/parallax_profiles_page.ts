// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/**
 * @fileoverview
 * 'settings-parallax-profiles-page' is Settings > Profiles, from Parallax
 * WebKit's parallax://profiles: create, rename, open and delete local
 * profiles. Nothing here signs in anywhere; a profile is a name and its own
 * data on this Mac.
 */
import 'chrome://resources/cr_elements/cr_button/cr_button.js';
import 'chrome://resources/cr_elements/cr_icon/cr_icon.js';
import 'chrome://resources/cr_elements/cr_input/cr_input.js';
import '../controls/settings_toggle_button.js';
import '../parallax_icons.js';
import '../settings_page/settings_section.js';

import type {CrInputElement} from 'chrome://resources/cr_elements/cr_input/cr_input.js';
import {getCss as getCrSharedStyleCss} from 'chrome://resources/cr_elements/cr_shared_style_lit.css.js';
import {WebUiListenerMixinLit} from 'chrome://resources/cr_elements/web_ui_listener_mixin_lit.js';
import {CrLitElement} from 'chrome://resources/lit/v3_0/lit.rollup.js';

import {RouteObserverMixinLit, Router} from '../router.js';
import type {Route} from '../router.js';
import {getSearchManager} from '../search_settings.js';
import type {SettingsPlugin} from '../settings_main/settings_plugin.js';
import {getCss as getSettingsSharedCss} from '../settings_shared_lit.css.js';

import {getCss} from './parallax_profiles_page.css.js';
import {getHtml} from './parallax_profiles_page.html.js';
import {createProfile, deleteProfile, getProfiles, openProfile, PROFILES_CHANGED_EVENT, renameProfile} from './parallax_profiles_proxy.js';
import type {ParallaxProfile} from './parallax_profiles_proxy.js';

const SettingsParallaxProfilesPageElementBase =
    RouteObserverMixinLit(WebUiListenerMixinLit(CrLitElement));

export class SettingsParallaxProfilesPageElement extends
    SettingsParallaxProfilesPageElementBase implements SettingsPlugin {
  static get is() {
    return 'settings-parallax-profiles-page';
  }

  static override get styles() {
    return [getCrSharedStyleCss(), getSettingsSharedCss(), getCss()];
  }

  override render() {
    return getHtml.bind(this)();
  }

  static override get properties() {
    return {
      profiles_: {type: Array},
      editingPath_: {type: String},
      editName_: {type: String},
      confirmDeletePath_: {type: String},
      newName_: {type: String},
    };
  }

  protected accessor profiles_: ParallaxProfile[] = [];
  // The profile whose name is being edited, or ''.
  protected accessor editingPath_: string = '';
  protected accessor editName_: string = '';
  // The profile asking "Delete?", or ''.
  protected accessor confirmDeletePath_: string = '';
  protected accessor newName_: string = '';

  override connectedCallback() {
    super.connectedCallback();
    this.addWebUiListener(
        PROFILES_CHANGED_EVENT,
        (profiles: ParallaxProfile[]) => this.setProfiles_(profiles));
    getProfiles().then(profiles => this.setProfiles_(profiles));
  }

  override currentRouteChanged(newRoute: Route) {
    // Add Profile… in the menus opens this page with ?new=1.
    if (newRoute.section === 'parallaxProfiles' &&
        Router.getInstance().getQueryParameters().has('new')) {
      this.updateComplete.then(() => {
        this.shadowRoot.querySelector<CrInputElement>('#newName')?.focus();
      });
    }
  }

  private setProfiles_(profiles: ParallaxProfile[]) {
    this.profiles_ = profiles;
    const paths = new Set(profiles.map(p => p.path));
    if (!paths.has(this.editingPath_)) {
      this.editingPath_ = '';
    }
    if (!paths.has(this.confirmDeletePath_)) {
      this.confirmDeletePath_ = '';
    }
  }

  protected canDelete_(): boolean {
    return this.profiles_.length > 1;
  }

  // The name a new profile gets when the field is left empty, like WebKit's
  // nextDefaultName().
  protected nextDefaultName_(): string {
    const names = new Set(this.profiles_.map(p => p.name));
    let n = this.profiles_.length + 1;
    while (names.has(`Profile ${n}`)) {
      n++;
    }
    return `Profile ${n}`;
  }

  protected onEditClick_(e: Event) {
    const profile = this.profileFor_(e);
    if (!profile) {
      return;
    }
    this.confirmDeletePath_ = '';
    this.editingPath_ = profile.path;
    this.editName_ = profile.name;
    this.updateComplete.then(() => {
      this.shadowRoot.querySelector<CrInputElement>('#editName')?.select();
    });
  }

  protected onEditNameValueChanged_(e: CustomEvent<{value: string}>) {
    this.editName_ = e.detail.value;
  }

  protected onEditNameKeydown_(e: KeyboardEvent) {
    if (e.key === 'Enter') {
      this.commitEdit_();
    } else if (e.key === 'Escape') {
      e.stopPropagation();
      this.editingPath_ = '';
    }
  }

  protected onSaveNameClick_() {
    this.commitEdit_();
  }

  protected onCancelEditClick_() {
    this.editingPath_ = '';
  }

  private commitEdit_() {
    const name = this.editName_.trim();
    if (this.editingPath_ && name) {
      renameProfile(this.editingPath_, name);
    }
    this.editingPath_ = '';
  }

  protected onOpenClick_(e: Event) {
    const profile = this.profileFor_(e);
    if (profile) {
      openProfile(profile.path);
    }
  }

  protected onDeleteClick_(e: Event) {
    const profile = this.profileFor_(e);
    if (profile) {
      this.editingPath_ = '';
      this.confirmDeletePath_ = profile.path;
    }
  }

  protected onCancelDeleteClick_() {
    this.confirmDeletePath_ = '';
  }

  protected onConfirmDeleteClick_() {
    if (this.confirmDeletePath_ && this.canDelete_()) {
      deleteProfile(this.confirmDeletePath_);
    }
    this.confirmDeletePath_ = '';
  }

  protected onNewNameValueChanged_(e: CustomEvent<{value: string}>) {
    this.newName_ = e.detail.value;
  }

  protected onNewNameKeydown_(e: KeyboardEvent) {
    if (e.key === 'Enter') {
      this.onCreateClick_();
    }
  }

  protected onCreateClick_() {
    createProfile(this.newName_.trim());
    this.newName_ = '';
  }

  private profileFor_(e: Event): ParallaxProfile|undefined {
    const path = (e.currentTarget as HTMLElement).dataset['path'];
    return this.profiles_.find(p => p.path === path);
  }

  // SettingsPlugin implementation
  async searchContents(query: string) {
    const searchRequest = await getSearchManager().search(query, this);
    return searchRequest.getSearchResult();
  }
}

declare global {
  interface HTMLElementTagNameMap {
    'settings-parallax-profiles-page': SettingsParallaxProfilesPageElement;
  }
}

customElements.define(
    SettingsParallaxProfilesPageElement.is,
    SettingsParallaxProfilesPageElement);
