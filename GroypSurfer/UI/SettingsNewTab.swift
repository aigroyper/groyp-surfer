import SwiftUI

// MARK: - New Tab

struct NewTabSettings: View {
    @Environment(\.theme) private var theme
    @ObservedObject var settings: BrowserSettings
    @State private var newTitle = ""
    @State private var newAddress = ""
    @State private var addFailed = false

    private var atLimit: Bool { settings.startShortcuts.count >= StartShortcut.maxCount }

    var body: some View {
        SettingsCard(title: "On the page", footer: "Anything switched off leaves the page entirely. With everything off, a new tab is a blank page.") {
            ToggleRow(title: "Search box", isOn: $settings.showStartSearch,
                      detail: "Type an address or a search, as in the address bar.")
            RowDivider()
            ToggleRow(title: "Shortcuts", isOn: $settings.showStartShortcuts,
                      detail: "Tiles for the sites you open most.")
            RowDivider()
            ToggleRow(title: "Recent pages", isOn: $settings.showStartRecents,
                      detail: "The last few pages from your history. Never in private or Tor windows.")
            RowDivider()
            ToggleRow(title: "Time", isOn: $settings.showStartClock,
                      detail: "The time, large, above everything else.")
            RowDivider()
            SettingsRow(title: "Shortcut size") {
                SegmentedChoice(options: ShortcutSize.allCases, label: \.label, selection: $settings.shortcutSize)
            }
            .opacity(settings.showStartShortcuts ? 1 : 0.45)
            .disabled(!settings.showStartShortcuts)
        }

        SettingsCard(title: "Search box") {
            ToggleRow(title: "Ask assistant switch", isOn: $settings.showAssistantPrompt,
                      detail: "A switch in the search box. While it’s on, Return sends what you typed to the assistant instead of searching.")
        }
        .opacity(settings.showStartSearch ? 1 : 0.45)
        .disabled(!settings.showStartSearch)

        SettingsCard(title: "Shortcuts",
                     footer: "Site icons come from each site itself, asked without cookies. Groyp Surfer keeps them on this Mac and checks again every two weeks. Off, tiles show the site’s initial.") {
            ToggleRow(title: "Site icons", isOn: $settings.showSiteArt)
            RowDivider()
            if settings.startShortcuts.isEmpty {
                EmptyRow(text: "No shortcuts. Add one below or from the New Tab page.")
            }
            ForEach(Array(settings.startShortcuts.enumerated()), id: \.element.id) { index, s in
                if index > 0 { RowDivider() }
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.title).font(theme.ui(TypeScale.callout)).foregroundStyle(theme.text)
                        Text(s.url.absoluteString).font(theme.ui(TypeScale.caption)).foregroundStyle(theme.textTertiary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 12)
                    ChromeButton(symbol: .arrowLeft, help: "Move earlier", isEnabled: index > 0, size: 26) {
                        settings.moveShortcut(id: s.id, by: -1)
                    }
                    ChromeButton(symbol: .arrowRight, help: "Move later",
                                 isEnabled: index < settings.startShortcuts.count - 1, size: 26) {
                        settings.moveShortcut(id: s.id, by: 1)
                    }
                    ChromeButton(symbol: .trash, help: "Remove \(s.title)", size: 26) { settings.removeShortcut(id: s.id) }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
        }

        SettingsCard(title: "Add a shortcut") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    SettingsField(placeholder: "Name (optional)", text: $newTitle, onSubmit: add)
                        .frame(width: 180)
                    SettingsField(placeholder: "example.com", text: $newAddress, mono: true, onSubmit: add)
                    Button("Add", action: add)
                        .buttonStyle(SettingsButtonStyle(kind: .primary))
                        .disabled(atLimit || newAddress.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if addFailed {
                    Text("Enter a web address like example.com or https://example.com.")
                        .font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.danger)
                } else if atLimit {
                    Text("That’s the most shortcuts the page holds. Remove one to add another.")
                        .font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textTertiary)
                }
            }
            .padding(16)
            .onChange(of: newAddress) { addFailed = false }
        }
    }

    private func add() {
        guard !atLimit else { return }
        if settings.addShortcut(title: newTitle, address: newAddress) {
            newTitle = ""; newAddress = ""; addFailed = false
        } else {
            addFailed = true
        }
    }
}
