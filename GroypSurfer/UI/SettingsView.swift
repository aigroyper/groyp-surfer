import SwiftUI

/// The settings pages, in sidebar order. Raw values are kept stable: debug automation opens a page
/// by name (`settingspage:<name>`).
enum SettingsTab: String, CaseIterable, Identifiable {
    case general, appearance, newTab, search
    case privacy, security, sites, tor
    case autofill, assistant, performance
    case about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .newTab: "New Tab"
        case .search: "Search"
        case .privacy: "Privacy"
        case .security: "Security"
        case .sites: "Site settings"
        case .tor: "Tor"
        case .autofill: "Passwords and autofill"
        case .assistant: "Assistant"
        case .performance: "Performance"
        case .about: "About Groyp Surfer"
        }
    }
    var symbol: Lucide {
        switch self {
        case .general: .settings
        case .appearance: .palette
        case .newTab: .layoutGrid
        case .search: .search
        case .privacy: .eyeOff
        case .security: .shieldAlert
        case .sites: .slidersHorizontal
        case .tor: .layers
        case .autofill: .keyRound
        case .assistant: .sparkles
        case .performance: .gauge
        case .about: .info
        }
    }

    /// The sidebar's groups. Every page is in exactly one.
    enum Group: String, CaseIterable, Identifiable {
        case browser = "Browser"
        case protection = "Protection"
        case features = "Features"
        case about = "About"
        var id: String { rawValue }
        var tabs: [SettingsTab] { SettingsTab.allCases.filter { $0.group == self } }
    }

    /// Pages whose settings belong to one profile. Tor and About are the same in every profile.
    var isPerProfile: Bool { self != .tor && self != .about }

    var group: Group {
        switch self {
        case .general, .appearance, .newTab, .search: .browser
        case .privacy, .security, .sites, .tor: .protection
        case .autofill, .assistant, .performance: .features
        case .about: .about
        }
    }
}

/// Dialogs shown over the settings page (styled, in-window — no system sheets or alerts).
enum SettingsModal: Identifiable {
    case message(title: String, text: String)
    case confirm(id: String, title: String, text: String, confirm: String, perform: () -> Void)

    var id: String {
        switch self {
        case .message(let t, _): "message-\(t)"
        case .confirm(let id, _, _, _, _): "confirm-\(id)"
        }
    }
}

/// Settings, drawn inside the browser window over the page (cog button or ⌘,).
struct SettingsPage: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @State private var modal: SettingsModal?
    @Namespace private var sidebarMarker

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(theme.stroke).frame(width: 1)
            VStack(spacing: 0) {
                // Sibling of the scroll view, not an overlay on it. The page
                // scroll view is an AppKit view and takes clicks drawn over it,
                // so a floating close button there never fires.
                HStack {
                    Spacer(minLength: 0)
                    ChromeButton(symbol: .x, help: "Close Settings (Esc)") { store.hideSettings() }
                        .accessibilityLabel("Close Settings")
                }
                .padding(.top, 14)
                .padding(.trailing, 14)
                .padding(.bottom, 2)
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(store.settingsTab.title)
                                .font(theme.display(32))
                                .foregroundStyle(theme.text)
                                .accessibilityAddTraits(.isHeader)
                            if store.settingsTab.isPerProfile, let profiles = store.app?.profiles, profiles.profiles.count > 1 {
                                Text("Settings for the \(store.ownerProfile.label) profile. Tab restore, tab sleeping and the assistant setup apply to every profile.")
                                    .font(theme.ui(TypeScale.body))
                                    .foregroundStyle(theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        switch store.settingsTab {
                        case .general: GeneralSettings(store: store, settings: store.settings)
                        case .appearance: AppearanceSettings(store: store, settings: store.settings, modal: $modal)
                        case .newTab: NewTabSettings(settings: store.settings)
                        case .search: SearchSettings(settings: store.settings)
                        case .privacy: PrivacySettings(store: store, settings: store.settings, sites: store.siteSettings)
                        case .security: SecuritySettings(store: store, settings: store.settings)
                        case .sites: SiteSettingsPage(store: store, settings: store.settings, modal: $modal)
                        case .tor: TorSettingsPage()
                        case .autofill: AutofillSettings(store: store, settings: store.settings)
                        case .assistant: AssistantSettingsPage(store: store, settings: store.settings)
                        case .performance: PerformanceSettings(store: store, settings: store.settings)
                        case .about: AboutSettings(store: store)
                        }
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding(.horizontal, 48)
                    .padding(.top, 12)
                    .padding(.bottom, 48)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.automatic)
            }
        }
        .background(theme.window)
        .overlay { modalLayer }
        .background {
            // Esc closes the open dialog first, then the settings page.
            // Zero size so this control cannot sit over the close button.
            Button("") { if modal != nil { modal = nil } else { store.hideSettings() } }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .animation(.easeOut(duration: 0.14), value: modal?.id)
    }

    /// The settings sidebar, in the calm style of a chat app's sidebar: a title, then plain icon and
    /// label rows under quiet group names. The selected row has a raised fill and a thin accent marker
    /// that slides between rows.
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Settings")
                .font(theme.display(22))
                .foregroundStyle(theme.text)
                .padding(.horizontal, 12)
                .padding(.bottom, 18)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SettingsTab.Group.allCases) { group in
                        if group != .browser {
                            Text(group.rawValue)
                                .font(theme.ui(TypeScale.footnote))
                                .foregroundStyle(theme.textTertiary)
                                .padding(.horizontal, 12)
                                .padding(.top, 14)
                                .padding(.bottom, 4)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(group.tabs) { tab in
                            SidebarItem(tab: tab, isSelected: store.settingsTab == tab, marker: sidebarMarker) {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { store.settingsTab = tab }
                            }
                        }
                    }
                }
            }
            .scrollIndicators(.never)
        }
        .padding(.top, 28)
        .padding(.bottom, 16)
        .padding(.horizontal, 10)
        .frame(width: 236, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.chrome)
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    @ViewBuilder private var modalLayer: some View {
        if let modal {
            ZStack {
                Theme.scrim
                    .contentShape(Rectangle())
                    .onTapGesture { self.modal = nil }
                Group {
                    switch modal {
                    case .message(let title, let text):
                        ModalCard(title: title) {
                            Text(text).font(theme.ui(TypeScale.body)).foregroundStyle(theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Spacer()
                                Button("OK") { self.modal = nil }
                                    .buttonStyle(SettingsButtonStyle(kind: .primary))
                                    .keyboardShortcut(.defaultAction)
                            }
                        }
                    case .confirm(_, let title, let text, let confirm, let perform):
                        ModalCard(title: title) {
                            Text(text).font(theme.ui(TypeScale.body)).foregroundStyle(theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 8) {
                                Spacer()
                                Button("Cancel") { self.modal = nil }.buttonStyle(SettingsButtonStyle())
                                Button(confirm) {
                                    perform()
                                    self.modal = nil
                                }
                                .buttonStyle(SettingsButtonStyle(kind: .danger))
                            }
                        }
                    }
                }
            }
            .transition(.opacity)
        }
    }
}

struct SidebarItem: View {
    @Environment(\.theme) private var theme
    let tab: SettingsTab
    let isSelected: Bool
    /// Shared by the rows so the selection marker slides from row to row.
    var marker: Namespace.ID? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Icon(tab.symbol, size: 15)
                    .foregroundStyle(isSelected || hovering ? theme.text : theme.textSecondary)
                    .frame(width: 18)
                Text(tab.title)
                    .font(theme.ui(TypeScale.callout))
                    .foregroundStyle(isSelected || hovering ? theme.text : theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background {
                if isSelected {
                    theme.controlShape.fill(theme.surfaceRaised)
                } else if hovering {
                    theme.controlShape.fill(theme.surfaceRaised.opacity(0.55))
                }
            }
            .overlay(alignment: .leading) {
                if isSelected { selectionMarker }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var selectionMarker: some View {
        let bar = RoundedRectangle(cornerRadius: 1, style: .continuous)
            .fill(theme.glow)
            .frame(width: 2, height: 16)
            .shadow(color: theme.accentInk.opacity(0.5), radius: 4)
            .padding(.leading, 1)
        if let marker { bar.matchedGeometryEffect(id: "settings-sidebar-marker", in: marker) } else { bar }
    }
}
