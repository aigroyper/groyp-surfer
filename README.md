# Groyp Surfer

Groyp Surfer is a privacy-first web browser for macOS. It is built on
[ungoogled-chromium](https://github.com/ungoogled-software/ungoogled-chromium),
so it renders pages like Chrome and runs Chrome extensions, but the browser
itself never talks to Google: there is no Google sign-in, sync, Safe Browsing,
crash or usage reporting, field trials, component updater or Web Store.

It is free and open source under the [MIT license](LICENSE).

> Groyp Surfer is an independent project. It is not an official Chromium or
> Google Chrome build and is not affiliated with Google, the Chromium project
> or the ungoogled-chromium project.

## Features

- **Shields**: built-in ad and tracker blocking using EasyList, EasyPrivacy,
  uBlock filters and other lists (Standard or Aggressive), cosmetic filtering,
  social-widget blocking, link cleaning (tracking parameters, redirect
  debouncing, AMP to original pages), optional script blocking, fingerprinting
  protection, optional cookie-banner rejection, "forget me" per site, and
  per-site settings. Works on YouTube ads too.
- **Dangerous sites**: known phishing and malware sites are blocked using
  public blocklists, in place of Google Safe Browsing.
- **Private windows with Tor**: a private window whose traffic goes through
  the Tor network, with optional bridges (obfs4, Snowflake, meek, or your own).
- **AI assistant column (optional)**: a side column that can read and act on
  your tabs using an AI coding CLI you already have (Claude Code, Grok, Codex
  or Cursor) or a model running on your Mac (Ollama, LM Studio, llama.cpp).
  It asks before risky actions, and can watch a tab and tell you when
  something changes. A separate Grok button docks grok.com in a side panel.
- **Notes**: a Markdown notes side panel (also as a tab) that saves plain
  `.md` files in your Documents folder, with PDF export.
- **Site Map**: a side panel that lists a site's pages from its sitemaps and
  links.
- **Picture in picture**: video moves into a floating window automatically
  when you switch away from its tab or hide the window.
- **Hidden Tabs**, Chrome-style profiles, and sleeping tabs (inactive tabs
  sleep after 60 minutes by default).
- **Themes**: built-in color themes, per-color edits, corner radius, density
  and fonts in Settings › Appearance; themes can be saved, imported and
  exported.
- **New Tab page** with your own shortcuts (up to 12), shown with each site's
  own artwork.
- **Search**: Perplexity by default, with Brave, DuckDuckGo and Google as
  choices. Extensions install from local files (there is no Web Store).

## System requirements

- A Mac with Apple Silicon (M1 or later). Intel Macs are not supported.
- macOS 13 Ventura or later.
- For the AI assistant only: `/usr/bin/python3` (install the Xcode Command
  Line Tools with `xcode-select --install`) and one of the supported CLIs or
  a local model server.

## Install

1. Download the latest `.dmg` from
   [Releases](https://github.com/aigroyper/groyp-surfer/releases).
2. Open it and drag **Groyp Surfer** into **Applications**.
3. Open Groyp Surfer.

Release builds are ad-hoc signed and **not notarized by Apple**, so the first
time you open the app macOS will say it cannot verify the developer. To open
it anyway, either:

- open **System Settings › Privacy & Security**, scroll down to the message
  about Groyp Surfer and click **Open Anyway**, then confirm; or
- remove the quarantine flag in Terminal:

  ```bash
  xattr -dr com.apple.quarantine "/Applications/Groyp Surfer.app"
  ```

Only do this for a copy you downloaded from this project's Releases page.

## Updates

There is no automatic updater yet. To update, download the newest release
and replace the app in Applications; your profiles and settings are kept.
Watch the repository's releases on GitHub to hear about new versions. Builds
follow ungoogled-chromium releases, which carry Chromium's security fixes, so
please update promptly. See [SECURITY.md](SECURITY.md).

## Privacy

Groyp Surfer sends no telemetry, crash reports or usage data, and has no
accounts or sync. Without you doing anything it only downloads Shields' filter
lists and the dangerous-site lists from their publishers, and artwork for your
own New Tab shortcuts, all without cookies. Everything else happens because you
did something: searched, opened a site, opened a Tor window or used the
assistant. [PRIVACY.md](PRIVACY.md) lists every host.

## The AI assistant

The assistant does nothing until you choose a provider and ask it something;
nothing is sent to any AI service unless you use it. It drives a command-line
tool you install and sign in to yourself:

- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) (`claude`)
- Grok CLI (`grok`)
- [Codex CLI](https://github.com/openai/codex) (`codex`)
- Cursor CLI (`cursor-agent`)
- or a local OpenAI-compatible server on your Mac, such as
  [Ollama](https://ollama.com), LM Studio or llama.cpp

When you ask it something, your message and the content of the pages it reads
(text, and screenshots when needed) go to that provider under that provider's
terms. A local server keeps everything on your Mac. The Grok side panel is
simply grok.com in a panel, signed in with your own account.

## Not included

- **No Google Safe Browsing.** Dangerous-site blocking uses public phishing
  and malware lists instead (see above). It is useful, but it is not the same
  service.
- No Chrome Web Store, Google sign-in, sync, or Google services of any kind.
- Not an official Chromium build, and not reviewed or signed by Google or
  Apple.

## Building from source

See [docs/BUILDING.md](docs/BUILDING.md). Contributions are welcome; see
[CONTRIBUTING.md](CONTRIBUTING.md).

## License

Groyp Surfer's own code is released under the [MIT license](LICENSE).
Chromium and ungoogled-chromium are BSD-licensed, and the browser includes
other third-party components under their own licenses; see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and chrome://credits.
