import SwiftUI

/// Settings ▸ Privacy: tracking prevention, Global Privacy Control, autoplay, clearing data.
struct PrivacySettings: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @Binding var modal: SettingsModal?

    var body: some View {
        SettingsCard(title: "Clear browsing data",
                     footer: "Removes history, cookies, cache or the download list for a time range in this profile.") {
            SettingsRow(title: "Clear browsing data", detail: "⇧⌘⌫") {
                Button("Clear…") { store.showClearBrowsingData() }
                    .buttonStyle(SettingsButtonStyle())
            }
        }
        SettingsCard(title: "Tracking",
                     footer: "Prevent cross-site tracking is WebKit’s tracking prevention, the same switch as in Safari. It blocks third-party cookies and limits how long trackers can keep data. Turning it off allows third-party cookies, which some older sign-in and embed flows need. Global Privacy Control tells sites you don’t want your data sold or shared. It is honored as a legal opt-out in some places. Pages see it on their next load.") {
            ToggleRow(title: "Prevent cross-site tracking (blocks third-party cookies)", isOn: $settings.preventCrossSiteTracking)
            RowDivider()
            ToggleRow(title: "Send Global Privacy Control", isOn: $settings.sendGlobalPrivacyControl)
            RowDivider()
            ToggleRow(title: "Protect against fingerprinting", isOn: $settings.protectFingerprinting,
                      detail: "Safari’s fingerprinting protection. Sites get slightly altered canvas and audio readings, the window’s size instead of the screen’s, and only the fonts that come with macOS, so they can’t recognize this Mac across sites. Pages look the same. Applies on the next load.")
            RowDivider()
            SettingsRow(title: "Always use secure connections", detail: "Addresses are upgraded to HTTPS. A site you allow on HTTP is listed under Sites.") {
                Text("On").font(theme.ui(TypeScale.footnote, .semibold)).foregroundStyle(theme.textSecondary)
            }
        }
        SettingsCard(title: "Link cleaning",
                     footer: "Applies to pages you open from another site, the address bar, a bookmark or another app. A site’s links to its own pages are left as they are. Nothing is cleaned on a site you allowed ads and trackers on, so allowing a site that breaks fixes it.") {
            ToggleRow(title: "Remove tracking from addresses", isOn: $settings.stripTrackingParams,
                      detail: "Drops click ids such as fbclid, gclid and msclkid, and campaign tags (utm_), which tell a site who followed a link. The rest of the address stays as it is.")
            RowDivider()
            ToggleRow(title: "Skip tracking redirects", isOn: $settings.debounceRedirects,
                      detail: "Goes straight to the page a Google, Facebook, Instagram, Reddit, YouTube, Outlook or affiliate link leads to, so the redirect can’t log the click.")
            RowDivider()
            ToggleRow(title: "Open the original page instead of AMP", isOn: $settings.deAmp,
                      detail: "Google AMP links, and AMP pages that name their original, open on the publisher’s own site.")
        }
        SettingsCard(title: "Media",
                     footer: "When autoplay is blocked, sites can still play muted video on their own, but sound waits until you click. Allow or block a single site from the site info button in the address bar.") {
            ToggleRow(title: "Block autoplay with sound", isOn: $settings.blockAutoplaySound)
            RowDivider()
            ToggleRow(title: "Automatic picture in picture", isOn: $settings.autoPictureInPicture,
                      detail: "A video playing with sound floats in its own window when you switch to another tab, and goes back into the page when you return to it. ⌃⌘P floats or closes it any time.")
            RowDivider()
            ToggleRow(title: "Pop out live chat with the video", isOn: $settings.popOutLiveChat,
                      detail: "When a live stream on X, YouTube, Rumble, Kick or Twitch floats, its chat opens in a small window you can move and resize. ⌃⌘C opens or closes it any time.")
        }
        SettingsCard(title: "Secure DNS",
                     footer: "WebKit looks up addresses through macOS, so Parallax can’t pick its own DNS server the way Chrome does. To encrypt lookups for every app, install an encrypted DNS profile from your DNS provider (Cloudflare, NextDNS, Quad9) or turn on iCloud Private Relay.") {
            SettingsRow(title: "Uses the Mac’s DNS settings") {
                Button("Open Network Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(SettingsButtonStyle())
            }
        }
        TorSettingsCard()
    }
}
