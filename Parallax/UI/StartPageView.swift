import SwiftUI
import AppKit

/// The local new-tab page: an optional assistant prompt and the user's shortcut tiles
/// (Settings ▸ New Tab). Rendered natively, no web content.
struct StartPageView: View {
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @State private var prompt = ""
    @State private var keyMonitor: Any?
    @FocusState private var promptFocused: Bool

    var body: some View {
        ZStack {
            background
            VStack(spacing: 0) {
                wordmark
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 18)
                    .padding(.leading, 28)
                GeometryReader { geo in
                    ScrollView {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            if settings.showAssistantPrompt {
                                promptField
                                    .frame(maxWidth: 640)
                                    .padding(.horizontal, 32)
                                Text("Opens in the assistant column · Press ⌘L to use the address bar")
                                    .font(.ui(TypeScale.footnote))
                                    .foregroundStyle(Theme.textTertiary)
                                    .padding(.top, 12)
                            } else {
                                Text("Press ⌘L to search or enter an address")
                                    .font(.ui(TypeScale.footnote))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                            if !settings.startShortcuts.isEmpty {
                                shortcutsGrid
                                    .padding(.top, 44)
                            }
                            Spacer(minLength: 0)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity, minHeight: geo.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
        }
        .onAppear(perform: installShortcutKeys)
        .onDisappear(perform: removeShortcutKeys)
    }

    private var background: some View {
        Theme.window
    }

    private var wordmark: some View {
        Text("PARALLAX")
            .font(.wordmark(22))
            .foregroundStyle(Theme.text)
    }

    /// Names the connected backend ("Ask Claude…"); generic until one is connected.
    private var promptPlaceholder: String {
        let name = store.assistant.connectedName
        return name.isEmpty ? "Ask the assistant anything…" : "Ask \(name) anything…"
    }

    private var promptField: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkle")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.glowDiagonal)
            TextField(promptPlaceholder, text: $prompt)
                .textFieldStyle(.plain)
                .font(.ui(17))
                .foregroundStyle(Theme.text)
                .focused($promptFocused)
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(prompt.isEmpty ? Theme.textTertiary : Theme.window)
                    .frame(width: 32, height: 32)
                    .background(Rectangle().fill(prompt.isEmpty ? AnyShapeStyle(Theme.surfaceRaised) : AnyShapeStyle(Theme.glowDiagonal)))
            }
            .buttonStyle(.plain)
            .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help("Ask the assistant")
        }
        .padding(.leading, 20)
        .padding(.trailing, 10)
        .frame(height: 58)
        .background(Rectangle().fill(Theme.surface))
        .overlay(
            Rectangle()
                .strokeBorder(promptFocused ? AnyShapeStyle(Theme.glow) : AnyShapeStyle(Theme.strokeStrong), lineWidth: promptFocused ? 1.4 : 1)
        )
        .shadow(color: Theme.accentInk.opacity(promptFocused ? 0.10 : 0), radius: promptFocused ? 16 : 0)
        .contentShape(Rectangle())
        .onTapGesture { promptFocused = true }
        .animation(.easeOut(duration: 0.18), value: promptFocused)
    }

    /// Three columns, 16pt gap, same stage width as the Umbra new-tab page (800pt with 24pt padding).
    private var shortcutsGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 16), count: 3),
                  spacing: 16) {
            ForEach(Array(settings.startShortcuts.enumerated()), id: \.element.id) { index, s in
                ShortcutTile(shortcut: s, keyLabel: index < 9 ? "\(index + 1)" : nil) {
                    store.navigateSelected(to: s.url)
                }
            }
        }
        .frame(maxWidth: 752)
        .padding(.horizontal, 32)
    }

    /// Digit 1–9 opens that shortcut. Shift opens it in a new tab. Typing in a field is left alone.
    private func installShortcutKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [store] event in
            guard store.selectedTab?.isStartPage == true, !store.isSettingsVisible else { return event }
            if event.window?.attachedSheet != nil { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.command) || flags.contains(.control) || flags.contains(.option) || event.isARepeat {
                return event
            }
            if let responder = event.window?.firstResponder,
               responder is NSTextView || responder is NSTextField {
                return event
            }
            guard let choice = StartShortcutKey.match(
                charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                shift: flags.contains(.shift)
            ), store.settings.startShortcuts.indices.contains(choice.index) else { return event }
            let url = store.settings.startShortcuts[choice.index].url
            if choice.newTab {
                store.newTab(url: url, after: store.selectedTab, focusAddressBar: false)
            } else {
                store.navigateSelected(to: url)
            }
            return nil
        }
    }

    private func removeShortcutKeys() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private func send() {
        let text = prompt
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        prompt = ""
        store.askAssistant(text)
    }
}

/// Icon and tint for a shortcut: hand-drawn for the built-in sites, a monogram otherwise.
private struct ShortcutGlyph: View {
    let shortcut: StartShortcut

    var tint: Color {
        if shortcut.usesAFMark { return Theme.text }
        switch shortcut.id {
        case "x": return Theme.text
        case "youtube": return Color(hex: 0xFF2D3D)
        case "spotify": return Color(hex: 0x1DB954)
        case "grok": return Theme.text
        case "amazon": return Color(hex: 0xFF9F1A)
        default: return Theme.textSecondary
        }
    }

    var body: some View {
        if shortcut.usesAFMark {
            Text("AF")
                .font(.system(size: 20, weight: .black))
                .tracking(-0.6)
        } else {
            switch shortcut.id {
            case "x": Text("𝕏").font(.system(size: 26, weight: .bold))
            case "youtube": Image(systemName: "play.rectangle.fill").font(.system(size: 24, weight: .semibold))
            case "spotify": Image(systemName: "music.note").font(.system(size: 24, weight: .semibold))
            case "grok": Image(systemName: "sparkle").font(.system(size: 22, weight: .semibold))
            case "amazon": Image(systemName: "shippingbox.fill").font(.system(size: 22, weight: .semibold))
            default: Text(String(shortcut.title.first ?? "?").uppercased()).font(.display(22))
            }
        }
    }
}

/// Bare digit on the new-tab page. `1` is the first shortcut. Shift opens a new tab.
enum StartShortcutKey {
    static func match(charactersIgnoringModifiers: String, shift: Bool) -> (index: Int, newTab: Bool)? {
        guard charactersIgnoringModifiers.count == 1,
              let n = charactersIgnoringModifiers.first?.wholeNumberValue,
              (1...9).contains(n) else { return nil }
        return (n - 1, shift)
    }
}

private struct ShortcutTile: View {
    let shortcut: StartShortcut
    var keyLabel: String?
    let action: () -> Void
    @State private var hovering = false

    private var tint: Color { ShortcutGlyph(shortcut: shortcut).tint }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 8) {
                    ShortcutGlyph(shortcut: shortcut)
                        .foregroundStyle(tint)
                        .frame(width: 48, height: 48)
                        .background(Rectangle().fill(tint.opacity(0.10)))
                        .overlay(Rectangle().strokeBorder(tint.opacity(0.22)))
                    Spacer(minLength: 0)
                    if let keyLabel {
                        Text(keyLabel)
                            .font(.dataMono(11, .medium))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(minWidth: 18, minHeight: 18)
                            .padding(.horizontal, 3)
                            .background(Rectangle().fill(Theme.card))
                            .overlay(Rectangle().strokeBorder(Theme.cardStroke))
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(Theme.strokeStrong).frame(height: 1)
                            }
                            .opacity(hovering ? 1 : 0.7)
                    }
                }
                Spacer(minLength: 26)
                VStack(alignment: .leading, spacing: 3) {
                    Text(shortcut.title)
                        .font(.display(18))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(shortcut.subtitle)
                        .font(.dataMono(13))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .leading)
            .background(Rectangle().fill(hovering ? Theme.cardHover : Theme.card))
            .overlay(Rectangle().strokeBorder(hovering ? tint.opacity(0.38) : Theme.cardStroke))
            .offset(y: hovering ? -3 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(keyLabel.map { "Open \(shortcut.subtitle) · \($0)" } ?? "Open \(shortcut.subtitle)")
        .accessibilityLabel(keyLabel.map { "\(shortcut.title), shortcut \($0)" } ?? shortcut.title)
        .animation(.easeOut(duration: 0.35), value: hovering)
    }
}
