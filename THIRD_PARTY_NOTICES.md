# Third-party notices

Groyp Surfer's own code is MIT licensed (see [LICENSE](LICENSE)). The browser
bundles or downloads the third-party components below, which keep their own
licenses. Nothing here changes those licenses.

## Apple frameworks

Pages are rendered by WebKit through Apple's `WKWebView`, which ships with
macOS. Groyp Surfer links to it like any other app; it does not include or
modify WebKit's source.

## Bundled with the app

| Component | License | Source | Notes |
|---|---|---|---|
| Lucide icons | ISC (parts derived from Feather Icons are MIT) | https://lucide.dev | License text in `GroypSurfer/Resources/Licenses/Lucide-LICENSE.txt` |
| LAME MP3 encoder | LGPL 2.0 | https://lame.sourceforge.io | Source in `GroypSurfer/Vendor/LAME`, license in `GroypSurfer/Resources/Licenses/LAME-LICENSE.txt` |
| Aldrich font | SIL Open Font License 1.1 | https://fonts.google.com/specimen/Aldrich | `GroypSurfer/Resources/Fonts/OFL-aldrich.txt` |
| Geist Mono font | SIL Open Font License 1.1 | https://github.com/vercel/geist-font | `GroypSurfer/Resources/Fonts/OFL-geistmono.txt` |
| Open Sans font | SIL Open Font License 1.1 | https://github.com/googlefonts/opensans | `GroypSurfer/Resources/Fonts/OFL-opensans.txt` |
| Tracking parameter names | MPL 2.0 | https://github.com/brave/brave-core (`components/query_filter`) | Adapted in `GroypSurfer/Core/LinkCleaning.swift` |

### Tor (Private windows with Tor)

`scripts/bundle-tor.sh` downloads the Tor Project's macOS "expert bundle" from
https://dist.torproject.org/ at build time and copies it into the app. Tor and
its pluggable transports (lyrebird for obfs4 and meek, Snowflake) are separate
programs the browser starts; they are not linked into it. Tor is under the
3-clause BSD license; the pluggable transports are under their own BSD-style
licenses, included in the expert bundle.

## Downloaded while running

These lists are downloaded from their publishers and are not part of this
repository. They stay under their own licenses.

- Shields filter lists: EasyList, EasyPrivacy, Fanboy's Social, Annoyance and
  Cookie Monster lists (https://easylist.to, https://secure.fanboy.co.nz),
  uBlock Origin's filter lists (https://github.com/uBlockOrigin/uAssets),
  AdGuard filters (https://filters.adtidy.org) and Peter Lowe's list
  (https://pgl.yoyo.org).
- Dangerous-site lists: the phishing and URLhaus malware filters from
  https://malware-filter.gitlab.io.
