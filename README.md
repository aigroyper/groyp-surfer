# Parallax

A personal, native macOS browser built with Swift, SwiftUI and `WKWebView`. Dark or light
chrome, a unified address/prompt bar, and a local start page with a Grok prompt and
customizable shortcuts (X, YouTube and Amazon by default).

> **This is a personal prototype, not a production-hardened browser.** It relies entirely on
> WebKit for web security and adds no extra protections of its own. It hasn't been security-audited, fuzzed,
> notarized or tested across many sites and macOS versions. Don't treat it as a replacement for Safari.
> See [Unsupported / limitations](#unsupported--limitations).

| Start page | Grok prompt from the address bar |
|---|---|
| ![Start page](docs/screenshots/start-page.png) | ![Grok](docs/screenshots/grok-prompt.png) |
| **Certificate error (no bypass)** | **Unsafe scheme blocked** |
| ![Certificate error](docs/screenshots/certificate-error.png) | ![javascript: blocked](docs/screenshots/unsafe-scheme-blocked.png) |

![YouTube in Parallax](docs/screenshots/youtube.png)

*Screenshots are captured by the app itself (DEBUG automation, see below), so the
window's traffic-light buttons and system sheets don't appear in them.*

---

## Build & run

Requirements: macOS 14+, Xcode 16 or newer (built and tested here with Xcode 27.2 on macOS 27.0.1, Apple silicon).
The project uses Xcode's synchronized folders, so files added under `Parallax/` or
`ParallaxTests/` are picked up automatically.

```sh
# Open in Xcode and press ⌘R
open Parallax.xcodeproj

# …or from the command line
xcodebuild -project Parallax.xcodeproj -scheme Parallax -configuration Release \
  -derivedDataPath build/dd build
open build/dd/Build/Products/Release/Parallax.app

# Tests (64 unit tests: address classification, Grok links, policies, session, tab lifecycle, passwords)
xcodebuild test -project Parallax.xcodeproj -scheme Parallax -derivedDataPath build/dd
```

### Install to /Applications and update from the app

```sh
scripts/install.sh   # build Release, install to /Applications, relaunch, set up the updater
```

After running it once, **Parallax ▸ Update from Source…** rebuilds the app from this checkout,
including uncommitted changes. It then quits, installs the new build and relaunches. The app is sandboxed, so this works through a hook that
`install.sh` puts in `~/Library/Application Scripts/local.personal.parallax/`, which macOS lets sandboxed
apps run via `NSUserUnixTask`. If a build fails, the app shows the compiler errors and keeps running. The full log is in
`build/last-update.log`. The build number in About Parallax is the git commit count, with `.1` added when there are uncommitted changes.

Signing is ad-hoc ("Sign to Run Locally"), so no Apple developer account is needed. To run it on
another Mac, set your own team under *Signing & Capabilities*.

## Keyboard shortcuts

| Action | Keys |
|---|---|
| Focus address bar | ⌘L (also ⌘K "Ask Grok…") |
| New tab / close tab / reopen closed tab | ⌘T / ⌘W / ⇧⌘T |
| Reload / stop | ⌘R / ⌘. |
| Back / forward | ⌘[ / ⌘] (plus two-finger swipe) |
| Next / previous tab | ⇧⌘] / ⇧⌘[, ⌃⇥ / ⌃⇧⇥ |
| Select tab 1–8 / last tab | ⌘1…⌘8 / ⌘9 |
| Find in page / next / previous | ⌘F / ⌘G / ⇧⌘G (Esc closes) |
| Open or collapse the Grok panel | ⌥⌘G |
| Open or collapse the Grok panel | ⌥⌘G |
| Zoom in / out / actual size | ⌘+ / ⌘− / ⌘0 |
| Open link in background / foreground tab | ⌘-click / ⇧⌘-click (or middle-click) |
| Open Apple Passwords for this site / fill login field from clipboard | ⌥⇧⌘P / ⌥⌘P |

⌘W closes a tab, not the window: the default File ▸ Close item is removed. This was verified by dumping the menu bar.

## Architecture

```
Parallax/
  Core/      Pure logic, no UI or WebKit state. Fully unit-tested.
    InputClassifier.swift   address bar text → .navigate(URL) / .prompt / .rejected / .empty
    GrokLink.swift          prompt → https://grok.com/?q=<percent-encoded prompt>
    NavigationPolicy.swift  page-initiated URL → allow / ask-to-open-externally / block
    SessionStore.swift      what survives relaunch (http(s) tab URLs + selection only)
    SavedLogins.swift       password manager rules: site keys, save/update decisions, CSV import
    PasswordAssist.swift    Passwords helper rules: search term, which pages may be filled,
                            clipboard validation
  Tabs/      Tab state
    BrowserTab.swift        one tab = one WKWebView + observable state (KVO)
    TabStore.swift          tab list, selection, closed-tab stack, persistence, address submit
    PageLoadError.swift     NSError → human-readable error page model
  WebKit/    WebKit integration
    TabWebController.swift  WKNavigationDelegate + WKUIDelegate (policies, popups, permissions,
                            JS dialogs, uploads, downloads hand-off, external apps)
    WebViewFactory.swift    WKWebViewConfiguration (default persistent data store, stock security)
    DownloadManager.swift   WKDownloadDelegate, NSSavePanel, progress, completion/error notices
    FaviconLoader.swift     best-effort favicons
    PasswordHelper.swift    login-field detection + fill-from-clipboard (isolated world),
                            opening the Passwords app
    UserPrompter.swift      NSAlert sheets behind a protocol (scripted double for tests)
  Passwords/ Built-in password manager
    PasswordVault.swift     AES-GCM vault codec, keychain key + sandboxed file backend
    PasswordStore.swift     saved logins (lazy unlock, never overwrites an unreadable vault), Touch ID gate
    PasswordBridge.swift    isolated-world page script: capture submits, report login-field focus, fill
  UI/        SwiftUI views (tab bar, toolbar/address bar, start page, error page, find bar,
             downloads popover, notices, theme)
  App/       App entry, menu commands, DEBUG-only automation hook
```

The UI only talks to `TabStore`, and `TabStore` only talks to WebKit through `BrowserTab` and
`TabWebController`. Each tab owns its own `WKWebView` for its whole lifetime. Switching tabs
moves the web view in and out of a single host view, so pages never reload; the tests check
this with a per-tab load counter. Restored tabs load lazily the first time they're selected.

## Address bar rules

Classification is deterministic and lives in `InputClassifier.classify`. Rules are applied in order.
Input classified as a **prompt** (i.e. not a URL) opens the Grok panel and sends the text, plus a
snapshot of the current tab, through the signed-in grok.com composer. The start page's Grok field
does the same. The current tab stays where it is.

| # | Input | Result |
|---|---|---|
| 1 | Empty / whitespace | nothing |
| 2 | Starts with `javascript:` `vbscript:` `data:` `file:` `blob:` `filesystem:` (any case, even with spaces) | **rejected** |
| 3 | `http://` or `https://` with a valid host | **URL** (spaces in the path are percent-encoded). If the *host* part has spaces (`https://x.com is great`), it's a prompt. A malformed URL (`https://`) is rejected. |
| 4 | Any other `scheme://…` (`ftp://`, `chrome://`, `myapp://`) | **rejected** |
| 5 | Contains whitespace | **prompt** |
| 6 | `mailto:` `tel:` `sms:` `about:` `view-source:` … | **rejected** (pages can still open these, with your approval) |
| 7 | `localhost`, `*.localhost`, IPv4, `[IPv6]` + optional `:port` and path | **URL over `http://`** |
| 7 | `name.tld` + optional `:port` and path, where the TLD is a country code, a common gTLD, or `xn--` | **URL over `https://`** |
| 7 | Single-label host **with** a port (`devbox:8080`) | **URL over `http://`** |
| 8 | Everything else | **prompt** |

Examples: `example.com` → `https://example.com/` · `localhost:3000/api` → `http://localhost:3000/api` ·
`192.168.1.20:8080` → `http://…` · `node.js`, `index.html`, `3.14`, `someone@example.com`,
`foo:bar`, `example.com:99999` → not a URL (cleared) · `javascript:alert(1)` → blocked.

Known ambiguity: a file name whose extension is also a country-code TLD (`readme.md`,
`setup.sh`, `script.py`) is treated as a website, as in other browsers. To send it to Grok
instead, use the start page's Grok field, which always sends the text as a prompt.
Uncommon gTLDs outside the built-in list need an explicit `https://`.

## Grok panel and the Cursor agent

⌥⌘G (or the Grok mark in the toolbar) opens a Grok column on the right. Collapse it the same way; the page stays loaded. Sign in once there and the session is the same WebKit store as the rest of the browser.

While Parallax is running it listens on `127.0.0.1` and writes the port plus a bearer token to `agent.json` inside its sandbox container (mode 0600). This repo's `.cursor/mcp.json` starts `scripts/parallax-mcp.py`, which forwards tool calls to that port. From Cursor, the Grok bot can list tabs, navigate, go back, read the page, click, type, screenshot, open or collapse the panel, and send a prompt with `ask_grok`. `target: "grok"` runs click / type / read / screenshot in the panel instead of the current tab.

The listener is not started under XCTest or `-NGAutomation`. It is local-only. It is still a way to drive a logged-in browser, so don't copy `agent.json` anywhere.

`scripts/parallax-tunnel.py` serves that API over SSE and opens a Cloudflare tunnel. **Settings → General → Grok connector** shows the address. Sign in from the Grok panel, then add it once at grok.com/connectors as a Custom connector named Parallax. The token in the URL is the only lock. It stays the same across launches until you press Rotate token. A named tunnel (`~/Library/Application Support/Parallax/cloudflared/config.yml` with `tunnel`, `credentials-file`, and `hostname`) keeps the hostname too. Without that file, a quick tunnel is used and the address changes every restart. Calls that come through the tunnel ask before they click, type, or navigate. Reads do not. `eval` from the connector stays off until Settings turns it on. The local bot does not ask. `scripts/install.sh` installs a hook so the app starts the tunnel outside the sandbox. `cloudflared` lives in `~/Library/Application Support/Parallax/` (or on `PATH`).

## Grok integration

Prompts open in the **Grok panel**. Parallax types them into the signed-in composer, and falls back to
`https://grok.com/?q=<prompt>` when the composer isn't on the page. The whole prompt (trimmed of
outer whitespace) is percent-encoded using the RFC 3986 unreserved set, so `+`, `&`, `#`, `%`, `?`,
newlines and non-ASCII text all survive exactly; the tests round-trip them. There's no API, API key or private endpoint.

**Verified behavior (Nov 7, 2026, logged out, inside Parallax):** xAI doesn't officially document
the `?q=` parameter; third-party tools and user reports describe it. Loading
`https://grok.com/?q=What%20is%20the%20tallest…%20%26%20cite%20C%2B%2B%20fans%20100%25` in
Parallax **automatically submitted** the prompt: the page showed the exact text
(`… & cite C++ fans 100%`) as the user's message (see the screenshot above).

Limitations:
- Since the parameter is undocumented, xAI could change or remove it at any time. If that happens, Grok
  would probably just open its home page without the prompt.
- **Logged out**, Grok showed the submitted message followed by a "Continue your conversation
  / Sign up" prompt instead of an answer. Sign in to grok.com once in Parallax; the cookies
  persist.
- The prompt ends up in the URL, so it's stored in WebKit's history for that tab and in the
  restored session if the tab is still open at quit. Grok usually redirects to a conversation URL.
- Very long prompts are limited by URL length (tested to ~3,600 characters in unit tests; the server's limit is unknown).

## Passwords

### Built-in password manager

Parallax has its own password manager that works like Chrome's.

- **Save.** After you sign in, a *Save password?* card appears at the top right. You can edit the username, show the
  password, or pick **Never** for that site. If the username is already saved with a different password, the card offers
  *Update password?* instead. It works for classic form posts, for in-page (React/SPA) logins once the
  form goes away, and for two-step logins where the username and password are on separate pages.
- **Fill.** Click a username or password field on a site with saved logins, and a native dropdown lists the accounts
  (usernames only). Click one to fill both fields. The key button's menu lists them too.
  A green dot on the key means there are saved logins for this site.
- **Manage.** *Parallax ▸ Settings… (⌘,) ▸ Passwords* lets you search, show, copy, edit, delete or add logins.
  Import a CSV exported from Apple Passwords (*File ▸ Export*), Chrome, Firefox, Edge or Bitwarden. Showing, copying or
  editing a password asks for Touch ID or your Mac password, valid for 5 minutes. Copied passwords are cleared from the
  clipboard after 15 s. The *Never Saved* sites list is here too.
- **Settings:** offer to save · suggest saved logins · require Touch ID/password before filling.
  *General* has "Reopen tabs from last time on launch."

**How it's stored.** Logins are kept in one AES-256-GCM-encrypted file in the app's sandbox container
(`~/Library/Containers/local.personal.parallax/Data/Library/Application Support/Parallax/passwords.vault`).
The 256-bit key is a *Parallax Password Vault* item in your login keychain. Nothing is synced or sent anywhere.
If the key can't be read, Parallax shows an error and **never** overwrites the vault or creates a new key over it.
The vault is first unlocked when a page shows a login form or you open the Passwords settings, not at launch.

**How it touches pages.** A single user script runs in WebKit's isolated `.defaultClient` world, in the main frame only.
Page JavaScript can't see it or post to its message handler (a test checks this). The site is taken from WebKit's
`frameInfo.securityOrigin`, not from anything the page reports. Saved usernames appear only in Parallax's native UI. A
login is filled only when you click it, and only if the tab is still on that login's site. Logins are matched by exact host
(`www.` ignored), so `gist.github.com` and `github.com` are separate sites. Nothing is saved or filled on plain-HTTP
pages except localhost. Turning off both *offer to save* and *suggest* removes the script entirely.

**Limits.** Logins inside iframes (some embedded sign-in widgets) aren't captured or filled. There's no
password generator, no sync, and no CSV export. Because the app is ad-hoc signed, macOS may ask once after each rebuild
whether Parallax may use its keychain item. Choose *Always Allow*.

### Apple Passwords helpers

Parallax **can't** offer Apple Passwords AutoFill the way Safari does. Safari uses private
WebKit hooks, and iCloud Keychain passwords live in a keychain group only Apple's own apps
can read. A third-party WKWebView only gets AutoFill for domains the app is formally linked
to (associated domains, which needs a paid developer account), and passkeys for any site need a
browser entitlement Apple grants on request. So Parallax offers two helpers instead:

1. **Key button** (right of the address bar, on web pages). It glows when the page shows a
   password field. Clicking it, or pressing ⌥⇧⌘P, copies the site's domain (`www.` stripped) and
   opens the Passwords app, where you press ⌘F then ⌘V to search. Right-click the button for both actions.
2. **Fill from clipboard** (⌥⌘P, also in *Edit*). It fills the focused username, email or password field,
   or else the first visible password field. It types the text the way a real keyboard does, so React and Vue forms
   pick it up. After it fills a **password** field, the clipboard is cleared 15 s later, but only
   if you haven't copied something else since. It refuses on plain-HTTP pages (except
   localhost), and it refuses clipboard text that has line breaks or is over 512 characters.

Typical flow: ⌥⇧⌘P → copy the username in Passwords → click back → ⌥⌘P → copy the password →
⌥⌘P. You still need to click *Sign in* yourself. Parallax doesn't save passwords anywhere.

## Security & privacy choices

- **Stock WebKit security.** No certificate handling at all: TLS errors surface as an error page
  with no bypass. No replaced user agent: WebKit's own UA, plus `Version/<Safari> Safari/605.1.15`
  (the token Safari sends; YouTube live chat refuses the request without it) and `Parallax/0.1`.
  The fraud warning stays on. No injected user scripts, no content-rule
  changes, no telemetry. Everything Parallax runs in pages is in WebKit's isolated `.defaultClient` world,
  where the page's scripts can't see it: the favicon lookup, the password-field check, the clipboard fill (⌥⌘P), and
  the password manager's script (see [Passwords](#passwords)). Values to fill are passed as script arguments and never
  spliced into source text.
- **App Sandbox + Hardened Runtime** on. Entitlements: outgoing network, user-selected files
  (downloads/uploads), camera, microphone. There's no location entitlement, so web geolocation is
  unavailable.
- **ATS**: `NSAllowsArbitraryLoadsInWebContent` is set so the web view can load plain-HTTP sites
  as any browser does. It doesn't relax certificate validation. HTTP pages get a "Not secure"
  warning icon, and bare domains default to HTTPS (plus WebKit's known-HTTPS-host upgrade on macOS 15+).
- **Camera/microphone**: each request shows a sheet naming the site and device. Cancel is the
  default button. Nothing is remembered or granted in bulk. macOS's own TCC prompt also appears the first time.
- **External apps** (`mailto:`, `zoommtg:`, …): Parallax asks "Open “Mail”?" with the full link,
  and only main-frame navigations or clicks can trigger the prompt, not hidden iframes. `file:` is blocked.
- **Popups**: `target=_blank` and `window.open` open as tabs only after a user gesture (WebKit's
  default `javaScriptCanOpenWindowsAutomatically = false`). The popup uses the configuration WebKit
  provides, so `window.opener` keeps working.
- **Session restore** stores only http(s) tab URLs and titles in `UserDefaults`, with any
  `user:password@` stripped out. It saves no form data, page state, history or credentials. Cookies and logins live in
  WebKit's default persistent `WKWebsiteDataStore`, shared by all tabs.
- **Favicons** are found by reading `<link rel=icon>` in WebKit's isolated `.defaultClient` content
  world (the page's scripts can't see this) and fetched with an ephemeral, cookie-less `URLSession`.
- **Appearance**: *Settings ▸ General ▸ Appearance* switches the chrome between Dark (default),
  Light, or following macOS. Web views follow your system appearance and are never recolored.
- **New-tab page**: *Settings ▸ New Tab* turns the "Ask Grok" prompt on or off and adds, removes,
  reorders or resets the shortcut tiles (up to 12, http/https only). Stored in UserDefaults.

## What was verified

Unit tests (`xcodebuild test`, 64 tests, all passing):
- Password manager: site keys (HTTPS/localhost only, subdomains distinct), save/update/never decisions, CSV
  parsing and Apple/Chrome import. The vault is encrypted (no plaintext site or password in the bytes) and round-trips.
  A wrong or missing key fails without overwriting the vault or minting a new key. The page script exists only when
  enabled, all tabs share one controller, and page JavaScript can't see the fill function or message handler.
- Passwords helper rules: search-term derivation, HTTPS/localhost-only filling, clipboard validation.
- Address classification: about 90 inputs covering URLs, bare domains, localhost, IPv4/IPv6, ports,
  prompts, file-name look-alikes, emails, and dangerous or unsupported schemes.
- Grok URL encoding round-trips. Navigation policy. Session sanitizing, clamping and corrupt data.
- Tab lifecycle: one web view per tab; a shared persistent data store; no custom UA or user
  scripts; new/select/close neighbor rules; closing the last tab leaves a start page; LIFO
  reopen at the original position; a bounded closed-tab stack; Cmd+1…9 and next/previous
  wrapping; lazy restore; switching never reloads; snapshot and relaunch restore; address
  submission routing; popup insertion order.

End-to-end in the running app (DEBUG automation driving the real UI code paths, with an in-memory session):
- The X, YouTube and Amazon shortcuts load (titles and favicons appear). Switching back to an earlier
  tab didn't reload it (load count stayed at 1).
- Grok prompt navigation and auto-submission, as described above.
- `javascript:alert(document.cookie)` is blocked with a notice, and the tab's load count stays at 0.
- Error pages: refused/restricted port (`localhost:1`, WebKit's blocked-port error) and an expired certificate
  (`expired.badssl.com` → "This connection isn't private", no bypass).
- Find in page highlights matches. Close and reopen restore the tab to its original position.
- `target=_blank` link → new tab. User-gesture `window.open` → new tab. A timer-driven
  `window.open` (no gesture) is blocked.
- A `mailto:` navigation shows the "Open “Mail”?" sheet instead of opening Mail.
- Downloads via `Content-Disposition: attachment` and via a MIME type WebKit can't display both
  complete. The file is written and a "Downloaded … · Show in Finder" notice appears. Without the
  automation override, the NSSavePanel sheet appears (confirmed). After a download, the tab returns to its
  previous page instead of showing a blank one.
- Passwords: a React controlled-input login page (localhost) picks up both the username and
  the password fill in component state. GitHub's real login page fills its username and password fields. The clipboard
  is empty 15 s after a password fill. HTTP pages and multi-line clipboard text are refused with a
  notice. The key button glows on both pages. ⌥⇧⌘P copies `github.com` and launches Passwords.app.
- Password manager: a React SPA login gets *Save password?* (username and password captured). After saving, a reload
  plus a click in the username field shows the native dropdown under the field, and filling it updates React state.
  Re-submitting the same login shows no prompt. A classic form post with a new password gets *Update password?*, and a
  different username gets *Save*. The real keychain + file vault round-trips inside the sandbox
  (DEBUG `vaultselftest`, cleaned up afterwards).
- The menu bar has exactly one ⌘W item (Close Tab), and no duplicate shortcuts.
- The Release build contains no automation code, and its entitlements exclude `get-task-allow`.

**Not verified automatically:** clicking *Save* in the real NSSavePanel to a folder outside
the sandbox container (the automation saves inside the container), camera/microphone
sheets with a live site, and file uploads. These rely on standard sandbox mechanisms
(user-selected file access), but you should check them manually.

### DEBUG automation hook

Debug builds accept `-NGAutomation "cmd|cmd|…"` (see `App/DebugAutomation.swift`), e.g.

```sh
build/dd/Build/Products/Debug/Parallax.app/Contents/MacOS/Parallax \
  -NGAutomation "grok:hello world|wait:8|dump:grok|snap:grok|quit"
```

Logs and PNGs go to `~/Library/Containers/local.personal.parallax/Data/tmp/ng-automation/`.
It always uses an in-memory session, so your saved tabs aren't touched. It's compiled out of Release builds.

## Unsupported / limitations

- **Single window.** Popups and new windows become tabs. There's no multi-window support or tear-off tabs.
- No tab drag-to-reorder, pinned tabs, tab groups or tab previews.
- **No history UI, bookmarks, address-bar suggestions or autocomplete.**
- Reopening a closed tab restores its URL only, not its back/forward history. Restored session tabs
  also start with empty history.
- **No password manager**, autofill or password sync, by design. Parallax doesn't work with
  Safari extensions, iCloud Keychain autofill or Safari passwords, and doesn't claim to.
- No private/incognito windows, no clearing site data in the app (use `~/Library/Containers/local.personal.parallax` or
  macOS settings), and no per-site settings or remembered permissions.
- **Geolocation, web notifications/push, WebAuthn passkey UI, Web Bluetooth and similar** aren't
  supported. HTTP Basic/Digest auth challenges aren't prompted for (WebKit's default handling fails them).
- Find in page reports found / not found but not a match count (WebKit's public `find` API doesn't expose one).
- Favicons are best-effort and cached in memory only.
- No content blocking, no reader mode, no printing UI, no PDF tools beyond WebKit's inline viewer.
- The user agent names the system WebKit with Safari's version token, then `Parallax/0.1`.
  It is not rewritten to look like Chrome.
- Grok `?q=` is an undocumented website behavior (see above).
- Not notarized, not localized, no auto-update, no crash reporting, and accessibility only lightly considered.
