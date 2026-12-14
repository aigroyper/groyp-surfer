// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/**
 * @fileoverview
 * 'settings-parallax-shields-page' is Settings > Shields, Parallax's version
 * of brave://settings/shields: the default Shields for every site, social
 * media blocking, link cleaning, filter lists and custom filters. The Shields
 * button in the toolbar changes them for one site; those sites are listed at
 * the bottom.
 */
import 'chrome://resources/cr_elements/cr_button/cr_button.js';
import 'chrome://resources/cr_elements/cr_input/cr_input.js';
import 'chrome://resources/cr_elements/cr_toggle/cr_toggle.js';
import '../controls/settings_toggle_button.js';
import '../settings_page/settings_section.js';

import {PrefService} from '/shared/settings/prefs2/pref_service.js';
import {PrefServiceObserverMixinLit} from '/shared/settings/prefs2/pref_service_observer_mixin_lit.js';
import {getCss as getCrSharedStyleCss} from 'chrome://resources/cr_elements/cr_shared_style_lit.css.js';
import {WebUiListenerMixinLit} from 'chrome://resources/cr_elements/web_ui_listener_mixin_lit.js';
import {CrLitElement} from 'chrome://resources/lit/v3_0/lit.rollup.js';

import {getSearchManager} from '../search_settings.js';
import type {SettingsPlugin} from '../settings_main/settings_plugin.js';
import {getCss as getSettingsSharedCss} from '../settings_shared_lit.css.js';

import {getCss} from './parallax_shields_page.css.js';
import {getHtml} from './parallax_shields_page.html.js';
import type {FilterList, FilterState, SiteOverride, TorStatus} from './parallax_shields_proxy.js';
import {getTorStatus, restartTor, TOR_CHANGED_EVENT} from './parallax_shields_proxy.js';
import {addFilterList, APP_BANNERS_LIST, COOKIE_NOTICES_LIST, FILTER_LISTS_CHANGED_EVENT, getCookieMode, getFilterState, getSiteOverrides, removeFilterList, resetSite, setCookieMode, setCustomFilters, setFilterListEnabled, SITES_CHANGED_EVENT, updateFilterLists} from './parallax_shields_proxy.js';

export interface SegmentOption {
  value: number;
  label: string;
}

export const ADS_OPTIONS: SegmentOption[] = [
  {value: 2, label: 'Aggressive'},
  {value: 1, label: 'Standard'},
  {value: 0, label: 'Off'},
];
export const LEVEL_OPTIONS: SegmentOption[] = [
  {value: 2, label: 'Strict'},
  {value: 1, label: 'Standard'},
  {value: 0, label: 'Off'},
];
export const COOKIE_OPTIONS: SegmentOption[] = [
  {value: 2, label: 'All'},
  {value: 1, label: 'Cross-site'},
  {value: 0, label: 'Off'},
];

export const REFERRER_OPTIONS = [
  {value: 1, label: 'Trim to the site for other sites (recommended)'},
  {value: 2, label: "Don't send to other sites"},
  {value: 3, label: 'Minimal: none to other sites, site only within one'},
  {value: 0, label: "Chromium's default"},
];

export const WEBRTC_OPTIONS = [
  {value: 'default', label: 'Default'},
  {value: 'default_public_and_private_interfaces',
   label: 'Default public and private interfaces'},
  {value: 'default_public_interface_only',
   label: 'Default public interface only'},
  {value: 'disable_non_proxied_udp', label: 'Disable non-proxied UDP'},
];

export const BRIDGE_OPTIONS = [
  {value: 'none', label: 'No bridges'},
  {value: 'obfs4', label: 'obfs4 (built in)'},
  {value: 'snowflake', label: 'Snowflake (built in)'},
  {value: 'meek', label: 'meek (built in)'},
  {value: 'custom', label: 'Bridges I enter'},
];

// Chromium's ClearBrowsingDataOnExitList data types, as Brave's "On exit".
export const CLEAR_ON_EXIT = 'browser.clear_data.clear_on_exit';
export const CLEAR_ON_EXIT_TYPES = [
  {value: 'browsing_history', label: 'Browsing history'},
  {value: 'download_history', label: 'Download history'},
  {value: 'cookies_and_other_site_data',
   label: 'Cookies and other site data'},
  {value: 'cached_images_and_files', label: 'Cached images and files'},
  {value: 'password_signin', label: 'Passwords and passkeys'},
  {value: 'autofill', label: 'Autofill form data'},
  {value: 'site_settings', label: 'Site and Shields settings'},
];

const HTTPS_ONLY = 'https_only_mode_enabled';
const HTTPS_FIRST = 'https_first_balanced_mode_enabled';
const WATCHED_PREFS = [
  'parallax.shields.ads', 'parallax.shields.fingerprinting',
  'parallax.privacy.referrers', 'webrtc.ip_handling_policy', HTTPS_ONLY,
  HTTPS_FIRST, 'parallax.tor.bridges', 'parallax.tor.custom_bridges',
  'parallax.tor.enabled', CLEAR_ON_EXIT,
];

const SettingsParallaxShieldsPageElementBase =
    WebUiListenerMixinLit(PrefServiceObserverMixinLit(CrLitElement));

export class SettingsParallaxShieldsPageElement extends
    SettingsParallaxShieldsPageElementBase implements SettingsPlugin {
  static get is() {
    return 'settings-parallax-shields-page';
  }

  static override get styles() {
    return [getCrSharedStyleCss(), getSettingsSharedCss(), getCss()];
  }

  override render() {
    return getHtml.bind(this)();
  }

  static override get properties() {
    return {
      prefValues_: {type: Object},
      filterState_: {type: Object},
      cookieMode_: {type: Number},
      sites_: {type: Array},
      newListUrl_: {type: String},
      addListError_: {type: String},
      customFilters_: {type: String},
      customFiltersDirty_: {type: Boolean},
      torStatus_: {type: Object},
      customBridges_: {type: String},
      customBridgesDirty_: {type: Boolean},
    };
  }

  protected accessor prefValues_: Record<string, unknown> = {};
  protected accessor filterState_: FilterState|null = null;
  protected accessor cookieMode_: number = 1;
  protected accessor sites_: SiteOverride[] = [];
  protected accessor newListUrl_: string = '';
  protected accessor addListError_: string = '';
  protected accessor customFilters_: string = '';
  protected accessor customFiltersDirty_: boolean = false;
  protected accessor torStatus_: TorStatus|null = null;
  protected accessor customBridges_: string = '';
  protected accessor customBridgesDirty_: boolean = false;

  override connectedCallback() {
    super.connectedCallback();
    for (const key of WATCHED_PREFS) {
      this.addPrefObserver<unknown>(key, pref => {
        this.prefValues_ = {...this.prefValues_, [key]: pref?.value};
      });
    }
    this.addWebUiListener(
        FILTER_LISTS_CHANGED_EVENT,
        (state: FilterState) => this.onFilterState_(state));
    this.addWebUiListener(
        SITES_CHANGED_EVENT,
        (sites: SiteOverride[]) => this.sites_ = sites);
    getFilterState().then(state => this.onFilterState_(state));
    getCookieMode().then(mode => this.cookieMode_ = mode);
    getSiteOverrides().then(sites => this.sites_ = sites);
    this.addWebUiListener(
        TOR_CHANGED_EVENT, (status: TorStatus) => this.torStatus_ = status);
    getTorStatus().then(status => this.torStatus_ = status);
  }

  // Clear when Parallax quits.

  protected clearOnExit_(): string[] {
    const value = this.prefValues_[CLEAR_ON_EXIT];
    return Array.isArray(value) ? value as string[] : [];
  }

  protected onClearOnExitChange_(e: Event) {
    const toggle = e.currentTarget as HTMLElement & {checked: boolean};
    const type = toggle.dataset['type']!;
    const types = this.clearOnExit_().filter(t => t !== type);
    if (toggle.checked) {
      types.push(type);
    }
    this.setPref_(CLEAR_ON_EXIT, types);
  }

  // Tor windows.

  protected bridgesMode_(): string {
    const value = this.prefValues_['parallax.tor.bridges'];
    return typeof value === 'string' && value ? value : 'none';
  }

  protected onBridgesChange_(e: Event) {
    this.setPref_('parallax.tor.bridges', (e.target as HTMLSelectElement).value);
    restartTor();
  }

  protected customBridgesValue_(): string {
    if (this.customBridgesDirty_) {
      return this.customBridges_;
    }
    const value = this.prefValues_['parallax.tor.custom_bridges'];
    return typeof value === 'string' ? value : '';
  }

  protected onCustomBridgesInput_(e: Event) {
    this.customBridges_ = (e.target as HTMLTextAreaElement).value;
    this.customBridgesDirty_ = true;
  }

  protected onSaveBridgesClick_() {
    this.setPref_('parallax.tor.custom_bridges', this.customBridges_);
    this.customBridgesDirty_ = false;
    restartTor();
  }

  protected torStatusText_(): string {
    const status = this.torStatus_;
    if (!status) {
      return '';
    }
    if (!status.available) {
      return 'Tor isn\u2019t in this copy of Groyp Surfer. Install it again with ' +
          'scripts/install.sh to add it.';
    }
    switch (status.state) {
      case 'stopped':
        return 'Tor starts when you open a Private window with Tor (\u2325\u2318N).';
      case 'starting':
        return `Connecting: ${status.progress}% \u00b7 ${status.status}`;
      case 'ready':
        return 'Connected to Tor.';
      case 'failed':
        return `Couldn\u2019t connect: ${status.status}`;
    }
  }

  private onFilterState_(state: FilterState) {
    this.filterState_ = state;
    if (!this.customFiltersDirty_) {
      this.customFilters_ = state.customFilters;
    }
  }

  protected prefNumber_(key: string, fallback: number): number {
    const value = this.prefValues_[key];
    return typeof value === 'number' ? value : fallback;
  }

  protected setPref_(key: string, value: unknown) {
    PrefService.getInstance().setPrefValue(key, value);
  }

  // Strict: HTTPS only. Standard: HTTPS-First (balanced). Off: neither.
  protected httpsMode_(): number {
    if (this.prefValues_[HTTPS_ONLY] === true) {
      return 2;
    }
    return this.prefValues_[HTTPS_FIRST] === true ? 1 : 0;
  }

  protected onSegmentClick_(e: Event) {
    const button = e.currentTarget as HTMLElement;
    const group = button.dataset['group']!;
    const value = Number(button.dataset['value']);
    switch (group) {
      case 'ads':
        this.setPref_('parallax.shields.ads', value);
        break;
      case 'fingerprinting':
        this.setPref_('parallax.shields.fingerprinting', value);
        break;
      case 'https':
        this.setPref_(HTTPS_ONLY, value === 2);
        this.setPref_(HTTPS_FIRST, value >= 1);
        break;
      case 'cookies':
        this.cookieMode_ = value;
        setCookieMode(value);
        break;
    }
  }

  protected onReferrersChange_(e: Event) {
    this.setPref_(
        'parallax.privacy.referrers',
        Number((e.target as HTMLSelectElement).value));
  }

  protected onWebRtcChange_(e: Event) {
    this.setPref_(
        'webrtc.ip_handling_policy', (e.target as HTMLSelectElement).value);
  }

  protected webRtcPolicy_(): string {
    const value = this.prefValues_['webrtc.ip_handling_policy'];
    return typeof value === 'string' && value ? value : 'default';
  }

  // Filter lists.

  protected listById_(id: string): FilterList|undefined {
    return this.filterState_?.lists.find(list => list.id === id);
  }

  protected otherLists_(): FilterList[] {
    return (this.filterState_?.lists || [])
        .filter(
            list => list.id !== COOKIE_NOTICES_LIST &&
                list.id !== APP_BANNERS_LIST);
  }

  protected isListEnabled_(id: string): boolean {
    return this.listById_(id)?.enabled ?? false;
  }

  protected hasList_(id: string): boolean {
    return !!this.listById_(id);
  }

  protected onListChange_(e: Event) {
    const toggle = e.currentTarget as HTMLElement & {checked: boolean};
    setFilterListEnabled(toggle.dataset['id']!, toggle.checked);
  }

  protected onRemoveListClick_(e: Event) {
    removeFilterList((e.currentTarget as HTMLElement).dataset['id']!);
  }

  protected onUpdateListsClick_() {
    updateFilterLists();
  }

  protected onNewListInput_(e: Event) {
    this.newListUrl_ = (e.target as HTMLInputElement).value;
    this.addListError_ = '';
  }

  protected async onAddListClick_() {
    const url = this.newListUrl_.trim();
    if (!url) {
      return;
    }
    const added = await addFilterList(url);
    if (added) {
      this.newListUrl_ = '';
    } else {
      this.addListError_ =
          'Enter an http or https address that isn’t on the list yet.';
    }
  }

  protected listStatus_(list: FilterList): string {
    if (list.downloading) {
      return 'Downloading…';
    }
    if (list.error) {
      return list.error;
    }
    if (!list.updated) {
      return list.enabled ? 'Not downloaded yet' : '';
    }
    const rules = list.rules ? `${list.rules.toLocaleString()} rules · ` :
                               '';
    return `${rules}updated ${this.ago_(list.updated)}`;
  }

  private ago_(time: number): string {
    const minutes = Math.max(0, Math.round((Date.now() - time) / 60000));
    if (minutes < 1) {
      return 'just now';
    }
    if (minutes < 60) {
      return `${minutes} min ago`;
    }
    const hours = Math.round(minutes / 60);
    if (hours < 48) {
      return `${hours} h ago`;
    }
    return `${Math.round(hours / 24)} days ago`;
  }

  protected ruleSummary_(): string {
    if (!this.filterState_) {
      return '';
    }
    const {networkRules, cosmeticRules} = this.filterState_;
    return `${networkRules.toLocaleString()} blocking rules and ` +
        `${cosmeticRules.toLocaleString()} element hiding rules in use`;
  }

  // Custom filters.

  protected onCustomFiltersInput_(e: Event) {
    this.customFilters_ = (e.target as HTMLTextAreaElement).value;
    this.customFiltersDirty_ = true;
  }

  protected onSaveCustomFiltersClick_() {
    setCustomFilters(this.customFilters_);
    this.customFiltersDirty_ = false;
  }

  // Sites.

  protected siteSummary_(site: SiteOverride): string {
    const parts: string[] = [];
    const s = site.settings;
    if (s.shields === false) {
      parts.push('Shields down');
    }
    if (s.ads !== undefined) {
      parts.push(`Trackers & ads: ${
          ADS_OPTIONS.find(o => o.value === s.ads)?.label ?? ''}`);
    }
    if (s.fp !== undefined) {
      parts.push(`Fingerprinting: ${
          LEVEL_OPTIONS.find(o => o.value === s.fp)?.label ?? ''}`);
    }
    if (s.forget !== undefined) {
      parts.push(s.forget ? 'Forget when closed' : 'Remembered');
    }
    return parts.join(' · ');
  }

  protected onResetSiteClick_(e: Event) {
    resetSite((e.currentTarget as HTMLElement).dataset['site']!);
  }

  // SettingsPlugin implementation
  async searchContents(query: string) {
    const searchRequest = await getSearchManager().search(query, this);
    return searchRequest.getSearchResult();
  }
}

declare global {
  interface HTMLElementTagNameMap {
    'settings-parallax-shields-page': SettingsParallaxShieldsPageElement;
  }
}

customElements.define(
    SettingsParallaxShieldsPageElement.is, SettingsParallaxShieldsPageElement);
