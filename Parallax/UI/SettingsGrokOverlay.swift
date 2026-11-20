import SwiftUI
import AppKit

/// Settings ▸ General: the Grok overlay's shortcut and its saved bots and chats.
struct GrokOverlaySettings: View {
    @ObservedObject var prefs: GrokOverlayPrefs = .shared
    @State private var recording = false

    var body: some View {
        SettingsCard(title: "Grok",
                     footer: "The Grok button and its shortcut open a Grok column beside the page in the Parallax window you're in, left of the assistant column when that's open. It shows grok.com in your default profile, signed in as in a tab, so your companions, bots, chats and voice mode are all there. grok.com may use the microphone there without asking (unless Advanced security measures blocks it); a voice chat keeps going while the column is hidden, until you end it. Esc hides it. Right-click the button for saved bots, a new chat, or to add the page's link. It opens on the last chat you had. Drag its left edge to resize it.") {
            ToggleRow(title: "Open Grok with a shortcut", isOn: $prefs.enabled)
            RowDivider()
            SettingsRow(title: "Shortcut", detail: recording ? "Press the keys, with ⌘, ⌥ or ⌃. Esc cancels." : "Works while a Parallax window is in front.") {
                HStack(spacing: 8) {
                    HotKeyRecorder(hotKey: $prefs.hotKey, recording: $recording)
                    if prefs.hotKey != .standard {
                        Button("Reset") { prefs.hotKey = .standard }
                    }
                }
            }
            .disabled(!prefs.enabled)
            RowDivider()
            SettingsRow(title: "Open the Grok column now") {
                Button("Open") { GrokOverlay.shared.toggle(in: nil) }
            }
            RowDivider()
            if prefs.bots.isEmpty {
                EmptyRow(text: "No saved bots yet. Right-click the Grok button in the toolbar and choose Save This Chat.")
            } else {
                ForEach(prefs.bots) { bot in
                    BotRow(bot: bot, prefs: prefs)
                    if bot.id != prefs.bots.last?.id { RowDivider() }
                }
            }
        }
    }

    private struct BotRow: View {
        @Environment(\.theme) private var theme
        let bot: GrokBot
        @ObservedObject var prefs: GrokOverlayPrefs
        @State private var name: String

        init(bot: GrokBot, prefs: GrokOverlayPrefs) {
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

/// Click, then press a shortcut. The overlay's own shortcut is off while recording, so pressing it
/// again records it instead of opening the overlay.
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
        GrokOverlay.shared.pauseHotKey(true)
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
        if recording { GrokOverlay.shared.pauseHotKey(false) }
        recording = false
    }
}
