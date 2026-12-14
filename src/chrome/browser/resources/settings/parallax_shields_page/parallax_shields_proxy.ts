// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Parallax: Settings > Shields (ParallaxShieldsHandler).

import {sendWithPromise} from 'chrome://resources/js/cr.js';

export interface FilterList {
  id: string;
  title: string;
  description: string;
  url: string;
  enabled: boolean;
  custom: boolean;
  rules: number;
  error: string;
  downloading: boolean;
  // Milliseconds since the epoch; 0 when never downloaded.
  updated: number;
}

export interface FilterState {
  lists: FilterList[];
  customFilters: string;
  networkRules: number;
  cosmeticRules: number;
}

export interface SiteOverride {
  site: string;
  settings: {shields?: boolean, ads?: number, fp?: number, forget?: boolean};
}

// Pushed with a new FilterState when lists download, compile or change.
export const FILTER_LISTS_CHANGED_EVENT = 'parallax-filter-lists-changed';
// Pushed with the new SiteOverride list.
export const SITES_CHANGED_EVENT = 'parallax-shields-sites-changed';

// The ids of the lists the page shows as their own switches.
export const COOKIE_NOTICES_LIST = 'easylist-cookie';
export const APP_BANNERS_LIST = 'adguard-app-banners';

export function getFilterState(): Promise<FilterState> {
  return sendWithPromise('parallaxShieldsGetFilterState');
}

export function setFilterListEnabled(id: string, enabled: boolean) {
  chrome.send('parallaxShieldsSetFilterListEnabled', [id, enabled]);
}

export function addFilterList(url: string): Promise<boolean> {
  return sendWithPromise('parallaxShieldsAddFilterList', url);
}

export function removeFilterList(id: string) {
  chrome.send('parallaxShieldsRemoveFilterList', [id]);
}

export function updateFilterLists() {
  chrome.send('parallaxShieldsUpdateFilterLists');
}

export function setCustomFilters(text: string) {
  chrome.send('parallaxShieldsSetCustomFilters', [text]);
}

// 0 off, 1 cross-site, 2 all.
export function getCookieMode(): Promise<number> {
  return sendWithPromise('parallaxShieldsGetCookieMode');
}

export function setCookieMode(mode: number) {
  chrome.send('parallaxShieldsSetCookieMode', [mode]);
}

export function getSiteOverrides(): Promise<SiteOverride[]> {
  return sendWithPromise('parallaxShieldsGetSiteOverrides');
}

export function resetSite(site: string) {
  chrome.send('parallaxShieldsResetSite', [site]);
}

export interface TorStatus {
  // Whether this copy of Parallax has Tor in it.
  available: boolean;
  state: 'stopped'|'starting'|'ready'|'failed';
  progress: number;
  status: string;
}

export const TOR_CHANGED_EVENT = 'parallax-tor-changed';

export function getTorStatus(): Promise<TorStatus> {
  return sendWithPromise('parallaxTorGetStatus');
}

// Applies new bridge settings to a running Tor.
export function restartTor() {
  chrome.send('parallaxTorRestart');
}
