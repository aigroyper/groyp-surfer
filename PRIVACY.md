# Privacy

Groyp Surfer has no servers of its own. The project collects nothing: no
telemetry, usage statistics, crash reports, accounts, sync, field trials or
"phone home" checks. It is built on ungoogled-chromium, which removes
Chromium's Google services, and Groyp Surfer adds a rule of its own: the
browser itself never contacts Google. (Websites you visit may of course load
Google content themselves; Shields blocks much of it.)

This page lists every host the browser contacts on its own, and the ones it
contacts only after you do something.

## Contacted without any action from you

All of these requests are made **without cookies or credentials**
(`credentials_mode = omit`), so the server cannot tie them to your browsing or
your accounts. They reveal only your IP address and that you run a browser
that uses these lists.

### Shields filter lists

About 5 seconds after startup, and then every hour, the browser checks its
filter lists; any list older than 24 hours is downloaded again (on failure it
retries an hour later). The lists that are on by default come from:

| Host | Lists |
|---|---|
| `easylist.to` | EasyList, EasyPrivacy |
| `ublockorigin.github.io` | uBlock filters, Privacy, Badware risks, Unbreak |
| `pgl.yoyo.org` | Peter Lowe's ad and tracking server list |
| `secure.fanboy.co.nz` | EasyList Cookie List |

Lists you turn on yourself in Settings › Shields can add `filters.adtidy.org`
(AdGuard lists), `malware-filter.gitlab.io` (URLhaus and phishing lists),
more lists from the hosts above, and any custom list address you add.

### Dangerous sites

About 20 seconds after startup and then every 12 hours, the browser downloads
two domain lists (phishing and malware) from `malware-filter.gitlab.io`. They
are used by **Block dangerous sites**, which is on by default and replaces
Google Safe Browsing. The check happens on your Mac: the addresses you visit
are never sent anywhere.

### New Tab shortcut art

The New Tab page shows artwork for **your own shortcuts only**. For each
shortcut site, the browser fetches that site's home page and its icon or
preview image (`og:image`, `apple-touch-icon`, `favicon.ico`), without cookies,
and caches the result in your profile. It refreshes the art after 14 days (or
3 days if nothing was found). No other site and no third-party service is
involved. With no shortcuts, nothing is fetched.

## Contacted only after you do something

- **Websites you visit**, of course, and whatever they load that Shields
  doesn't block.
- **Your search engine**, when you search from the address bar. The default is
  Perplexity (`www.perplexity.ai`); Brave Search, DuckDuckGo and Google are
  choices you can pick in Settings. The default engine has no search
  suggestion service, so nothing is sent while you type.
- **Grok panel**: clicking the Grok toolbar button loads `grok.com` (and,
  to sign in, `x.ai` / `x.com`) in a side panel, using your profile's cookies
  like any other tab.
- **AI assistant column**: when you send a message, the CLI you chose sends
  your message and the page content it reads (text and, when needed,
  screenshots) to its provider: Anthropic for Claude Code, xAI for Grok, OpenAI
  for Codex, Cursor for the Cursor CLI. Those requests are made by the CLI under
  your own account and the provider's privacy policy, not by Groyp Surfer.
  A **local model server** (Ollama, LM Studio, llama.cpp on `127.0.0.1` or
  `localhost`) keeps everything on your Mac; the assistant refuses non-local
  addresses for it. **Tab watches** you start re-read the watched tab on a
  timer and send it to the model you chose.
- **Assistant web searches**: when the assistant searches the web it opens
  DuckDuckGo in a tab. It no longer falls back to Google.
- **Private windows with Tor**: the bundled `tor` program starts only when you
  open a Tor window. It connects to the Tor network (directory authorities and
  relays), or, if you turn on bridges, to obfs4, Snowflake or meek bridges or
  the bridges you enter (the Conjure transport registers through
  `registration.refraction.network`).
- **Site Map**: when you open it, it fetches the current site's `robots.txt`
  and sitemaps, and, if you start a scan, a few pages of that site, all
  without cookies.
- **Extensions** you install from files may make their own requests.

## Stored on your Mac

Profiles, history, cookies, passwords and settings stay in
`~/Library/Application Support/Groyp Surfer`. Notes are plain Markdown
files in your Documents folder. Saved passwords and cookies are encrypted with a
key in your macOS Keychain. The assistant's settings and logs are stored under
the same Application Support folder (`Assistant/`).

## Questions

Open an issue at https://github.com/aigroyper/groyp-surfer/issues, or report
a privacy-related security problem privately as described in
[SECURITY.md](SECURITY.md).
