# Third-party notices

Groyp Surfer's own code is MIT licensed (see [LICENSE](LICENSE)). The browser
is built from, bundles, or downloads the third-party components below, which
keep their own licenses. Nothing here changes those licenses.

## Chromium and ungoogled-chromium

| Component | License | Source |
|---|---|---|
| Chromium | BSD 3-Clause (The Chromium Authors) | https://www.chromium.org/ , https://chromium.googlesource.com/chromium/src |
| ungoogled-chromium | BSD 3-Clause | https://github.com/ungoogled-software/ungoogled-chromium |
| ungoogled-chromium-macos | BSD 3-Clause | https://github.com/ungoogled-software/ungoogled-chromium-macos |

Groyp Surfer is a modified build of Chromium. The files in `patches/` change
Chromium files, and those changed files stay under Chromium's BSD license;
Groyp Surfer's own additions are MIT. Chromium itself includes hundreds of
third-party libraries under their own licenses (BSD, MIT, Apache-2.0, LGPL,
MPL and others). Their notices are kept and are shown in the browser at
**chrome://credits**, which is generated from each library's `README.chromium`
and license file when the browser is built.

## Bundled with the app

### Lucide icons

- License: ISC (portions derived from Feather Icons are MIT)
- Source: https://lucide.dev , https://github.com/lucide-icons/lucide
- Used for: toolbar, menu, Settings and side panel icons. `scripts/gen-lucide.py`
  and `scripts/gen-settings-icons.py` convert the `lucide-static` SVGs into
  Chromium vector icons. The license text is in
  `src/third_party/lucide/LICENSE` and is listed on chrome://credits.

### Tor (Private windows with Tor)

`scripts/add-tor.sh` downloads the Tor Project's macOS "expert bundle"
(`tor-expert-bundle-macos-aarch64`, checked against a pinned SHA-256) from
https://dist.torproject.org/ and copies these parts into the app
(`Contents/Resources/ParallaxTor`). They are separate programs that the
browser starts; they are not linked into it. The full license texts ship in
the bundle's `docs/` folder.

| Component | License | Source |
|---|---|---|
| tor | BSD 3-Clause; its license file also lists the licenses of the code it includes, such as OpenSSL (Apache-2.0) | https://www.torproject.org/ , https://gitlab.torproject.org/tpo/core/tor |
| libevent | BSD 3-Clause | https://libevent.org/ |
| lyrebird (obfs4, meek, Snowflake and WebTunnel pluggable transports) | BSD 2-Clause; its Go dependencies are BSD, MIT and Apache-2.0 | https://gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird |
| conjure-client (Conjure pluggable transport) | BSD 3-Clause; its Go dependencies include Apache-2.0 (refraction-networking/conjure), BSD, MIT and LGPL-3.0 (sergeyfrolov/bsbuffer) code | https://gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/conjure |
| GeoIP and GeoIP6 data | CC BY-SA 4.0 (IPFire Location database, converted by the Tor Project) | https://location.ipfire.org/ |

## Downloaded at runtime (not bundled)

Shields' filter lists are not part of the app or this repository. The browser
downloads them from their publishers (see [PRIVACY.md](PRIVACY.md)) and keeps
them in the profile. Each list keeps its publisher's license:

| List | License | Source |
|---|---|---|
| EasyList, EasyPrivacy, Fanboy's Social Blocking List, Fanboy's Annoyance List, EasyList Cookie List | GPL-3.0 or CC BY-SA 3.0 (dual licensed) | https://easylist.to/ |
| uBlock filters (filters, Privacy, Badware risks, Unbreak, Annoyances) | GPL-3.0 | https://github.com/uBlockOrigin/uAssets |
| Peter Lowe's Ad and tracking server list | See the publisher's terms | https://pgl.yoyo.org/adservers/ |
| AdGuard filters (Base, Tracking Protection, Mobile App Banners; off by default) | GPL-3.0 | https://github.com/AdguardTeam/AdGuardFilters |
| Online Malicious URL Blocklist (URLhaus) and Phishing URL Blocklist (malware-filter) | CC0 / MIT; the upstream data keep their own terms (URLhaus, OpenPhish, PhishTank) | https://gitlab.com/malware-filter |

## Adapted code and data

### Brave query filter list

The list of tracking query parameters that Shields strips from links
(`chrome/browser/parallax/shields/navigation_privacy_throttle.cc`) is adapted
from Brave's query filter in brave-core (`components/query_filter`).

- License: Mozilla Public License 2.0
- Source: https://github.com/brave/brave-core
- License text: https://mozilla.org/MPL/2.0/

## Trademarks

Chromium is a trademark of Google LLC. Tor and the Tor onion logo are
trademarks of The Tor Project, Inc. Grok is a trademark of xAI. Claude is a
trademark of Anthropic. Codex is a trademark of OpenAI. Cursor is a trademark
of Anysphere. Ollama, Perplexity, Brave, DuckDuckGo, YouTube and other names
are trademarks of their owners. Groyp Surfer is not affiliated with or endorsed
by any of them; their names are used only to say what the browser works with.
