# Changelog

Notable changes to Groyp Surfer. Versions follow the Chromium version each
release is built on (for example 157.0.8103.78), plus a build number.

## Unreleased

### Open source release

- Licensed under MIT, with LICENSE, THIRD_PARTY_NOTICES.md, PRIVACY.md,
  SECURITY.md, CONTRIBUTING.md and issue templates.
- chrome://credits lists Lucide (ISC) next to Chromium's third-party notices.
- The app's copyright string keeps Chromium's attribution:
  "The Groyp Surfer Authors and The Chromium Authors".
- The Brave-derived tracking-parameter list is credited (MPL-2.0).
- The Grok toolbar button uses a generic sparkles icon instead of xAI's logo.
- Theme names and descriptions in Settings › Appearance no longer refer to
  other browsers; the default theme is now called "Graphite" (same colors).

### Fixes

- Keychain: the encryption key is stored as "Groyp Surfer Safe Storage".
  A previous "Parallax Safe Storage" item is copied once and left in place.
  Chrome's and Chromium's Keychain items are not read or changed. Cookies
  the current key cannot decrypt are parked and restored on a later start,
  instead of being deleted.
- AI assistant: the agent can no longer open or act on `chrome://` pages
  (settings, extensions and other internal pages are locked down).
- AI assistant: auto mode still asks for approval before actions that need it.
- Removed the remaining Google search fallback; web searches the assistant
  makes on its own go to DuckDuckGo.

### Build and release

- Reworked the build scripts for a fresh clone. See docs/BUILDING.md.
  `scripts/prepare.sh` applies `chromium.patch`, which turns off expensive
  DCHECKs. `chromium.low-memory.patch` is optional and is not for release
  builds.
- `scripts/release.sh` packages an ad-hoc signed DMG. It does not use a
  Developer ID certificate.
