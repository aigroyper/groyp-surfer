// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import {html} from '//resources/lit/v3_0/lit.rollup.js';

import type {SettingsParallaxProfilesPageElement} from './parallax_profiles_page.js';
import {MAX_NAME_LENGTH} from './parallax_profiles_proxy.js';

export function getHtml(this: SettingsParallaxProfilesPageElement) {
  // clang-format off
  return html`<!--_html_template_start_-->
<settings-section page-title="Profiles" parallax-cards>
  <div class="parallax-intro">
    Each profile keeps its own history, bookmarks, passwords, settings,
    extensions, downloads, cookies and site data on this Mac. Profiles have
    no account or password and don't sync.
  </div>

  <div class="parallax-card-title">Profiles</div>
  <div class="parallax-card" id="profileList">
    ${this.profiles_.map((profile, index) => html`
      <div class="cr-row ${index > 0 ? 'hr' : ''}">
        <div class="avatar" aria-hidden="true">${profile.initial}</div>
        ${this.editingPath_ === profile.path ? html`
          <cr-input id="editName" class="name-input"
              aria-label="Profile name" .value="${this.editName_}"
              maxlength="${MAX_NAME_LENGTH}"
              @value-changed="${this.onEditNameValueChanged_}"
              @keydown="${this.onEditNameKeydown_}">
          </cr-input>
          <div class="row-actions">
            <cr-button @click="${this.onCancelEditClick_}">Cancel</cr-button>
            <cr-button class="action-button"
                @click="${this.onSaveNameClick_}">Save</cr-button>
          </div>
        ` : html`${this.confirmDeletePath_ === profile.path ? html`
          <div class="flex cr-padded-text">
            <div class="profile-name">Delete ${profile.name}?</div>
            <div class="delete-prompt">
              Its windows close, and its history, bookmarks, passwords,
              cookies and site data are erased from this Mac.
            </div>
          </div>
          <div class="row-actions">
            <cr-button @click="${this.onCancelDeleteClick_}">Cancel</cr-button>
            <cr-button class="action-button" id="confirmDelete"
                @click="${this.onConfirmDeleteClick_}">Delete</cr-button>
          </div>
        ` : html`
          <div class="flex cr-padded-text name-cell">
            <span class="profile-name">${profile.name}</span>
            ${profile.isCurrent ? html`
              <span class="this-window">This window</span>` : ''}
          </div>
          <div class="row-actions">
            <cr-button data-path="${profile.path}"
                aria-label="Rename ${profile.name}"
                @click="${this.onEditClick_}">
              <cr-icon icon="lucide:pencil"></cr-icon>Rename
            </cr-button>
            ${!profile.isCurrent ? html`
              <cr-button data-path="${profile.path}"
                  aria-label="Open ${profile.name}"
                  @click="${this.onOpenClick_}">
                <cr-icon icon="lucide:app-window"></cr-icon>Open
              </cr-button>` : ''}
            ${this.canDelete_() ? html`
              <cr-button class="danger" data-path="${profile.path}"
                  aria-label="Delete ${profile.name}"
                  @click="${this.onDeleteClick_}">
                <cr-icon icon="lucide:trash-2"></cr-icon>Delete
              </cr-button>` : ''}
          </div>
        `}`}
      </div>
    `)}
  </div>

  <div class="parallax-card-title">New profile</div>
  <div class="parallax-card">
    <div class="cr-row">
      <cr-input id="newName" class="name-input" aria-label="New profile name"
          placeholder="${this.nextDefaultName_()}" .value="${this.newName_}"
          maxlength="${MAX_NAME_LENGTH}"
          @value-changed="${this.onNewNameValueChanged_}"
          @keydown="${this.onNewNameKeydown_}">
      </cr-input>
      <cr-button class="action-button" id="create"
          @click="${this.onCreateClick_}">
        <cr-icon icon="lucide:plus"></cr-icon>Create
      </cr-button>
    </div>
  </div>
  <div class="parallax-card-footer">The new profile opens in its own window.</div>

  <div class="parallax-card-title">Startup</div>
  <div class="parallax-card">
    <settings-toggle-button id="showChooser"
        pref-key="profile.show_picker_on_startup"
        label="Show the profile chooser on startup"
        sub-label="With more than one profile, Groyp Surfer opens the chooser instead of a window.">
    </settings-toggle-button>
  </div>
</settings-section>
<!--_html_template_end_-->`;
  // clang-format on
}
