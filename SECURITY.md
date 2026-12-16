# Security

Groyp Surfer is a local macOS browser. There is no Groyp Surfer account and no Groyp Surfer server. Pages run in WebKit. This note says what WebKit already does, what Groyp Surfer adds, and what is still absent. It is not a claim that Groyp Surfer is safer than Safari or Chrome.

## What WebKit does

The app is sandboxed. Web content runs in WebKit's processes. Same-origin checks and TLS certificate validation are WebKit's. Groyp Surfer does not add a way to continue past a certificate error. Cookies and other site data stay in the website data store for that window's profile (Personal, Work, or a throwaway Private store).

## What Groyp Surfer adds

- `javascript:` navigations are cancelled, including ones a page starts. The address bar rejects them too.
- A public `http` load that a page starts is upgraded to `https`. An address you type as `http://` stays. `localhost`, `*.localhost`, `*.local`, and IP addresses stay. Settings can mark one host Allow HTTP.
- A host that mixes writing systems in one label is shown as punycode in the address bar. Other single-script names stay in Unicode.
- A short list built into the app blocks common third-party tracker hosts. It is not downloaded. Settings can turn it off. YouTube and Prime Video ad blocking are separate switches. (Builds before November 2026 shipped a tracker list WebKit could not compile, so it was silently off.)
- A host label made only of Cyrillic, Greek or Armenian letters that look Latin (`аррӏе.com`) is shown as punycode, like a mixed-script label.
- Favicons and saved or copied images are fetched with a cookie-less session and decoded with size limits. A public page cannot make the app fetch a favicon from this machine or the local network. Saved images get a sanitized name, quarantine, and the same second confirm as other risky files.
- `utm_*` and a few click ids are removed from address-bar loads and from main-frame navigations.
- A finished download is marked with the macOS quarantine attribute. The source host is stored on the file, because a sandboxed write does not get to keep a custom host inside the quarantine string. Disk images, installers, apps, scripts, and saved web pages ask a second time. Cancel is the default. Groyp Surfer does not open the file.
- Saved passwords are kept the way Chrome and Brave keep them on the Mac: one random 256-bit key in the login keychain (service "Groyp Surfer Password Key", the app's only keychain item), and per profile a file in the app's container encrypted with AES-GCM (`passwords-<profile>.enc`, mode 0600, written atomically). The whole file is encrypted, so sites and usernames are hidden too, and a file copied to another profile does not open. The key is read the first time passwords are used, not at launch. If the key can't be read (the keychain prompt was denied) or is missing while a file exists, the file is left untouched, the passwords are shown as locked with *Try Again*, and no new key is made; a file that doesn't open with the key is renamed `.locked-<date>`, never overwritten. Older builds' per-login keychain items, and the assistant's "Parallax Assistant" item, are moved into the encrypted files once and deleted only after the new file reads back. Clearing browsing data, clear-on-quit and forgetting a site never touch saved passwords; deleting a profile deletes its file. Showing, copying, editing or exporting one asks for Touch ID or the Mac password. The page script runs in its own content world (main frame and same-origin frames), counts only trusted input, and its messages are dropped unless the claimed origin is the sending frame's. Nothing fills without the person's choice; an HTTPS login never fills an HTTP page; private windows never save; Tor windows never save or fill; the assistant can't read or fill logins. A page that shows a password field is not written into the saved session. A leftover vault file and its keychain key are deleted on launch.
- The assistant column runs Grok Build or Claude Code on this Mac, or talks to a model server on a loopback address. The two CLIs send what you write, and any tab you share, to xAI or Anthropic; the column's header says which. No page content goes out unless you share the tab. Each CLI is limited to the Groyp Surfer tools by an allow-list, and a turn stops if the CLI reports any other tool. Tools that read or change a page ask first, and the sheet names the backend. *Always allow* is per site, per kind (read or act) and per profile. The column's bridge has its own token, separate from the terminal listener's. `eval` is refused. Pause refuses every tool. There is no Cloudflare tunnel. A grok.com tab is a normal website and does not receive those tools.
- The helper that runs the CLIs is started through an Application Scripts hook outside the App Sandbox, so the sandbox does not contain the assistant path. Update from Source builds this checkout, including uncommitted changes.
- A loopback listener remains for a local terminal client. It uses the same permission gate. The `network.server` entitlement stays so that listener can bind to `127.0.0.1`.
- Settings can clear site data for one host or for the current profile.

## What is absent

- No Groyp Surfer account, profile login, or backend.
- No cloud safe-browsing list and no live blocklist download.
- No Developer ID notarization. Builds are ad-hoc signed.
- No independent security audit.
- No web push and no passkey UI of Groyp Surfer's own. Geolocation is available and asks per site.
- Audible autoplay stays on.

Safari and Chrome have larger review programs and OS services that Groyp Surfer does not ship. Use this list to see the actual boundary.
