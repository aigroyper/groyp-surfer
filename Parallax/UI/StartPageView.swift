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
            ThemeBackdrop()
            VStack(spacing: 0) {
                header
                    .padding(.top, 16)
                    .padding(.horizontal, 28)
                GeometryReader { geo in
                    ScrollView {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            hero
                            if !settings.startShortcuts.isEmpty {
                                shortcutsGrid
                                    .padding(.top, 56)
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
        .environment(\.colorScheme, inkScheme ?? colorScheme)
        .onAppear(perform: installShortcutKeys)
        .onDisappear(perform: removeShortcutKeys)
    }

    @Environment(\.colorScheme) private var colorScheme

    /// Over a backdrop, use the palette whose text reads on it: dark ink on a pale backdrop, light ink otherwise.
    private var inkScheme: ColorScheme? {
        let bg = Theme.spec.background
        switch bg.kind {
        case .none: return nil
        case .image: return .dark
        case .color, .gradient:
            let mid = bg.kind == .color ? bg.color.luminance : (bg.color.luminance + bg.gradientEnd.luminance) / 2
            // Dimming darkens the backdrop toward black.
            return mid * (1 - bg.dim) > 0.35 ? .light : .dark
        }
    }

    /// Wordmark on the left, a live UTC readout and assistant status on the right.
    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            Text("PARALLAX")
                .font(.wordmark(19))
                .tracking(7)
                .foregroundStyle(Theme.text)
            Spacer(minLength: 12)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(Self.clock(context.date))
                    .font(.dataMono(10.5))
                    .tracking(1.2)
                    .foregroundStyle(Theme.textTertiary)
                    .monospacedDigit()
            }
            Rectangle().fill(Theme.stroke).frame(width: 1, height: 12)
            HStack(spacing: 7) {
                Circle()
                    .fill(store.assistant.connectedName.isEmpty ? Theme.textTertiary : Theme.success)
                    .frame(width: 5, height: 5)
                    .shadow(color: store.assistant.connectedName.isEmpty ? .clear : Theme.success, radius: 3)
                Text(store.assistant.connectedName.isEmpty ? "Assistant standby" : "\(store.assistant.connectedName) online")
                    .spaceLabel(10, tracking: 1.8)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(height: 28)
    }

    private static let clockFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "dd MMM yyyy  ·  HH:mm:ss 'UTC'"
        return f
    }()

    private static func clock(_ date: Date) -> String { clockFormat.string(from: date).uppercased() }

    private var hero: some View {
        VStack(spacing: 0) {
            Text("Where to next?")
                .font(.display(40))
                .labelCase(tracking: 6)
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .padding(.horizontal, 32)
            Text("Search · Navigate · Ask")
                .spaceLabel(10.5, tracking: 3.2)
                .foregroundStyle(Theme.textTertiary)
                .padding(.top, 12)
            if settings.showAssistantPrompt {
                promptField
                    .frame(maxWidth: 680)
                    .padding(.horizontal, 32)
                    .padding(.top, 34)
                Text("Opens in the assistant column  ·  ⌘L for the address bar")
                    .spaceLabel(9.5, tracking: 1.4, weight: .medium)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.top, 14)
            } else {
                Text("Press ⌘L to search or enter an address")
                    .spaceLabel(10, tracking: 1.6, weight: .medium)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.top, 28)
            }
        }
    }

    /// Names the connected backend ("Ask Claude…"); generic until one is connected.
    private var promptPlaceholder: String {
        let name = store.assistant.connectedName
        return name.isEmpty ? "Ask the assistant anything…" : "Ask \(name) anything…"
    }

    private var canSend: Bool { !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var promptField: some View {
        HStack(spacing: 14) {
            Icon(.sparkles, size: 17)
                .foregroundStyle(promptFocused ? Theme.text : Theme.textTertiary)
            TextField(promptPlaceholder, text: $prompt)
                .textFieldStyle(.plain)
                .font(.ui(16))
                .foregroundStyle(Theme.text)
                .focused($promptFocused)
                .onSubmit(send)
            Button(action: send) {
                HStack(spacing: 8) {
                    Text("Ask")
                    Icon(.arrowRight, size: 12)
                }
            }
            .buttonStyle(PillButtonStyle(prominent: canSend))
            .disabled(!canSend)
            .opacity(canSend ? 1 : 0.45)
            .help("Ask the assistant")
        }
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .frame(height: 56)
        .background(Theme.cardShape.fill(Theme.window.opacity(0.65)))
        .background(.ultraThinMaterial.opacity(0.4), in: Theme.cardShape)
        .overlay(
            Theme.cardShape
                .strokeBorder(promptFocused ? Theme.text.opacity(0.85) : Theme.strokeStrong, lineWidth: 1)
        )
        .overlay { if promptFocused { CornerTicks(length: 8, inset: -5).allowsHitTesting(false) } }
        .contentShape(Rectangle())
        .onTapGesture { promptFocused = true }
        .animation(.easeOut(duration: 0.18), value: promptFocused)
        .animation(.easeOut(duration: 0.18), value: canSend)
    }

    /// Three columns under a "Destinations" rule.
    private var shortcutsGrid: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text("Destinations")
                    .spaceLabel(10, tracking: 2.6)
                    .foregroundStyle(Theme.textSecondary)
                Rectangle().fill(Theme.stroke).frame(height: 1)
                Text(String(format: "%02d", settings.startShortcuts.count))
                    .font(.dataMono(10))
                    .foregroundStyle(Theme.textTertiary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 12), count: 3),
                      spacing: 12) {
                ForEach(Array(settings.startShortcuts.enumerated()), id: \.element.id) { index, s in
                    ShortcutTile(shortcut: s, keyLabel: index < 9 ? "\(index + 1)" : nil) {
                        store.navigateSelected(to: s.url)
                    }
                }
            }
        }
        .frame(maxWidth: 776)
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
            case "youtube": Icon(.tvPlay, size: 29)
            case "spotify": Icon(.music, size: 29)
            case "grok": Icon(.sparkles, size: 26.5)
            case "amazon": Icon(.package, size: 26.5)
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
                    Text(keyLabel.map { "0\($0)" } ?? "—")
                        .font(.dataMono(10.5, .medium))
                        .tracking(1)
                        .foregroundStyle(hovering ? Theme.text : Theme.textTertiary)
                    Spacer(minLength: 0)
                    ShortcutGlyph(shortcut: shortcut)
                        .scaleEffect(0.78)
                        .foregroundStyle(hovering ? tint : Theme.textSecondary)
                        .frame(width: 30, height: 30)
                }
                Spacer(minLength: 22)
                HStack(alignment: .bottom, spacing: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(shortcut.title)
                            .font(.display(14))
                            .labelCase(tracking: 2.2)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Text(shortcut.subtitle)
                            .font(.dataMono(11))
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Icon(.arrowUpRight, size: 13)
                        .foregroundStyle(Theme.text)
                        .opacity(hovering ? 1 : 0)
                        .offset(x: hovering ? 0 : -6, y: hovering ? 0 : 6)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: 128, alignment: .leading)
            .background(Theme.cardShape.fill(Theme.window.opacity(hovering ? 0.85 : 0.7)))
            .background(
                LinearGradient(colors: [Theme.text.opacity(hovering ? 0.06 : 0.02), .clear],
                               startPoint: .top, endPoint: .bottom),
                in: Theme.cardShape
            )
            .overlay(alignment: .bottom) {
                // Accent bar wipes in from the left on hover.
                Rectangle().fill(tint)
                    .frame(height: 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .scaleEffect(x: hovering ? 1 : 0, anchor: .leading)
            }
            .clipShape(Theme.cardShape)
            .overlay(Theme.cardShape.strokeBorder(hovering ? Theme.text.opacity(0.7) : Theme.stroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(keyLabel.map { "Open \(shortcut.subtitle) · \($0)" } ?? "Open \(shortcut.subtitle)")
        .accessibilityLabel(keyLabel.map { "\(shortcut.title), shortcut \($0)" } ?? shortcut.title)
        .animation(.easeOut(duration: 0.28), value: hovering)
    }
}
