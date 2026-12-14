// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CHROME_BROWSER_PARALLAX_TOR_TOR_WINDOW_H_
#define CHROME_BROWSER_PARALLAX_TOR_TOR_WINDOW_H_

namespace content {
class NavigationThrottleRegistry;
}

class Profile;

namespace parallax::tor {

// File > New Private Window with Tor (⌥⌘N), as in Brave. Opens a private
// window whose every connection goes through Tor. Its pages share one
// off-the-record profile, separate from the normal private windows, that
// forgets everything when the last Tor window closes.
//
// Until Tor has connected, the profile's proxy points at a closed local port,
// so nothing can reach the network around Tor; the window shows Tor's
// progress and opens the New Tab page once Tor is ready.
void OpenTorWindow(Profile* profile);

// Whether |profile| is a Tor window's profile.
bool IsTorProfile(const Profile* profile);

// In Tor windows: follows a site's Onion-Location header to its .onion
// address when Settings says so.
void MaybeAddOnionLocationThrottle(
    content::NavigationThrottleRegistry& registry);

}  // namespace parallax::tor

#endif  // CHROME_BROWSER_PARALLAX_TOR_TOR_WINDOW_H_
