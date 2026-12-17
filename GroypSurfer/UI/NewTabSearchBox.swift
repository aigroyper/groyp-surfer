import SwiftUI
import AppKit

/// The new tab's search box: type a URL, a file path or a search and press Return, as in the address
/// bar. Along the bottom: the search engine, the "Ask assistant" switch (Return then sends the text to
/// the assistant column instead) and the send button.
struct NewTabSearchBox: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @ObservedObject private var tor = TorSettings.shared
    @State private var query = ""
    @State private var engineMenuOpen = false
    @State private var hovering = false
    @FocusState private var focused: Bool
    /// Remembered across new tabs, so someone who mostly asks doesn't flip it every time.
    @AppStorage("newTab.askAssistant") private var askAssistant = false

    /// The "Ask assistant" switch shows only while Settings ▸ New Tab allows it.
    private var asking: Bool { askAssistant && settings.showAssistantPrompt }
    private var hasText: Bool { NewTabRoute.route(query, askAssistant: false) != nil }
    private var engine: SearchEngine { store.searchEngine }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("", text: $query, prompt: Text(asking ? "Ask the assistant anything" : "Search or type a URL")
                .foregroundStyle(theme.textTertiary))
                .textFieldStyle(.plain)
                .font(theme.ui(16))
                .foregroundStyle(theme.text)
                .focused($focused)
                .onSubmit(submit)
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 14)
                .accessibilityLabel(asking ? "Ask the assistant" : "Search or type a URL")
            HStack(spacing: 8) {
                EngineChip(engine: engine, allowFetch: !store.isTor, open: $engineMenuOpen)
                    .windowPopup(isPresented: $engineMenuOpen, alignment: .leading) {
                        EngineMenu(selected: engine, allowFetch: !store.isTor) { choose($0) }
                    }
                    .opacity(asking ? 0.4 : 1)
                    .help(asking ? "Turn off Ask assistant to search with \(engine.label)" : "Search engine")
                if settings.showAssistantPrompt {
                    AskSwitchChip(isOn: $askAssistant)
                }
                Spacer(minLength: 8)
                SendButton(lit: hasText, asking: asking, action: submit)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
        .background(theme.largeShape.fill(theme.surface.opacity(focused ? 1 : 0.92)))
        .overlay(
            theme.largeShape.strokeBorder(
                focused ? theme.accentInk.opacity(0.55) : (hovering ? theme.strokeStrong : theme.stroke),
                lineWidth: 1)
        )
        .shadow(color: theme.accentInk.opacity(focused ? 0.22 : 0), radius: 18)
        .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
        .contentShape(theme.largeShape)
        .onTapGesture { focused = true }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.18), value: focused)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: asking)
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .debugStartSearch)) { note in
            switch note.object as? String {
            case "menu": engineMenuOpen = true
            case "ask:on": askAssistant = true
            case "ask:off": askAssistant = false
            case .some(let text): query = text; focused = true
            case .none: break
            }
        }
        #endif
    }

    private func choose(_ engine: SearchEngine) {
        // A Tor window searches with its own engine (Settings ▸ Tor); every other window with the profile's.
        if store.isTor { tor.searchEngine = engine } else { settings.searchEngine = engine }
        engineMenuOpen = false
        focused = true
    }

    private func submit() {
        guard let route = NewTabRoute.route(query, askAssistant: asking) else { return }
        query = ""
        switch route {
        case .address(let text): store.submitAddress(text)
        case .assistant(let text): store.sendToAssistant(text)
        }
    }
}

// MARK: - Engine chip and menu

extension SearchEngine {
    /// The engine's home page, for its icon.
    var homeURL: URL {
        switch self {
        case .duckDuckGo: URL(string: "https://duckduckgo.com/")!
        case .perplexity: URL(string: "https://www.perplexity.ai/")!
        case .brave: URL(string: "https://search.brave.com/")!
        case .google: URL(string: "https://www.google.com/")!
        }
    }

    /// The engine's color, for its mark while its icon loads (or in a Tor window, which fetches none).
    var brandColor: Color {
        switch self {
        case .duckDuckGo: Color(hex: 0xDE5833)
        case .perplexity: Color(hex: 0x1F8A96)
        case .brave: Color(hex: 0xFB542B)
        case .google: Color(hex: 0x4285F4)
        }
    }
}

/// The engine's own icon (its favicon, fetched cookie-less like a bookmark's), or a lettered tile in its color.
struct EngineMark: View {
    @Environment(\.theme) private var theme
    let engine: SearchEngine
    var size: CGFloat = 16
    /// Off in Tor windows: nothing is fetched outside Tor.
    var allowFetch = true
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: min(theme.radius.control, size * 0.25), style: .continuous)
                    .fill(engine.brandColor)
                    .overlay(
                        Text(String(engine.label.prefix(1)))
                            .font(.system(size: size * 0.62, weight: .bold))
                            .foregroundStyle(.white)
                    )
            }
        }
        .frame(width: size, height: size)
        .task(id: engine) {
            image = nil
            guard allowFetch else { return }
            FaviconLoader.shared.icon(for: engine.homeURL) { image = $0 }
        }
        .accessibilityHidden(true)
    }
}

/// The engine's icon and name with a chevron. Opens the engine menu.
private struct EngineChip: View {
    @Environment(\.theme) private var theme
    let engine: SearchEngine
    let allowFetch: Bool
    @Binding var open: Bool
    @State private var hovering = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 7) {
                EngineMark(engine: engine, size: 14, allowFetch: allowFetch)
                Text(engine.label)
                    .font(theme.ui(13))
                    .foregroundStyle(hovering || open ? theme.text : theme.textSecondary)
                Icon(.chevronDown, size: 11)
                    .foregroundStyle(theme.textTertiary)
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(theme.controlShape.fill(hovering || open ? theme.text.opacity(0.06) : .clear))
            .overlay(theme.controlShape.strokeBorder(theme.stroke))
            .contentShape(theme.controlShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("Search engine, \(engine.label)")
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: open)
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// The engines, one row each: icon, name, and a check on the one in use.
struct EngineMenu: View {
    @Environment(\.theme) private var theme
    let selected: SearchEngine
    var allowFetch = true
    let choose: (SearchEngine) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SearchEngine.allCases) { engine in
                EngineMenuRow(engine: engine, selected: engine == selected, allowFetch: allowFetch) { choose(engine) }
            }
        }
        .padding(6)
        .frame(width: 232)
        .background(theme.surfaceRaised)
    }
}

private struct EngineMenuRow: View {
    @Environment(\.theme) private var theme
    let engine: SearchEngine
    let selected: Bool
    let allowFetch: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                EngineMark(engine: engine, size: 16, allowFetch: allowFetch)
                Text(engine.label)
                    .font(theme.ui(14))
                    .foregroundStyle(theme.text)
                Spacer(minLength: 12)
                if selected {
                    Icon(.check, size: 14)
                        .foregroundStyle(theme.accentInk)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(theme.controlShape.fill(hovering ? theme.text.opacity(0.07) : .clear))
            .contentShape(theme.controlShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(engine.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .animation(.easeOut(duration: 0.1), value: hovering)
    }
}

// MARK: - Ask switch and send

/// "Ask assistant" with the app's switch. On: Return sends the text to the assistant column.
private struct AskSwitchChip: View {
    @Environment(\.theme) private var theme
    @Binding var isOn: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Icon(.sparkles, size: 13)
                .foregroundStyle(isOn ? theme.accentInk : theme.textTertiary)
            Text("Ask assistant")
                .font(theme.ui(13))
                .foregroundStyle(isOn || hovering ? theme.text : theme.textSecondary)
            SquareSwitch(isOn: $isOn, label: "Ask assistant")
                .scaleEffect(0.8)
                .frame(width: 31, height: 16)
        }
        .padding(.leading, 9)
        .padding(.trailing, 7)
        .frame(height: 30)
        .background(theme.controlShape.fill(hovering ? theme.text.opacity(0.06) : .clear))
        .overlay(theme.controlShape.strokeBorder(isOn ? theme.accentInk.opacity(0.35) : theme.stroke))
        .contentShape(theme.controlShape)
        .onTapGesture { isOn.toggle() }
        .onHover { hovering = $0 }
        .help("When on, Return sends your text to the assistant instead of searching")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ask assistant")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction { isOn.toggle() }
        .animation(.easeOut(duration: 0.14), value: isOn)
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// A boxy send button (the theme's control corners, never a circle), lavender once there is text.
private struct SendButton: View {
    @Environment(\.theme) private var theme
    let lit: Bool
    let asking: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Icon(.arrowUp, size: 16)
                .foregroundStyle(lit ? theme.window : theme.textTertiary)
                .frame(width: 32, height: 32)
                .background(theme.controlShape.fill(lit ? AnyShapeStyle(theme.accentInk) : AnyShapeStyle(theme.text.opacity(0.06))))
                .overlay(theme.controlShape.strokeBorder(lit ? Color.clear : theme.stroke))
                .shadow(color: theme.accentInk.opacity(lit && hovering ? 0.45 : 0), radius: 10)
                .scaleEffect(lit && hovering ? 1.05 : 1)
                .contentShape(theme.controlShape)
        }
        .buttonStyle(.plain)
        .disabled(!lit)
        .onHover { hovering = $0 }
        .help(asking ? "Ask the assistant (Return)" : "Go (Return)")
        .accessibilityLabel(asking ? "Ask the assistant" : "Go")
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: lit)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: hovering)
    }
}

#if DEBUG
extension Notification.Name {
    /// Automation `starttype:<text>`, `enginemenu` and `startask:on|off`: drives the new tab's search box.
    static let debugStartSearch = Notification.Name("GroypSurferDebugStartSearch")
}
#endif
