// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import {html} from '//resources/lit/v3_0/lit.rollup.js';

import type {SettingsParallaxShieldsPageElement} from './parallax_shields_page.js';
import {ADS_OPTIONS, BRIDGE_OPTIONS, CLEAR_ON_EXIT_TYPES, COOKIE_OPTIONS, LEVEL_OPTIONS, REFERRER_OPTIONS, WEBRTC_OPTIONS} from './parallax_shields_page.js';
import {APP_BANNERS_LIST, COOKIE_NOTICES_LIST} from './parallax_shields_proxy.js';

export function getHtml(this: SettingsParallaxShieldsPageElement) {
  // clang-format off
  return html`<!--_html_template_start_-->
<settings-section page-title="Shields" parallax-cards>
  <div class="parallax-intro">
    Shields block ads, trackers and other things that follow you from site to
    site. These are the defaults for every site. The Shields button in the
    toolbar changes them for the site you're on.
  </div>

  <div class="parallax-card-title">Defaults</div>
  <div class="parallax-card">
    <div class="cr-row">
      <div class="flex cr-padded-text">
        <div>Trackers &amp; ads blocking</div>
        <div class="secondary">Standard blocks ads and trackers from other
          sites. Aggressive also blocks a site's own, which can break more
          pages.</div>
      </div>
      <div class="parallax-segments" role="radiogroup" aria-label="Trackers and ads blocking">
        ${ADS_OPTIONS.map(option => html`
          <button class="parallax-segment" role="radio"
              data-group="ads" data-value="${option.value}"
              aria-checked="${option.value === this.prefNumber_('parallax.shields.ads', 1)}"
              ?selected="${option.value === this.prefNumber_('parallax.shields.ads', 1)}"
              @click="${this.onSegmentClick_}">
            ${option.label}
          </button>
        `)}
      </div>
    </div>
    <div class="cr-row hr">
      <div class="flex cr-padded-text">
        <div>Upgrade connections to HTTPS</div>
        <div class="secondary">Standard tries HTTPS first and falls back with
          a warning. Strict never loads plain HTTP without asking.</div>
      </div>
      <div class="parallax-segments" role="radiogroup" aria-label="Upgrade connections to HTTPS">
        ${LEVEL_OPTIONS.map(option => html`
          <button class="parallax-segment" role="radio"
              data-group="https" data-value="${option.value}"
              aria-checked="${option.value === this.httpsMode_()}"
              ?selected="${option.value === this.httpsMode_()}"
              @click="${this.onSegmentClick_}">
            ${option.label}
          </button>
        `)}
      </div>
    </div>
    <div class="cr-row hr">
      <div class="flex cr-padded-text">
        <div>Block fingerprinting</div>
        <div class="secondary">Standard gives each site slightly different
          canvas, audio, graphics and processor details, so sites can't match
          you up. Strict hides them, which breaks some sites.</div>
      </div>
      <div class="parallax-segments" role="radiogroup" aria-label="Block fingerprinting">
        ${LEVEL_OPTIONS.map(option => html`
          <button class="parallax-segment" role="radio"
              data-group="fingerprinting" data-value="${option.value}"
              aria-checked="${option.value === this.prefNumber_('parallax.shields.fingerprinting', 1)}"
              ?selected="${option.value === this.prefNumber_('parallax.shields.fingerprinting', 1)}"
              @click="${this.onSegmentClick_}">
            ${option.label}
          </button>
        `)}
      </div>
    </div>
    <div class="cr-row hr">
      <div class="flex cr-padded-text">
        <div>Block cookies</div>
        <div class="secondary">Cross-site blocks cookies from other sites
          embedded in a page. All also blocks a site's own, which signs you
          out of most sites.</div>
      </div>
      <div class="parallax-segments" role="radiogroup" aria-label="Block cookies">
        ${COOKIE_OPTIONS.map(option => html`
          <button class="parallax-segment" role="radio"
              data-group="cookies" data-value="${option.value}"
              aria-checked="${option.value === this.cookieMode_}"
              ?selected="${option.value === this.cookieMode_}"
              @click="${this.onSegmentClick_}">
            ${option.label}
          </button>
        `)}
      </div>
    </div>
    <settings-toggle-button class="hr" pref-key="parallax.shields.block_scripts"
        label="Block scripts"
        sub-label="Sites run without JavaScript unless you allow them in the Shields panel or Site settings. Many sites stop working.">
    </settings-toggle-button>
    <settings-toggle-button class="hr" pref-key="parallax.shields.forget_me"
        label="Forget me when I close this site"
        sub-label="When the last tab on a site closes, its cookies and storage are deleted, so you're signed out next time.">
    </settings-toggle-button>
    <settings-toggle-button class="hr" pref-key="parallax.shields.show_count"
        label="Show the number of blocked items on the Shields button">
    </settings-toggle-button>
  </div>

  <div class="parallax-card-title">Social media blocking</div>
  <div class="parallax-card">
    <settings-toggle-button pref-key="parallax.shields.social.google"
        label="Allow Google sign-in buttons on other sites"
        sub-label="Off blocks &ldquo;Sign in with Google&rdquo; on sites that aren't Google's."
        inverted>
    </settings-toggle-button>
    <settings-toggle-button class="hr" pref-key="parallax.shields.social.facebook"
        label="Allow Facebook logins and embedded posts" inverted>
    </settings-toggle-button>
    <settings-toggle-button class="hr" pref-key="parallax.shields.social.twitter"
        label="Allow embedded posts from X (Twitter)" inverted>
    </settings-toggle-button>
    <settings-toggle-button class="hr" pref-key="parallax.shields.social.linkedin"
        label="Allow LinkedIn embedded posts" inverted>
    </settings-toggle-button>
  </div>

  <div class="parallax-card-title">Notices and banners</div>
  <div class="parallax-card">
    <div class="cr-row ">
      <div class="flex cr-padded-text">
        <div>Block cookie consent notices</div>
        <div class="secondary">Hides cookie banners using the EasyList Cookie List.</div>
      </div>
      <cr-toggle data-id="${COOKIE_NOTICES_LIST}"
          ?checked="${this.isListEnabled_(COOKIE_NOTICES_LIST)}"
          ?disabled="${!this.hasList_(COOKIE_NOTICES_LIST)}" aria-label="Block cookie consent notices"
          @change="${this.onListChange_}"></cr-toggle>
    </div>
    <settings-toggle-button class="hr"
        pref-key="parallax.privacy.reject_cookie_banners"
        label="Reject cookie banners"
        sub-label="Where a banner still shows, Groyp Surfer presses Reject or Only necessary for you. It never presses Accept.">
    </settings-toggle-button>
    <div class="cr-row hr">
      <div class="flex cr-padded-text">
        <div>Block “Switch to app” notices</div>
        <div class="secondary">Hides “Open in the app” and “Get the app” prompts.</div>
      </div>
      <cr-toggle data-id="${APP_BANNERS_LIST}"
          ?checked="${this.isListEnabled_(APP_BANNERS_LIST)}"
          ?disabled="${!this.hasList_(APP_BANNERS_LIST)}" aria-label="Block “Switch to app” notices"
          @change="${this.onListChange_}"></cr-toggle>
    </div>
  </div>

  <div class="parallax-card-title">Links</div>
  <div class="parallax-card">
    <settings-toggle-button pref-key="parallax.privacy.strip_params"
        label="Remove tracking from links"
        sub-label="Strips click ids like fbclid, gclid and msclkid from addresses you open from other sites.">
    </settings-toggle-button>
    <settings-toggle-button class="hr" pref-key="parallax.privacy.debounce"
        label="Skip tracking redirects"
        sub-label="Links that bounce through a tracker (google.com/url, l.facebook.com, out.reddit.com and others) go straight to where they lead.">
    </settings-toggle-button>
    <settings-toggle-button class="hr" pref-key="parallax.privacy.de_amp"
        label="Open publishers' pages instead of AMP"
        sub-label="AMP pages are served by Google. Groyp Surfer opens the publisher's own page instead.">
    </settings-toggle-button>
    <div class="cr-row hr">
      <div class="flex cr-padded-text">
        <div>Referrers</div>
        <div class="secondary">What a site you go to learns about the page you
          came from. Applies after you relaunch Groyp Surfer.</div>
      </div>
      <select class="md-select" aria-label="Referrers"
          @change="${this.onReferrersChange_}">
        ${REFERRER_OPTIONS.map(option => html`
          <option value="${option.value}"
              ?selected="${option.value ===
                  this.prefNumber_('parallax.privacy.referrers', 1)}">
            ${option.label}
          </option>`)}
      </select>
    </div>
  </div>

  <div class="parallax-card-title">Language and network</div>
  <div class="parallax-card">
    <settings-toggle-button pref-key="parallax.privacy.reduce_language"
        label="Prevent fingerprinting with your language settings"
        sub-label="Sites see only your first language, not the whole list.">
    </settings-toggle-button>
    <div class="cr-row hr">
      <div class="flex cr-padded-text">
        <div>WebRTC IP handling policy</div>
        <div class="secondary">How video calls and other WebRTC connections
          choose which of your IP addresses to use. The stricter options hide
          your local address but can break calls.</div>
      </div>
      <select class="md-select" aria-label="WebRTC IP handling policy"
          @change="${this.onWebRtcChange_}">
        ${WEBRTC_OPTIONS.map(option => html`
          <option value="${option.value}"
              ?selected="${option.value === this.webRtcPolicy_()}">
            ${option.label}
          </option>`)}
      </select>
    </div>
    <settings-toggle-button class="hr"
        pref-key="parallax.security.block_dangerous_sites"
        label="Block dangerous sites"
        sub-label="Warns before phishing and malware sites, using public lists from URLhaus, OpenPhish and PhishTank checked on this Mac. Groyp Surfer doesn't use Google Safe Browsing.">
    </settings-toggle-button>
  </div>

  <div class="parallax-card-title">Clear when Groyp Surfer quits</div>
  <div class="parallax-card">
    ${CLEAR_ON_EXIT_TYPES.map((type, index) => html`
      <div class="cr-row ${index ? 'hr' : ''}">
        <div class="flex cr-padded-text">${type.label}</div>
        <cr-toggle data-type="${type.value}" aria-label="${type.label}"
            ?checked="${this.clearOnExit_().includes(type.value)}"
            @change="${this.onClearOnExitChange_}"></cr-toggle>
      </div>
    `)}
  </div>
  <div class="parallax-card-footer">Everything turned on here is deleted
    from this profile each time you quit Groyp Surfer.</div>

  <div class="parallax-card-title">Private windows with Tor</div>
  <div class="parallax-card">
    <settings-toggle-button pref-key="parallax.tor.enabled"
        label="Private windows with Tor"
        sub-label="File &gt; New Private Window with Tor (&#8997;&#8984;N) opens a private window whose connections all go through the Tor network, which hides your IP address from the sites you visit.">
    </settings-toggle-button>
    <settings-toggle-button class="hr" pref-key="parallax.tor.onion_redirect"
        label="Open .onion versions of sites in Tor windows"
        sub-label="When a site says it has an onion service (its Onion-Location header), a Tor window goes there instead.">
    </settings-toggle-button>
    <div class="cr-row hr">
      <div class="flex cr-padded-text">
        <div>Bridges</div>
        <div class="secondary">Bridges help reach Tor where it's blocked.
          Changing them restarts Tor.</div>
      </div>
      <select class="md-select" aria-label="Bridges"
          @change="${this.onBridgesChange_}">
        ${BRIDGE_OPTIONS.map(option => html`
          <option value="${option.value}"
              ?selected="${option.value === this.bridgesMode_()}">
            ${option.label}
          </option>`)}
      </select>
    </div>
    ${this.bridgesMode_() === 'custom' ? html`
      <div class="cr-row hr custom-filters">
        <textarea spellcheck="false" aria-label="Bridge lines"
            placeholder="obfs4 192.0.2.1:443 FINGERPRINT cert=... iat-mode=0"
            .value="${this.customBridgesValue_()}"
            @input="${this.onCustomBridgesInput_}"></textarea>
      </div>
      <div class="cr-row hr">
        <div class="flex cr-padded-text secondary">
          One bridge per line, from bridges.torproject.org.
        </div>
        <cr-button class="action-button" @click="${this.onSaveBridgesClick_}"
            ?disabled="${!this.customBridgesDirty_}">Save</cr-button>
      </div>
    ` : ''}
  </div>
  <div class="parallax-card-footer">${this.torStatusText_()}</div>

  <div class="parallax-card-title">Filter lists</div>
  <div class="parallax-card">
    <div class="cr-row">
      <div class="flex cr-padded-text">
        <div>${this.ruleSummary_()}</div>
        <div class="secondary">Lists update once a day from their
          publishers.</div>
      </div>
      <cr-button @click="${this.onUpdateListsClick_}">Update now</cr-button>
    </div>
    ${this.otherLists_().map(list => html`
      <div class="cr-row hr">
        <div class="flex cr-padded-text">
          <div>${list.title}</div>
          <div class="secondary">${list.custom ? list.url : list.description}</div>
          <div class="secondary list-status ${list.error ? 'error' : ''}">
            ${this.listStatus_(list)}
          </div>
        </div>
        ${list.custom ? html`
          <cr-button class="remove" data-id="${list.id}"
              @click="${this.onRemoveListClick_}">Remove</cr-button>` : ''}
        <cr-toggle data-id="${list.id}" ?checked="${list.enabled}"
            aria-label="${list.title}" @change="${this.onListChange_}">
        </cr-toggle>
      </div>
    `)}
    <div class="cr-row hr add-list">
      <cr-input class="flex" placeholder="https://example.com/filters.txt"
          aria-label="Filter list address" .value="${this.newListUrl_}"
          error-message="${this.addListError_}"
          ?invalid="${!!this.addListError_}"
          @input="${this.onNewListInput_}"></cr-input>
      <cr-button @click="${this.onAddListClick_}"
          ?disabled="${!this.newListUrl_.trim()}">Add list</cr-button>
    </div>
  </div>

  <div class="parallax-card-title">Custom filters</div>
  <div class="parallax-card">
    <div class="cr-row custom-filters">
      <textarea spellcheck="false" aria-label="Custom filters"
          placeholder="||ads.example.com^&#10;example.com##.sponsored"
          .value="${this.customFilters_}"
          @input="${this.onCustomFiltersInput_}"></textarea>
    </div>
    <div class="cr-row hr">
      <div class="flex cr-padded-text secondary">
        Adblock Plus syntax, one rule per line: blocking rules like
        ||ads.example.com^ and element hiding rules like
        example.com##.sponsored.
      </div>
      <cr-button class="action-button" @click="${this.onSaveCustomFiltersClick_}"
          ?disabled="${!this.customFiltersDirty_}">Save</cr-button>
    </div>
  </div>

  ${this.sites_.length ? html`
    <div class="parallax-card-title">Sites with their own Shields</div>
    <div class="parallax-card">
      ${this.sites_.map((site, index) => html`
        <div class="cr-row ${index ? 'hr' : ''}">
          <div class="flex cr-padded-text">
            <div>${site.site}</div>
            <div class="secondary">${this.siteSummary_(site)}</div>
          </div>
          <cr-button data-site="${site.site}"
              @click="${this.onResetSiteClick_}">Reset</cr-button>
        </div>
      `)}
    </div>
  ` : ''}
</settings-section>
<!--_html_template_end_-->`;
  // clang-format on
}
