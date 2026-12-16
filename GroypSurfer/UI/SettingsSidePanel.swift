import SwiftUI
import AppKit

/// Settings ▸ Assistant: the side panel's website, its toolbar button, its shortcut and its saved pages.
struct SidePanelSettings: View {
    @Environment(\.theme) private var theme
    @ObservedObject var prefs: SidePanelPrefs = .shared
    @State private var recording = false
    @State private var siteDraft = ""
    @State private var siteProblem = false

    var body: some View {
        SettingsCard(title: "Side panel",
                     footer: "The side panel button and its shortcut open a website in a column beside the page in the window you're in, left of the assistant column when that's open. It uses your default profile, signed in as in a tab, so the site's chats and voice mode are there. That site may use the microphone without asking (unless Advanced security measures blocks it); a voice chat keeps going while the panel is hidden, until you end it. Pages of the same site and sign-in pages stay in the panel; links to other sites open in a tab. Esc hides it. Right-click the button for saved pages or to add the page's link. It opens on the last page you had. Drag its left edge to resize it.") {
            SettingsRow(title: "Website", detail: siteProblem ? "Type a web address, such as chatgpt.com or https://grok.com." : "Shows as \(prefs.siteLabel) on the button.") {
                HStack(spacing: 8) {
                    SettingsField(placeholder: SidePanelSite.defaultURL.absoluteString, text: $siteDraft, mono: true, onSubmit: applySite)
                        .frame(width: 230)
                    Button("Set", action: applySite)
                        .buttonStyle(SettingsButtonStyle())
                        .disabled(SidePanelSite.url(from: siteDraft) == nil || SidePanelSite.url(from: siteDraft) == prefs.siteURL)
                    if prefs.siteURL != SidePanelSite.defaultURL {
                        Button("Reset") { prefs.setSite(SidePanelSite.defaultURL.absoluteString) }
                            .buttonStyle(SettingsButtonStyle())
                    }
                }
            }
            RowDivider()
            ToggleRow(title: "Show the side panel button in the toolbar", isOn: $prefs.showButton)
            RowDivider()
            ToggleRow(title: "Open the side panel with a shortcut", isOn: $prefs.enabled)
            RowDivider()
            SettingsRow(title: "Shortcut", detail: recording ? "Press the keys, with ⌘, ⌥ or ⌃. Esc cancels." : "Works while one of the app's windows is in front.") {
                HStack(spacing: 8) {
                    HotKeyRecorder(hotKey: $prefs.hotKey, recording: $recording)
                    if prefs.hotKey != .standard {
                        Button("Reset") { prefs.hotKey = .standard }
                    }
                }
            }
            .disabled(!prefs.enabled)
            RowDivider()
            SettingsRow(title: "Open the side panel now") {
                Button("Open") { SidePanel.shared.toggle(in: nil) }
            }
            RowDivider()
            if prefs.bots.isEmpty {
                EmptyRow(text: "No saved pages yet. Right-click the side panel button in the toolbar and choose Save This Page.")
            } else {
                ForEach(prefs.bots) { bot in
                    BotRow(bot: bot, prefs: prefs)
                    if bot.id != prefs.bots.last?.id { RowDivider() }
                }
            }
        }
        .onAppear { siteDraft = prefs.siteURL.absoluteString }
        .onChange(of: prefs.siteURL) { _, url in siteDraft = url.absoluteString }
        .onChange(of: siteDraft) { _, _ in siteProblem = false }
    }

    private func applySite() {
        siteProblem = !prefs.setSite(siteDraft)
        if !siteProblem { siteDraft = prefs.siteURL.absoluteString }
    }

    private struct BotRow: View {
        @Environment(\.theme) private var theme
        let bot: SidePanelPage
        @ObservedObject var prefs: SidePanelPrefs
        @State private var name: String

        init(bot: SidePanelPage, prefs: SidePanelPrefs) {
            self.bot = bot
            self.prefs = prefs
            _name = State(initialValue: bot.name)
        }

        var body: some View {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    TextField("Name", text: $name)
                        .textFieldStyle(.plain)
                        .font(theme.ui(TypeScale.callout))
                        .foregroundStyle(theme.text)
                        .onSubmit { prefs.rename(bot, to: name) }
                    Text(bot.url.absoluteString)
                        .font(theme.ui(TypeScale.footnote))
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 12)
                Button { prefs.remove(bot) } label: { Icon(.trash, size: 14) }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.textSecondary)
                    .help("Remove from the list")
                    .accessibilityLabel("Remove \(bot.name)")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .onChange(of: name) { _, value in prefs.rename(bot, to: value) }
        }
    }
}

/// Click, then press a shortcut. The panel's own shortcut is off while recording, so pressing it
/// again records it instead of opening the panel.
private struct HotKeyRecorder: View {
    @Environment(\.theme) private var theme
    @Binding var hotKey: OverlayHotKey
    @Binding var recording: Bool
    @State private var monitor: Any?

    var body: some View {
        Button { recording ? stop() : start() } label: {
            Text(recording ? "Type shortcut…" : hotKey.label)
                .font(theme.ui(TypeScale.body, .medium))
                .frame(minWidth: 96)
        }
        .onDisappear { stop() }
        .accessibilityLabel("Shortcut \(hotKey.label). Click to change.")
    }

    private func start() {
        recording = true
        SidePanel.shared.pauseHotKey(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stop()
                return nil
            }
            if let key = OverlayHotKey.from(keyCode: event.keyCode, flags: event.modifierFlags,
                                            characters: event.charactersIgnoringModifiers) {
                hotKey = key
                stop()
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { SidePanel.shared.pauseHotKey(false) }
        recording = false
    }
}
