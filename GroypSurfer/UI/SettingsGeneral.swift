import SwiftUI

// MARK: - General

struct GeneralSettings: View {
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings

    var body: some View {
        DefaultBrowserSettings()
        SettingsCard(title: "Startup",
                     footer: "Reopens each window’s tabs and the pages you can go back to. Private windows are not saved. Takes effect on next launch.") {
            ToggleRow(title: "Reopen tabs from last time on launch", isOn: $settings.restoreTabsOnLaunch)
        }
        SettingsCard(title: "Downloads",
                     footer: "Files go to the Downloads folder in your home folder. Installers and scripts still ask before they are saved. To stop every download, see Settings ▸ Security.") {
            ToggleRow(title: "Ask where to save each file", isOn: $settings.askWhereToSaveDownloads,
                      detail: "Off saves each file straight to Downloads. A file with the same name is kept, and the new one gets a number.")
        }
        NotesSettings(store: store)
        RecordingSettings(store: store)
    }
}

struct DefaultBrowserSettings: View {
    @ObservedObject private var browser = DefaultBrowser.shared

    var body: some View {
        SettingsCard(title: "Default browser",
                     footer: "macOS asks before it changes which app opens web links. Groyp Surfer has to be the running app that registered for http and https.") {
            SettingsRow(title: browser.isDefault ? "Groyp Surfer is the default" : "Use Groyp Surfer for web links",
                        detail: browser.detail) {
                Button(browser.isDefault ? "Default" : "Set as Default") { browser.makeDefault() }
                    .buttonStyle(SettingsButtonStyle(kind: .primary))
                    .disabled(browser.isDefault)
            }
        }
        .onAppear { browser.refresh() }
    }
}

/// Sites where ads and trackers are allowed, with Remove, and a field to add one.
struct AdExceptionsRows: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Allowed sites")
                .font(theme.ui(TypeScale.footnote, .semibold))
                .foregroundStyle(theme.textSecondary)
            if settings.adBlockExceptions.isEmpty {
                Text("None. Ads and trackers are blocked everywhere.")
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textTertiary)
            }
            ForEach(settings.adBlockExceptions, id: \.self) { site in
                HStack {
                    Icon(.shieldOff, size: 13).foregroundStyle(theme.textTertiary)
                    Text(site).font(theme.dataMono(TypeScale.footnote)).foregroundStyle(theme.textSecondary)
                    Spacer()
                    Button("Remove") {
                        settings.blockAds(on: site)
                        store.reloadAfterAdRulesChange(site: site)
                    }
                    .buttonStyle(SettingsButtonStyle())
                }
            }
            HStack(spacing: 8) {
                TextField("example.com", text: $draft)
                    .textFieldStyle(.plain)
                    .font(theme.ui(TypeScale.footnote))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(theme.controlShape.fill(theme.window))
                    .overlay(theme.controlShape.strokeBorder(theme.strokeStrong))
                    .onSubmit(add)
                Button("Allow", action: add)
                    .buttonStyle(SettingsButtonStyle())
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
    }

    private func add() {
        guard let key = settings.allowAds(on: draft) else { return }
        draft = ""
        store.reloadAfterAdRulesChange(site: key)
    }
}
