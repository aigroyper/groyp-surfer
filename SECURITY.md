# Security policy

## Reporting a vulnerability

Please report security problems **privately** through GitHub's private
vulnerability reporting:

https://github.com/aigroyper/groyp-surfer/security/advisories/new

Do not open a public issue for a security problem. Include the Groyp Surfer
version (Settings › About), your macOS version, steps to reproduce, and what
an attacker could do. You will get an answer in the advisory thread; please
give us a reasonable time to ship a fix before disclosing.

What belongs here:

- bugs in Groyp Surfer's own code: Shields, the AI assistant column and its
  bridge, Tor windows, Notes, Site Map, the New Tab page, settings pages and
  the other changes in `patches/` and `src/`;
- ways for a web page to control the AI assistant (prompt injection that
  leads to actions the user did not approve), or to reach `chrome://` pages
  or local files through it;
- privacy leaks, such as the browser contacting a host that
  [PRIVACY.md](PRIVACY.md) does not list, or Tor windows leaking traffic
  outside Tor.

Vulnerabilities in Chromium itself should go to the Chromium project
(https://www.chromium.org/Home/chromium-security/reporting-security-bugs/),
and problems in ungoogled-chromium's patches to that project. Tell us too if
you think Groyp Surfer is affected in a different way.

## Supported versions

Only the **latest release** on the
[Releases page](https://github.com/aigroyper/groyp-surfer/releases) is
supported. Fixes are not backported to older releases.

## How security updates work

Please read this before relying on Groyp Surfer:

- Groyp Surfer is a small volunteer project, not a vendor with a security
  team. Builds track **ungoogled-chromium releases**, which follow Chromium's
  stable releases. Chromium's security fixes reach Groyp Surfer only when a new
  Groyp Surfer release is built on a newer ungoogled-chromium, so there is
  usually a delay after Google ships a fix in Chrome, and it can be longer.
- There is **no automatic updater** yet. You have to download and install new
  releases yourself; watch the repository's releases to be told about them.
- There is **no Google Safe Browsing**. Phishing and malware protection comes
  from public blocklists (see PRIVACY.md), which cover less than Safe Browsing.
- Releases are ad-hoc signed and not notarized by Apple.

If you need the fastest possible security updates, use a browser that updates
itself, such as Chrome, Brave or Firefox.
