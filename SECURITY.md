# Security

Parallax is a local macOS browser. There is no Parallax account and no Parallax server. Pages run in WebKit. This note says what WebKit already does, what Parallax adds, and what is still absent. It is not a claim that Parallax is safer than Safari or Chrome.

## What WebKit does

The app is sandboxed. Web content runs in WebKit's processes. Same-origin checks and TLS certificate validation are WebKit's. Parallax does not add a way to continue past a certificate error. Cookies and other site data stay in the website data store for that window's profile (Personal, Work, or a throwaway Private store).

## What Parallax adds

- `javascript:` navigations are cancelled, including ones a page starts. The address bar rejects them too.
- A public `http` load that a page starts is upgraded to `https`. An address you type as `http://` stays. `localhost`, `*.localhost`, `*.local`, and IP addresses stay. Settings can mark one host Allow HTTP.
- A host that mixes writing systems in one label is shown as punycode in the address bar. A single-script name stays in Unicode.
- A short list built into the app blocks common third-party tracker hosts. It is not downloaded. Settings can turn it off. YouTube and Prime Video ad blocking are separate switches.
- `utm_*` and a few click ids are removed from address-bar loads and from main-frame navigations.
- A finished download is marked with the macOS quarantine attribute. The source host is stored on the file, because a sandboxed write does not get to keep a custom host inside the quarantine string. Disk images, installers, apps, scripts, and saved web pages ask a second time. Cancel is the default. Parallax does not open the file.
- Passwords are AES-256-GCM in the sandbox. The key is in the login keychain, this device only, and is not marked for iCloud sync. Personal and Work do not fill each other's logins. Private windows do not save or fill. A page that focused a login field is not written into the saved session.
- The assistant column talks to Grok Build or Claude Code on this Mac. Tools that read or change a page ask first. `eval` is refused. Pause refuses every tool. There is no Cloudflare tunnel. A grok.com tab is a normal website and does not receive those tools.
- A loopback listener remains for a local terminal client. It uses the same permission gate. The `network.server` entitlement stays so that listener can bind to `127.0.0.1`.
- Settings can clear site data for one host or for the current profile. That does not delete the password vault.

## What is absent

- No Parallax account, profile login, or backend.
- No cloud safe-browsing list and no live blocklist download.
- No Developer ID notarization. Builds are ad-hoc signed.
- No independent security audit.
- No geolocation, push, or passkey UI.
- Audible autoplay stays on.

Safari and Chrome have larger review programs and OS services that Parallax does not ship. Use this list to see the actual boundary.
