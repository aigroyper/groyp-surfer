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
        guard !enabled.isEmpty else { return "All lists are off, so the short list built into Parallax is used." }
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
