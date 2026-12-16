# Groyp Surfer

A personal, native macOS browser built with Swift, SwiftUI and `WKWebView`. Dark or light
chrome, a unified address/prompt bar, and a local start page with a Grok prompt and
customizable shortcuts. An assistant column on the right is driven by a CLI on this Mac
(Grok Build or Claude Code) or a local OpenAI-compatible model server.

> Groyp Surfer is a personal browser. WebKit does the page sandbox, same-origin checks, and
> certificate validation. Groyp Surfer adds local controls on top of that. It is not notarized and
> has not had an independent security audit. [SECURITY.md](SECURITY.md) lists what is covered
> and what is absent. See also [Unsupported / limitations](#unsupported--limitations).

| Start page | Side panel website |
|---|---|
| ![Start page](docs/screenshots/start-page.png) | ![Side panel](docs/screenshots/side-panel.png) |
| **Privacy settings** | **Certificate error (no bypass)** |
| ![Privacy settings](docs/screenshots/shields-settings.png) | ![Certificate error](docs/screenshots/certificate-error.png) |

*Screenshots are captured by the app itself (DEBUG automation, see below), so the
window's traffic-light buttons and system sheets don't appear in them.*

Groyp Surfer used to be built on Chromium. That version is no longer developed; this WebKit
browser replaces it.

---

## Build & run

Requirements: macOS 14+, Xcode 16 or newer (built and tested here with Xcode 27.2 on macOS 27.0.1, Apple silicon).
The project uses Xcode's synchronized folders, so files added under `GroypSurfer/` or
`GroypSurferTests/` are picked up automatically.

```sh
# Open in Xcode and press ⌘R
open GroypSurfer.xcodeproj

# …or from the command line
xcodebuild -project GroypSurfer.xcodeproj -scheme GroypSurfer -configuration Release \
  -derivedDataPath build/dd build
open "build/dd/Build/Products/Release/Groyp Surfer.app"

# Tests (about 200 unit tests: address classification, policies, session, tabs, agent gate, panel, passwords)
xcodebuild test -project GroypSurfer.xcodeproj -scheme GroypSurfer -derivedDataPath build/dd

# Panel bridge tests (Python)
python3 -m unittest discover -s scripts -p 'test_*.py'
```

### Install to /Applications and update from the app

```sh
scripts/install.sh   # build Release, install to /Applications, relaunch, set up the updater
```

After running it once, **Groyp Surfer ▸ Update from Source…** rebuilds the app from this checkout,
including uncommitted changes. It then quits, installs the new build and relaunches. The app is sandboxed, so this works through a hook that
`install.sh` puts in `~/Library/Application Scripts/local.personal.parallax/` (the bundle id still says parallax; see below), which macOS lets sandboxed
apps run via `NSUserUnixTask`. If a build fails, the app shows the compiler errors and keeps running. The full log is in
`build/last-update.log`. The build number in About Groyp Surfer is the git commit count, with `.1` added when there are uncommitted changes.

The project signs ad hoc ("Sign to Run Locally"), so no Apple developer account is needed. To run it on
another Mac, set your own team under *Signing & Capabilities*.

### Signing local installs with your certificate (optional)

An ad-hoc signature is different for every build, so after each update macOS asks again whether
Groyp Surfer may use its keychain item (the key of saved passwords and a local model's API key). Signed with your
Apple Development certificate, every build has the same identity and the keychain keeps trusting it.
A free Apple account in Xcode ▸ Settings ▸ Accounts is enough to get one. No provisioning profile
is needed.

```sh
cp Config/Signing.local.example Config/Signing.local.xcconfig   # git-ignored
security find-identity -v -p codesigning                         # your certificate's SHA-1
```

Fill in `CODE_SIGN_IDENTITY` (the SHA-1) and `DEVELOPMENT_TEAM` (the certificate's team ID; the
example file shows how to find it). `scripts/install.sh` and *Update from Source…* then build with
that identity, sign the bundled Tor helpers with it too, and check the result before installing:
the signature must verify, and its designated requirement must name the certificate, not one
build's hash. If the file is there but the identity is missing or expired, the install stops; delete
the file to go back to ad-hoc signing. Without the file nothing changes.

The first time a certificate-signed build starts, macOS asks once whether it may use the data of the
earlier, ad-hoc signed app; allow it so it keeps its tabs and settings. Keychain items saved by an
ad-hoc build may ask once more; choose *Always Allow*. (There is only one: "Groyp Surfer Password Key", see
[Passwords](#passwords). An ad-hoc signed update asks at most once.) From then on macOS also protects the
app's sandbox container from other apps: the hooks that Groyp Surfer starts still reach it, but a tool
that reads files in it from outside (for example `scripts/groyp-mcp.py` started by Cursor) is refused
unless that app has Full Disk Access.

### Renamed from Parallax

This browser was called Parallax (installed as *Parallax WebKit*). Some names stay on purpose, so an
existing install keeps its data:

- The bundle id is still `local.personal.parallax`. The sandbox container (tabs, history, cookies,
  bookmarks, settings, profiles) and the Application Scripts hooks
  belong to it; a new id would start empty.
- Files inside the container keep their names (`Application Support/Parallax/…`), as do stored
  preference keys, WebKit content-rule-list ids (`parallax.trackers` and the like) and the default
  theme's stored id.
- `parallax://` addresses (from history, bookmarks or typed) still open the same pages, which are now
  `groyp://settings`, `groyp://history` and so on.
- ~/Documents/Parallax Notes is renamed to ~/Documents/Groyp Surfer Notes at launch when the new folder
  doesn't exist yet and you haven't picked a notes folder of your own. ~/Downloads/Parallax Recordings
  becomes ~/Downloads/Groyp Surfer Recordings the same way. If the rename fails, the old folder stays
  in use.
- `scripts/install.sh` installs to `/Applications/Groyp Surfer.app`. It stops without changing anything
  if an app with another bundle id is already there (the Chromium Groyp Surfer uses that name). After a
  good install it moves `/Applications/Parallax WebKit.app` or `/Applications/Parallax.app` to the
  Trash, only if its bundle id is `local.personal.parallax`. Run it once after updating so the hooks
  point at the renamed `scripts/groyp-panel.py`.
- The terminal MCP server in `.cursor/mcp.json` is now `groyp-surfer` (`scripts/groyp-mcp.py`). An
  entry named `parallax` in your own `~/.cursor/mcp.json` or `~/.grok/config.toml` needs its path
  updated by hand to `scripts/groyp-mcp.py`; the assistant column keeps that old name out of its
  tool list as before.

## Keyboard shortcuts

| Action | Keys |
|---|---|
| Focus address bar | ⌘L (also ⌘K "Ask the Assistant…") |
| New tab / close tab / reopen closed tab | ⌘T / ⌘W / ⇧⌘T |
| Reload / stop | ⌘R / ⌘. |
| Back / forward | ⌘[ / ⌘] (plus two-finger swipe) |
| Next / previous tab | ⇧⌘] / ⇧⌘[, ⌃⇥ / ⌃⇧⇥ |
| Select tab 1–8 / last tab | ⌘1…⌘8 / ⌘9 |
| Find in page / next / previous | ⌘F / ⌘G / ⇧⌘G (Esc closes) |
| Open or collapse the assistant column | ⌥⌘G |
| Zoom in / out / actual size | ⌘+ / ⌘− / ⌘0 |
| Open link in background / foreground tab | ⌘-click / ⇧⌘-click (or middle-click) |
| Saved passwords (Settings ▸ Passwords and autofill) / fill a saved password | ⌥⇧⌘P / ⌥⌘P |

⌘W closes a tab, not the window: the default File ▸ Close item is removed. This was verified by dumping the menu bar.

## Architecture

```
GroypSurfer/
  Core/      Mostly pure logic and unit-tested. SessionStore and BrowserProfile import WebKit.
    InputClassifier.swift   address bar text → .navigate(URL) / .prompt / .rejected / .empty
    GrokLink.swift          percent-encoding for a grok.com prompt (the app does not load ?q=)
    NavigationPolicy.swift  page-initiated URL → allow / ask-to-open-externally / block
    SessionStore.swift      what survives relaunch (http(s) tab URLs + selection only)
    PasswordAssist.swift    which pages address autofill may fill
    PasswordRules.swift     password manager rules: origins, matching, save/update, generator
    PasswordStore.swift     saved logins: the store and its backends, in-memory for tests
    PasswordFile.swift      the encrypted per-profile file, moving old per-login keychain items in
    SafeStorage.swift       the one keychain key and AES-GCM files (passwords, assistant key)
    PasswordCSV.swift       password CSV import/export (Chrome, Apple, Firefox, Bitwarden, 1Password)
    PasswordUnlock.swift    Touch ID / Mac password before showing, copying, editing, exporting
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
    PasswordHelper.swift    login-field check for the saved session, concealed clipboard copies
    PasswordForms.swift     the password manager's page script (own content world) + messages
    UserPrompter.swift      NSAlert sheets behind a protocol (scripted double for tests)
    PageScriptHost.swift    content controller and message router for the page scripts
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
Input classified as a **prompt** (i.e. not a URL) opens the assistant column and puts the text in
its composer. It does not send. Nothing about the current tab goes with it unless you press
**Share** in the composer (or use *Send Page to Assistant*, which shares the tab). The start page's
field does the same. The current tab stays where it is.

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
instead, use the start page's Grok field, which always drafts the text as a prompt.
Uncommon gTLDs outside the built-in list need an explicit `https://`.

## Assistant column and the Cursor agent

⌥⌘G (or the mark in the toolbar) opens the assistant column on the right. Collapse it the same way; the page stays loaded. Drag the column's left edge to resize it (320–560 pt). When the window is too narrow to keep at least 480 pt of page beside it, the column floats over the page instead. It steps aside while Settings is open.

The header badge says where messages go: **Cloud: xAI** (Grok Build), **Cloud: Anthropic** (Claude Code) or **On-device** (a local server). The two CLIs run on this Mac, but the model runs in the vendor's cloud, so anything you send or share leaves the Mac. A local server must be an `http://` loopback address with a port; the bridge refuses anything else.

While Groyp Surfer is running it listens on `127.0.0.1` and writes the port plus a bearer token to `agent.json` inside its sandbox container (mode 0600). This repo's `.cursor/mcp.json` starts `scripts/groyp-mcp.py`, which forwards tool calls to that port. From Cursor, the terminal assistant can list tabs, navigate, go back, read the page, click, type, screenshot, open or collapse the panel, and draft a prompt with `ask_grok`. `ask_grok` does not press Send. `target: "grok"` is refused: the column is not a web page. Permission sheets from this client say "A terminal assistant wants to…".

The listener is not started under XCTest or `-NGAutomation`. It is local-only. It is still a way to drive a logged-in browser, so don't copy `agent.json` anywhere. Reads, screenshots, and anything that changes a page ask first. *Always allow* is per site, per kind (reading vs. acting; an act grant also covers reads), and per profile (Personal and Work; Private never remembers). From this loopback client, `list_tabs`, `read_grok` and `ask_grok` also ask every time. A prompt nobody answers in 90 seconds is withdrawn and the action is denied. `eval` is refused. There is no Cloudflare tunnel and no grok.com connector. A grok.com tab cannot call these tools.

The assistant column uses a CLI (Grok Build or Claude Code) or a local model server. `scripts/install.sh` installs a hook that starts `scripts/groyp-panel.py` outside the sandbox. That process binds to `127.0.0.1` and writes its own random token to `panel.json` (mode 0600), separate from the `agent.json` token. A local server's optional API key is kept in the encrypted `secrets.enc` (same key as saved passwords), not in preferences. The Grok Build model menu comes from `grok models` when the bridge can run it. Each CLI gets an allow-list containing only the Groyp Surfer tools: Claude runs with `--tools ""`, `--allowedTools mcp__groyp-panel`, `dontAsk` and no user setting sources, and Grok gets only `use_tool` and `search_tool`. If a CLI's startup manifest lists any other tool, the turn is stopped. Page tools still go through the app's permission sheet, which names the connected backend ("Claude Code wants to click").

Because the hook runs outside the sandbox, the App Sandbox does not contain the assistant path. Update from Source also builds whatever is in this checkout, including uncommitted changes.

## What the assistant sees

Prompts go to the assistant column's composer and wait for you to press Send. Groyp Surfer never loads
`https://grok.com/?q=<prompt>`, because that URL submits the prompt by itself. (`GrokLink.promptURL`
still percent-encodes with the RFC 3986 unreserved set, and the tests round-trip it.)

When you share a tab, the first message about it includes the title, the URL, up to 4,000
characters of page text, any selected text, and up to 40 control ids. For Grok Build and a local
model it also attaches a screenshot; Claude Code gets no screenshot. Later messages about the
same page only add a new selection. Stop sharing and the next message says so. A grok.com tab is an
ordinary website and does not receive the tools.

Limitations:
- If the bridge isn't running (no `scripts/install.sh` hook, or the helper exited), the column shows an error.
- Grok Build and Claude Code need their own sign-in in a terminal first.

## Passwords

A built-in password manager, like Chrome's.

- **Storage.** Like Chrome and Brave on the Mac: one random 256-bit key in the login keychain
  (service "Groyp Surfer Password Key", account "Groyp Surfer WebKit", `SafeStorage.keychainService`)
  and one AES-GCM encrypted file per profile in the container, next to its history:
  `Application Support/Parallax/passwords-personal.enc` (and `-work`), `Profiles/<id>/passwords.enc`
  for newer profiles. The whole file is encrypted (sites and usernames too), mode 0600, written
  atomically. The key is read from the keychain the first time passwords are used (a login field,
  a save card, Settings), then kept in memory, so an ad-hoc signed update asks at most once. A
  local model's API key is in `secrets.enc` under the same key. Never-save sites are a profile setting
  (they aren't secret). A leftover `passwords.vault` from an old build is still deleted on launch.
  (The name isn't "Groyp Surfer Safe Storage": the Chromium-based Groyp Surfer uses that item.)
- **Moving from the old storage.** Earlier builds kept one keychain item per login ("Groyp Surfer
  Saved Passwords") and the assistant key in "Parallax Assistant". The first time a profile's passwords
  are used, its old items are read (macOS may ask once per item), written to the file, read back and
  compared, and only then deleted. An item that can't be read stays and is tried again next launch.
- **When the key can't be had.** If the keychain prompt is denied, or the key is missing while a file
  exists, nothing is deleted and no new key is made: the window says saved passwords are locked and
  offers *Try Again*, browsing goes on without them, and Settings shows the same with *Try Again* (and,
  for a missing key, *Set Aside and Start Over…*, which renames the files and starts with a new key).
  A file that doesn't open with the key is renamed `passwords-<profile>.locked-<date>` and you are told.
  Clearing browsing data, clear-on-quit and forgetting a site never touch saved passwords; deleting a
  profile deletes its file.
- **Saving.** After you submit a sign-in or sign-up form (or leave a page after typing a password), a
  card offers *Save*, *Never for This Site*, or *Update Password* when the username is saved with
  another password. Nothing is offered when the password is unchanged. Only your own input counts:
  a page can't fake a submit, and a password counts only if you typed it or the browser filled it.
- **Filling.** Click or Tab into a username or password field on a site with saved logins and a list
  opens under it; choosing one fills both. Logins from the same site (another subdomain) show their
  host. An HTTPS login is never filled into an HTTP page. Nothing fills without your choice. The
  field's right-click menu and *Edit ▸ Fill Password* (⌥⌘P) do the same.
- **New passwords.** In a new-password field, *Use a strong password* fills 20 random characters
  (shorter if the field's `maxlength` says so) into it and its confirm field, and saves it when the
  form is sent.
- **Settings ▸ Passwords and autofill.** Offer to save, a searchable list, show / copy / edit (each behind
  Touch ID or your Mac password, remembered for 5 minutes), delete, the never-saved sites, and CSV
  import (Chrome, Safari and Apple Passwords, Firefox, Bitwarden, 1Password) and export (unencrypted,
  with a warning). To move logins from Apple's Passwords app, export a CSV there and import it.
- **Private and Tor windows.** Private windows never offer to save, and fill only from a field's
  right-click menu or ⌥⌘P. Tor windows never save or fill.
- **The page and the assistant.** The page script runs in its own content world, in the main frame and
  same-origin frames only. Its messages are taken only from that world and only when the origin they
  claim is the sending frame's. The assistant has no tool that reads or fills a login, its page reads
  never include password values, and nothing fills while it is working in the tab.

## Security & privacy choices

- **Stock WebKit security.** No certificate handling at all: TLS errors surface as an error page
  with no bypass. No replaced user agent: WebKit's own UA, plus `Version/<Safari> Safari/605.1.15`
  (the token Safari sends; YouTube live chat refuses the request without it). It names no browser brand.
  The fraud warning stays on. No telemetry.
- **Page scripts.** The favicon lookup, the link menu, the password-field check, the password manager
  and the assistant's page tools run in isolated content worlds that the page's scripts can't
  see. Fill values are passed as script arguments and never spliced into source text. Some scripts
  do run in the page's own world: viewport metrics, the YouTube and Prime Video ad scripts (every
  frame), Picture in Picture, and the assistant's read of the selected text. Three content-rule lists
  are installed (trackers, YouTube, Prime Video), built with `JSONSerialization` and compiled once per
  launch. Before this build the tracker list used regex WebKit rejects, so tracker blocking was not
  actually on; a test now compiles all three lists.
- **App Sandbox + Hardened Runtime** on. Entitlements: outgoing network, user-selected files
  (downloads/uploads), camera, microphone, location, and a loopback `network.server` for the local
  agent listener. Sites can ask for location; each request shows a sheet.
- **ATS**: `NSAllowsArbitraryLoadsInWebContent` is set so the web view can load plain-HTTP sites
  as any browser does. It doesn't relax certificate validation. HTTP pages get a "Not secure"
  warning icon, and bare domains default to HTTPS (plus WebKit's known-HTTPS-host upgrade on macOS 15+).
- **Camera/microphone/location**: each request shows a sheet naming the site. "Don't Allow" is the
  default button. *Always allow* and *Don't Allow* are remembered per site (Personal and Work
  profiles); *Allow once* is not. macOS's own TCC prompt also appears the first time.
- **External apps** (`mailto:`, `zoommtg:`, …): Groyp Surfer asks "Open “Mail”?" with the full link,
  and only main-frame navigations or clicks can trigger the prompt, not hidden iframes. `file:` is blocked.
- **Popups**: `target=_blank` and `window.open` open as tabs only after a user gesture (WebKit's
  default `javaScriptCanOpenWindowsAutomatically = false`). The popup uses the configuration WebKit
  provides, so `window.opener` keeps working.
- **Session restore** writes `windows.json` in Application Support: each window's profile, its
  http(s) tab URLs and titles (any `user:password@` stripped), back/forward trails, and WebKit's
  opaque per-tab interaction state. A tab showing a password field is left out. It is saved shortly
  after tab changes and at quit. An older single-window session in `UserDefaults` is read once and
  then removed. Cookies and logins live in the profile's `WKWebsiteDataStore`.
- **Favicons** are found by reading `<link rel=icon>` in an isolated content world and fetched with an
  ephemeral, cookie-less `URLSession` in the app process (not inside WebKit's sandbox).
- **Appearance**: *Settings ▸ Appearance* switches the chrome between Dark (default),
  Light, or following macOS. Web views follow your system appearance and are never recolored.
- **New-tab page**: *Settings ▸ New Tab* turns the assistant prompt on or off and adds, removes,
  reorders or resets the shortcut tiles (up to 12, http/https only). Stored in UserDefaults.

## What was verified

Unit tests (`xcodebuild test`, about 200 tests):
- Password manager: origins and matching, save/update rules, the generator, CSV files, the in-memory
  store, the encrypted file (round trip, no plaintext on disk, wrong key, missing or denied key, moving
  old keychain items, profile deletion, the assistant key), the unlock gate, and real pages (trusted sign-in, faked submits, frames, filling, private and
  Tor windows, the assistant).
- Address classification: about 90 inputs covering URLs, bare domains, localhost, IPv4/IPv6, ports,
  prompts, file-name look-alikes, emails, and dangerous or unsupported schemes.
- Grok URL encoding round-trips. Navigation policy. Session sanitizing, clamping and corrupt data.
- Tab lifecycle: one web view per tab; a shared persistent data store; no custom UA or user
  scripts; new/select/close neighbor rules; closing the last tab leaves a start page; LIFO
  reopen at the original position; a bounded closed-tab stack; Cmd+1…9 and next/previous
  wrapping; lazy restore; switching never reloads; snapshot and relaunch restore; address
  submission routing; popup insertion order.

End-to-end in the running app (DEBUG automation driving the real UI code paths, with an in-memory session):
- The default shortcuts load (titles and favicons appear). Switching back to an earlier
  tab didn't reload it (load count stayed at 1).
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
- The menu bar has exactly one ⌘W item (Close Tab), and no duplicate shortcuts.
- The Release build contains no automation code, and its entitlements exclude `get-task-allow`.

**Not verified automatically:** clicking *Save* in the real NSSavePanel to a folder outside
the sandbox container (the automation saves inside the container), camera/microphone
sheets with a live site, and file uploads. These rely on standard sandbox mechanisms
(user-selected file access), but you should check them manually.

### DEBUG automation hook

Debug builds accept `-NGAutomation "cmd|cmd|…"` (see `App/DebugAutomation.swift`), e.g.

```sh
"build/dd/Build/Products/Debug/Groyp Surfer.app/Contents/MacOS/Groyp Surfer" \
  -NGAutomation "grok:hello world|wait:8|dump:grok|snap:grok|quit"
```

Logs and PNGs go to `~/Library/Containers/local.personal.parallax/Data/tmp/ng-automation/`.
Don't start a Debug build with that bundle id while your installed copy is running (they share one
container); build a separate copy with `PRODUCT_BUNDLE_IDENTIFIER=local.personal.parallax.<name>` instead,
whose files go to `~/Library/Containers/local.personal.parallax.<name>/…`.
It always uses an in-memory session, so your saved tabs aren't touched. It's compiled out of Release builds.

### Memory benchmark

`scripts/memory_bench.py` runs one workload on this browser and on Groyp Surfer Chromium and records
the physical footprint (Activity Monitor's Memory column) of each app plus all of its helper processes:
cold start with one blank tab, ten public sites in ten tabs, two minutes idle, then all tabs but the
first closed. It needs a build with the automation hook and its own bundle id, and starts a separate
Chromium instance with a throwaway `--user-data-dir`, so neither touches an installed copy's profile.

```sh
xcodebuild -project GroypSurfer.xcodeproj -scheme GroypSurfer -configuration Release \
  -derivedDataPath build/memaudit PRODUCT_BUNDLE_IDENTIFIER=local.personal.parallax.memaudit \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG build
scripts/memory_bench.py --webkit "build/memaudit/Build/Products/Release/Groyp Surfer.app" \
  --chromium "/Applications/Groyp Surfer Chromium.app" --memory-saver --runs 3 --out /tmp/membench
scripts/memory_bench.py --table /tmp/membench   # the table again, from the saved JSON
```

Release with `SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG` is an optimized build that keeps the
automation hook. Both apps are started through LaunchServices (`open -n`), so each is the responsible
process for its helpers, as when you open it from the Dock. `--memory-saver` adds a WebKit run with every
background tab asleep. `--sites FILE` replaces the built-in list; `--idle`, `--settle` and `--per-site`
change the timings. Each run is saved as JSON with a per-process breakdown; the table is the median.
The WebKit runs also log how many tabs, web views and windows are still alive after the tabs close.

## Unsupported / limitations

- Multiple windows and Personal / Work / Private profiles are supported. Popups become tabs. No tear-off tabs.
- Tabs can be dragged to reorder and pinned. No tab groups or tab previews.
- History (⌘Y) and history-based address-bar suggestions exist. Bookmarks (⌘D to add or remove, ⌥⌘B to browse) are per profile (Personal and Work), stored locally, and rank above history in address-bar suggestions. Private windows have none. No folders, no bookmarks bar, no import or export.
- Reopening a closed tab restores its URL only, not its back/forward history. Restored session tabs
  also start with empty history.
- Private windows do not write history or the saved session. Settings can clear site data for one host or for the current profile. Per-site camera, microphone, popups, zoom, mute, and Allow HTTP are remembered for Personal and Work.
- **Web push and Web Bluetooth** aren't supported. WebAuthn is switched on through a private WebKit
  preference, but there is no passkey UI of Groyp Surfer's own. HTTP Basic/Digest challenges show a sign-in sheet.
- Find in page reports found / not found but not a match count (WebKit's public `find` API doesn't expose one).
- Favicons are best-effort and cached in memory only.
- Content blocking is the built-in tracker list plus the YouTube and Prime Video switches. There is no downloaded blocklist and no reader mode. Print and Save as PDF use the system panels.
- The user agent names the system WebKit with Safari's version token and no browser brand.
  It is not rewritten to look like Chrome.
- Grok `?q=` submits on its own, so Groyp Surfer does not load it. Drafts stay in the composer until you send them.
- Not notarized, not localized, no crash reporting. Updates are *Update from Source*, which rebuilds this checkout. Accessibility is only lightly considered.

## License

Groyp Surfer is free and open source under the [MIT license](LICENSE). Bundled and downloaded
third-party components keep their own licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
