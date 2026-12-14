// Copyright 2026 Parallax. Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.


// Every role of each built-in theme; keep in step with parallax_color_mixer.cc.
export const PARALLAX_PALETTES: Record<string, {dark: Record<string, string>, light: Record<string, string>}> = {
  'parallax': {
    dark: {window: '#161616', chrome: '#202020', surface: '#202020', surfaceRaised: '#2C2C2C', surfaceHover: '#282828', field: '#282828', tab: '#2C2C2C', stroke: '#FFFFFF14', strokeStrong: '#FFFFFF29', text: '#ECECEA', textSecondary: '#A6A6A3', textTertiary: '#8C8C89', accent: '#B5A5FF', danger: '#FF6568', success: '#5EE6A8', warning: '#F99C00'},
    light: {window: '#E9E9E6', chrome: '#FBFBFA', surface: '#FBFBFA', surfaceRaised: '#EDEDEA', surfaceHover: '#F2F2EF', field: '#F2F2EF', tab: '#EDEDEA', stroke: '#00000014', strokeStrong: '#00000029', text: '#1A1A19', textSecondary: '#5B5B58', textTertiary: '#6E6E6A', accent: '#5B47C9', danger: '#D62C30', success: '#12915A', warning: '#B86E00'},
  },
  'groyper': {
    dark: {window: '#0A1F0A', chrome: '#122B12', surface: '#122B12', surfaceRaised: '#1A3A1A', surfaceHover: '#163316', field: '#163316', tab: '#1A3A1A', stroke: '#2E7D328C', strokeStrong: '#2E7D32FF', text: '#E8F5E9', textSecondary: '#A5D6A7', textTertiary: '#7FA882', accent: '#22C55E', danger: '#FF6568', success: '#5EE6A8', warning: '#FFE749'},
    light: {window: '#E3EFE3', chrome: '#F6FBF6', surface: '#F6FBF6', surfaceRaised: '#E6F2E6', surfaceHover: '#EDF6ED', field: '#EDF6ED', tab: '#E6F2E6', stroke: '#2E7D3233', strokeStrong: '#2E7D3266', text: '#0A1F0A', textSecondary: '#2E5530', textTertiary: '#4F7351', accent: '#069215', danger: '#D62C30', success: '#12915A', warning: '#B86E00'},
  },
  'america-first': {
    dark: {window: '#0A1A3A', chrome: '#132A5A', surface: '#132A5A', surfaceRaised: '#1B3A7A', surfaceHover: '#173268', field: '#173268', tab: '#1B3A7A', stroke: '#3B5BA899', strokeStrong: '#3B5BA8FF', text: '#FFFFFF', textSecondary: '#C5D4F0', textTertiary: '#93A6CC', accent: '#E11D48', danger: '#FF6568', success: '#5EE6A8', warning: '#F99C00'},
    light: {window: '#E4E9F4', chrome: '#FAFBFE', surface: '#FAFBFE', surfaceRaised: '#E9EEF8', surfaceHover: '#F0F3FA', field: '#F0F3FA', tab: '#E9EEF8', stroke: '#3B5BA838', strokeStrong: '#3B5BA866', text: '#0A1A3A', textSecondary: '#3B4E78', textTertiary: '#5A6B90', accent: '#BF0A30', danger: '#D62C30', success: '#12915A', warning: '#B86E00'},
  },
  'classic-america': {
    dark: {window: '#14142A', chrome: '#1E1D3A', surface: '#1E1D3A', surfaceRaised: '#2A2950', surfaceHover: '#252446', field: '#252446', tab: '#2A2950', stroke: '#FFFFFF14', strokeStrong: '#FFFFFF29', text: '#F5F5F5', textSecondary: '#B8BACB', textTertiary: '#8F92A8', accent: '#E0485A', danger: '#FF6568', success: '#5EE6A8', warning: '#C5A572'},
    light: {window: '#F8F9FA', chrome: '#FFFFFF', surface: '#FFFFFF', surfaceRaised: '#F1F2F4', surfaceHover: '#F3F4F6', field: '#F3F4F6', tab: '#FFFFFF', stroke: '#1F29371A', strokeStrong: '#1F293733', text: '#1A1A1A', textSecondary: '#4B5563', textTertiary: '#6B7280', accent: '#3C3B6E', danger: '#B22234', success: '#12915A', warning: '#B86E00'},
  },
};

/** Settings > Appearance > Shape > Quick shape, as in Parallax. */
export const QUICK_SHAPES: Array<{label: string, radius: number}> = [
  {label: 'Square', radius: 0},
  {label: 'Soft', radius: 6},
  {label: 'Round', radius: 12},
];

export interface ParallaxColorRole {
  id: string;
  label: string;
  essential: boolean;
}

/** The editable colors, labeled and ordered like Parallax's ColorRole. */
export const COLOR_ROLES: ParallaxColorRole[] = [
  {id: 'window', label: 'Window', essential: true},
  {id: 'chrome', label: 'Toolbar', essential: false},
  {id: 'surface', label: 'Surface', essential: true},
  {id: 'surfaceRaised', label: 'Raised surface', essential: false},
  {id: 'surfaceHover', label: 'Hover', essential: false},
  {id: 'field', label: 'Address field', essential: false},
  {id: 'tab', label: 'Active tab', essential: false},
  {id: 'stroke', label: 'Hairline', essential: false},
  {id: 'strokeStrong', label: 'Border', essential: false},
  {id: 'text', label: 'Text', essential: true},
  {id: 'textSecondary', label: 'Secondary text', essential: false},
  {id: 'textTertiary', label: 'Muted text', essential: false},
  {id: 'accent', label: 'Accent', essential: true},
  {id: 'danger', label: 'Danger', essential: false},
  {id: 'success', label: 'Success', essential: false},
  {id: 'warning', label: 'Warning', essential: false},
];

/** Settings > Appearance > Shape > Density. */
export const DENSITIES: Array<{id: string, label: string}> = [
  {id: 'compact', label: 'Compact'},
  {id: 'standard', label: 'Standard'},
  {id: 'comfortable', label: 'Roomy'},
];

/** Settings > Appearance > Fonts rows. */
export const FONT_ROLES: Array<{pref: string, label: string}> = [
  {pref: 'parallax.font_display', label: 'Headings'},
  {pref: 'parallax.font_body', label: 'Interface'},
  {pref: 'parallax.font_mono', label: 'Addresses and data'},
];

/** Built-in font choices offered before the installed families. */
export const BUILT_IN_FONTS: Array<{value: string, name: string, css: string}> = [
  {value: '', name: 'System', css: 'system-ui'},
  {value: 'ui-rounded', name: 'System Rounded', css: 'ui-rounded'},
  {value: 'ui-serif', name: 'System Serif', css: 'ui-serif'},
  {value: 'ui-monospace', name: 'System Mono', css: 'ui-monospace'},
];

/** A theme in Parallax WebKit's .parallaxtheme JSON shape. */
export interface ParallaxThemeSpec {
  id: string;
  name: string;
  dark: Record<string, string>;
  light: Record<string, string>;
  cornerRadius?: number;
  density?: string;
  fonts?: {
    display?: string,
    body?: string,
    mono?: string,
    scale?: number,
    uppercaseLabels?: boolean,
  };
  version?: number;
}

/** Parallax WebKit font keys <-> this browser's font family values. */
export function fontKeyToFamily(key: string|undefined): string {
  if (!key || key === 'system') {
    return '';
  }
  const builtIn: Record<string, string> = {
    'system-rounded': 'ui-rounded',
    'system-serif': 'ui-serif',
    'system-mono': 'ui-monospace',
    'bundled:Aldrich-Regular': 'Aldrich',
    'bundled:OpenSans-Regular': 'Open Sans',
    'bundled:GeistMono-Regular': 'Geist Mono',
  };
  if (key in builtIn) {
    return builtIn[key];
  }
  return key.replace(/^(family|bundled):/, '');
}

export function familyToFontKey(family: string): string {
  const keys: Record<string, string> = {
    '': 'system',
    'ui-rounded': 'system-rounded',
    'ui-serif': 'system-serif',
    'ui-monospace': 'system-mono',
  };
  return family in keys ? keys[family] : `family:${family}`;
}
