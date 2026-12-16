import SwiftUI

/// Settings ▸ Tor.
struct TorSettingsPage: View {
    var body: some View {
        TorSettingsCard()
    }
}

/// Settings ▸ Tor: how Tor windows reach the Tor network, and whether they are connected.
/// These settings are app-wide (`TorSettings`): every Tor window shares one Tor.
struct TorSettingsCard: View {
    @Environment(\.theme) private var theme
    @ObservedObject private var settings = TorSettings.shared
    @ObservedObject private var tor = TorLauncher.shared
    /// The custom lines being edited. They apply when saved, so tor isn't restarted on every key.
    @State private var draft = ""

    var body: some View {
        SettingsCard(title: "Tor",
                     footer: "New Private Window with Tor (⌥⇧⌘N) sends every page through the Tor network, so sites see a Tor relay instead of your address, and onion sites open. Bridges help where Tor is blocked or watched: obfs4 disguises the connection, Snowflake goes through volunteers’ browsers, and meek goes through a large cloud service. Custom takes bridge lines from bridges.torproject.org, one per line. Changing bridges reconnects Tor.") {
            SettingsRow(title: "Status", detail: TorStatusText.line(for: tor.state)) {
                HStack(spacing: 8) {
                    switch tor.state {
                    case .ready, .starting:
                        Button("Reconnect") { tor.restart() }
                            .buttonStyle(SettingsButtonStyle())
                    case .failed:
                        Button("Retry") { tor.restart() }
                            .buttonStyle(SettingsButtonStyle())
                    case .stopped:
                        EmptyView()
                    }
                }
                .disabled(!TorLauncher.isAvailable)
            }
            RowDivider()
            SettingsRow(title: "Bridges") {
                Picker("", selection: $settings.bridges) {
                    ForEach(TorBridgeMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            if settings.bridges == .custom {
                RowDivider()
                VStack(alignment: .leading, spacing: 10) {
                    TextEditor(text: $draft)
                        .font(theme.dataMono(TypeScale.footnote))
                        .foregroundStyle(theme.text)
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .frame(height: 120)
                        .clipped()
                        .background(theme.controlShape.fill(theme.window))
                        .overlay(theme.controlShape.strokeBorder(theme.strokeStrong))
                        .accessibilityLabel("Bridge lines")
                    HStack {
                        Text(bridgeCount)
                            .font(theme.ui(TypeScale.footnote))
                            .foregroundStyle(theme.textTertiary)
                        Spacer()
                        Button("Use These Bridges") {
                            settings.customBridges = draft
                            if tor.state != .stopped { tor.restart() }
                        }
                        .buttonStyle(SettingsButtonStyle())
                        .disabled(draft == settings.customBridges || TorConfig.parseCustomBridges(draft).isEmpty)
                    }
                }
                .padding(16)
            }
            RowDivider()
            SettingsRow(title: "Search engine in Tor windows",
                        detail: "Some engines block or challenge Tor. DuckDuckGo is reached at its onion address, so searches stay inside Tor.") {
                Picker("", selection: $settings.searchEngine) {
                    ForEach(SearchEngine.allCases) { engine in
                        Text(engine.label).tag(engine)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            if !TorLauncher.isAvailable {
                RowDivider()
                EmptyRow(text: "This copy of Groyp Surfer was built without Tor. scripts/bundle-tor.sh adds it at build time.")
            }
        }
        .onAppear { draft = settings.customBridges }
    }

    private var bridgeCount: String {
        let count = TorConfig.parseCustomBridges(draft).count
        return count == 1 ? "1 bridge" : "\(count) bridges"
    }
}
