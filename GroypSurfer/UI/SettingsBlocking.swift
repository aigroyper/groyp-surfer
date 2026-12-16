import SwiftUI

// MARK: - Ads and trackers: level, filter lists, social widgets

/// Standard or Aggressive, and hiding page elements. Inside the Ads and trackers card.
struct AdBlockLevelRows: View {
    @ObservedObject var settings: BrowserSettings

    var body: some View {
        SettingsRow(title: "Blocking level",
                    detail: settings.adBlockLevel == .standard
                        ? "Blocks ads and trackers that other sites put on a page."
                        : "Also blocks them when they come from the site you’re on. Some sites may not work.") {
            SegmentedChoice(options: AdBlockLevel.allCases, label: \.label, selection: $settings.adBlockLevel)
        }
        RowDivider()
        ToggleRow(title: "Hide ad boxes and clutter", isOn: $settings.cosmeticFiltering,
                  detail: "Hides the parts of a page the filter lists name, like empty ad boxes and cookie notices.")
    }
}

/// The filter lists, one switch each, with when they were last downloaded and Update lists now.
struct FilterListRows: View {
    @Environment(\.theme) private var theme
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var lists: FilterListStore = .shared
    @State private var expanded = false

    var body: some View {
        let enabled = Set(FilterListCatalog.enabled(settings.enabledFilterLists).map(\.id))
        SettingsRow(title: "Filter lists", detail: summary(enabled: enabled)) {
            HStack(spacing: 8) {
                Button(lists.downloading.isEmpty ? "Update Lists Now" : "Updating…") { lists.updateNow() }
                    .buttonStyle(SettingsButtonStyle())
                    .disabled(!lists.downloading.isEmpty || enabled.isEmpty)
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
                } label: {
                    Icon(expanded ? .chevronUp : .chevronDown, size: 13)
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "Hide filter lists" : "Show filter lists")
            }
        }
        if expanded {
            ForEach(FilterListCatalog.lists) { list in
                RowDivider()
                ToggleRow(title: list.title,
                          isOn: Binding(
                            get: { enabled.contains(list.id) },
                            set: { settings.enabledFilterLists = FilterListCatalog.setting(settings.enabledFilterLists, turning: list.id, on: $0) }),
                          detail: detail(for: list, on: enabled.contains(list.id)))
                    .padding(.leading, 12)
            }
        }
    }

    /// "8 lists on · 152,340 rules · Updated 2 hours ago", or what's happening instead.
    private func summary(enabled: Set<String>) -> String {
        guard !enabled.isEmpty else { return "All lists are off, so the short list built into Groyp Surfer is used." }
        var parts = ["\(enabled.count) of \(FilterListCatalog.lists.count) on"]
        switch lists.status {
        case .ready(let rules, _): parts.append("\(rules.formatted()) rules")
        case .preparing: parts.append("Preparing the rules…")
        case .failed(let message): parts.append(message)
        case .idle: break
        }
        if !lists.downloading.isEmpty {
            parts.append("Downloading…")
        } else if let updated = enabled.compactMap({ lists.states[$0]?.updated }).min() {
            parts.append("Updated " + Self.relative(updated))
        } else {
            parts.append("Not downloaded yet. The built-in list is used until they are.")
        }
        return parts.joined(separator: " · ")
    }

    private func detail(for list: FilterList, on: Bool) -> String {
        guard on else { return list.description }
        let state = lists.states[list.id]
        if lists.downloading.contains(list.id) { return list.description + " Downloading…" }
        if let error = state?.error {
            let kept = state?.updated.map { " Using the copy from \(Self.relative($0))." } ?? ""
            return list.description + " " + error + kept
        }
        var parts: [String] = []
        if let rules = state?.rules { parts.append("\(rules.formatted()) rules") }
        if let updated = state?.updated { parts.append("updated " + Self.relative(updated)) }
        return parts.isEmpty ? list.description : list.description + " " + parts.joined(separator: ", ").capitalizedFirst + "."
    }

    private static func relative(_ date: Date) -> String {
        if Date().timeIntervalSince(date) < 60 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

/// One switch per service for its sign-in buttons and embeds on other sites.
struct SocialBlockingRows: View {
    @ObservedObject var settings: BrowserSettings

    var body: some View {
        ToggleRow(title: "Block Google sign-in prompts", isOn: $settings.blockSocialGoogle,
                  detail: "“Sign in with Google” pop-ups and buttons on other sites. Google’s own sites are not affected.")
        RowDivider()
        ToggleRow(title: "Block Facebook widgets", isOn: $settings.blockSocialFacebook,
                  detail: "Like buttons, comment boxes and Facebook Login on other sites.")
        RowDivider()
        ToggleRow(title: "Block X embeds", isOn: $settings.blockSocialTwitter,
                  detail: "Embedded posts, timelines and share buttons on other sites.")
        RowDivider()
        ToggleRow(title: "Block LinkedIn widgets", isOn: $settings.blockSocialLinkedIn,
                  detail: "Share and follow buttons and embedded posts on other sites.")
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Which cookies a profile refuses (Settings ▸ Privacy ▸ Block cookies), as in Chromium.
enum CookieBlocking: String, CaseIterable, Identifiable {
    /// Every cookie, first-party included.
    case all
    /// Third-party cookies, through WebKit's tracking prevention (Safari's default).
    case crossSite
    case off

    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: "All"
        case .crossSite: "Cross-site"
        case .off: "Off"
        }
    }

    var detail: String {
        switch self {
        case .all: "No site can store cookies, so you can’t stay signed in anywhere. Cookies already saved stay until you clear them."
        case .crossSite: "Sites keep their own cookies; embedded content from other sites can’t track you with theirs. Trackers’ storage is also cut short."
        case .off: "Every site, embedded or not, may store cookies. Some older sign-in and embed flows need this."
        }
    }

    @MainActor static func of(_ settings: BrowserSettings) -> CookieBlocking {
        if settings.blockAllCookies { return .all }
        return settings.preventCrossSiteTracking ? .crossSite : .off
    }

    @MainActor func apply(to settings: BrowserSettings) {
        settings.blockAllCookies = self == .all
        settings.preventCrossSiteTracking = self != .off
    }
}

extension FingerprintingLevel {
    var detail: String {
        switch self {
        case .off: "Pages read this Mac’s real canvas, audio, screen size and fonts."
        case .standard: "Safari’s protection: canvas and audio readings get a little noise, pages see the window’s size instead of the screen’s, and only the fonts that come with macOS. Pages look the same."
        case .strict: "Standard, plus canvas, WebGL and audio readings come back blank and pages see two processor cores. Drawing, photo editing and audio sites may not work; allow them one by one from the privacy button."
        }
    }
}

/// The blocking cards at the top of Settings ▸ Privacy: the profile's defaults for trackers, ads,
/// fingerprinting, cookies and tracking links, with the sites that have their own.
struct BlockingSettings: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var sites: SiteSettingsStore

    var body: some View {
        Text("What this profile blocks on every site. Change it for one site from the privacy button right of the address. Changes apply when a page next loads.")
            .font(theme.ui(TypeScale.footnote))
            .foregroundStyle(theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

        SettingsCard(title: "Trackers and ads",
                     footer: "Blocks ads, ad pixels, analytics and session-recording servers on every site, and hides the empty boxes they leave. The filter lists come from their publishers and are checked about once a day, without cookies. Until they have downloaded, a short built-in list is used. Allow a site here or from the privacy button. YouTube, Prime Video and Rumble keep their own blockers. New settings apply to pages as they load.") {
            ToggleRow(title: "Block ads and trackers", isOn: $settings.blockTrackers)
            if settings.blockTrackers {
                RowDivider()
                AdBlockLevelRows(settings: settings)
                RowDivider()
                FilterListRows(settings: settings)
                RowDivider()
                SocialBlockingRows(settings: settings)
                RowDivider()
                AdExceptionsRows(store: store, settings: settings)
            }
            RowDivider()
            ToggleRow(title: "Block YouTube ads", isOn: $settings.blockYouTubeAds)
            RowDivider()
            ToggleRow(title: "Block Prime Video ads", isOn: $settings.blockPrimeVideoAds)
            RowDivider()
            ToggleRow(title: "Block Rumble ads", isOn: $settings.blockRumbleAds)
        }

        SettingsCard(title: "Fingerprinting",
                     footer: "Fingerprinting recognizes this Mac across sites from small differences in how it draws, plays sound and reports its hardware. Everything happens on this Mac; no lists are downloaded.") {
            SettingsRow(title: "Block fingerprinting", detail: settings.fingerprintingLevel.detail) {
                SegmentedChoice(options: FingerprintingLevel.allCases, label: \.label, selection: $settings.fingerprintingLevel)
            }
            let own = sites.fingerprintingOverrides.sorted { $0.key < $1.key }
            if !own.isEmpty {
                RowDivider()
                SiteExceptionList(title: "Sites with their own level", entries: own.map { ($0.key, $0.value.label) }) { host in
                    store.setFingerprinting(nil, host: host)
                }
            }
        }

        SettingsCard(title: "Cookies") {
            let blocking = Binding(get: { CookieBlocking.of(settings) }, set: { $0.apply(to: settings) })
            SettingsRow(title: "Block cookies", detail: blocking.wrappedValue.detail) {
                SegmentedChoice(options: CookieBlocking.allCases, label: \.label, selection: blocking)
            }
        }

        SettingsCard(title: "Cookie banners",
                     footer: "Works on the common consent platforms (OneTrust, Cookiebot, Didomi, Quantcast, TrustArc, Usercentrics, Sourcepoint and others) and on banners that say “Reject all” or “Only necessary” in most European languages. The rules are built in; nothing is downloaded.") {
            ToggleRow(title: "Reject cookie banners automatically", isOn: $settings.security.rejectCookieBanners,
                      detail: "Presses “Reject all” or “Only necessary” for you. A banner with no way to say no is hidden instead, without accepting. To answer a site’s banner yourself, turn this off and reload. Applies on the next load.")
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
    }
}

/// Settings ▸ Privacy ▸ Toolbar, the last card on the page.
struct PrivacyButtonSettings: View {
    @ObservedObject var settings: BrowserSettings

    var body: some View {
        SettingsCard(title: "Toolbar") {
            ToggleRow(title: "Show the privacy button", isOn: $settings.showShieldsButton,
                      detail: "A shield right of the address. Click it to change blocking for this site. The site information button left of the address has the same controls.")
            if settings.showShieldsButton {
                RowDivider()
                ToggleRow(title: "Show the number of blocked items on the privacy button", isOn: $settings.shieldsShowCount)
            }
        }
    }
}

/// Settings ▸ Security ▸ Scripts: JavaScript off everywhere, or for the sites listed.
struct ScriptsSettings: View {
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var sites: SiteSettingsStore

    var body: some View {
        SettingsCard(title: "Scripts",
                     footer: settings.blockScripts
                        ? "Most sites need scripts for menus, video and sign-in. Allow a site from the privacy button; it is listed here."
                        : "Sites listed here have scripts turned off. Turn them off for one site from the privacy button.") {
            ToggleRow(title: "Block scripts", isOn: $settings.blockScripts,
                      detail: "Pages run without JavaScript, except on sites you allow. Open pages reload.")
            let exceptions = sites.policies
                .filter { $0.value.javascript == (settings.blockScripts ? .allow : .deny) }
                .keys.sorted()
            if !exceptions.isEmpty {
                RowDivider()
                SiteExceptionList(title: settings.blockScripts ? "Allowed sites" : "Sites without scripts",
                                  entries: exceptions.map { ($0, nil) }) { host in
                    store.setJavaScript(!settings.blockScripts, host: host)
                }
            }
        }
    }
}

/// Sites with their own choice, each with a Reset button.
struct SiteExceptionList: View {
    @Environment(\.theme) private var theme
    let title: String
    let entries: [(String, String?)]
    let reset: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(theme.ui(TypeScale.footnote, .semibold))
                .foregroundStyle(theme.textSecondary)
            ForEach(entries, id: \.0) { entry in
                HStack {
                    Text(entry.0).font(theme.dataMono(TypeScale.footnote)).foregroundStyle(theme.textSecondary)
                    if let note = entry.1 {
                        Text(note).font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textTertiary)
                    }
                    Spacer()
                    Button("Reset") { reset(entry.0) }
                        .buttonStyle(SettingsButtonStyle())
                }
            }
        }
        .padding(16)
    }
}
