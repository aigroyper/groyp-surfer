// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Parallax: Settings > Profiles (ParallaxProfilesHandler).

import {sendWithPromise} from 'chrome://resources/js/cr.js';

// Same cap as Parallax WebKit's ProfileStore.maxNameLength.
export const MAX_NAME_LENGTH = 40;

export interface ParallaxProfile {
  // The profile folder; identifies the profile in the other calls.
  path: string;
  name: string;
  // The letter the toolbar avatar shows.
  initial: string;
  // The profile this Settings page belongs to.
  isCurrent: boolean;
}

// Pushed with the new list whenever a profile is added, removed or renamed.
export const PROFILES_CHANGED_EVENT = 'parallax-profiles-changed';

export function getProfiles(): Promise<ParallaxProfile[]> {
  return sendWithPromise('parallaxGetProfiles');
}

// An empty name gets the next "Profile N". The new profile opens in a window.
export function createProfile(name: string) {
  chrome.send('parallaxCreateProfile', [name]);
}

export function renameProfile(path: string, name: string) {
  chrome.send('parallaxRenameProfile', [path, name]);
}

export function openProfile(path: string) {
  chrome.send('parallaxOpenProfile', [path]);
}

// Closes the profile's windows and erases its data. The last profile stays.
export function deleteProfile(path: string) {
  chrome.send('parallaxDeleteProfile', [path]);
}
