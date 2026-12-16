import SwiftUI
import AppKit
import WebKit

// MARK: - Suggestions under a login field

/// The list under a login field: saved logins to fill, or a strong password for a new account.
///
/// It is a borderless child window that never takes key focus, so the person keeps typing in the
/// page. A click on a row, or ↓/↑ and Return, picks it; Esc, a click elsewhere, or typing closes it.
/// The keys are read from the app's own event queue, which the assistant's page input never goes
/// through, so only the person can choose a row.
@MainActor
final class PasswordSuggestions {
    static let shared = PasswordSuggestions()

    struct Entry: Identifiable {
        let id = UUID()
        var title: String
        var detail: String?
        var symbol: Lucide
        var isFooter = false
        var pick: () -> Void
    }

    final class Model: ObservableObject {
        @Published var entries: [Entry] = []
        @Published var selected: Int?
    }

    private var panel: NSPanel?
    private let model = Model()
    private weak var tab: BrowserTab?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []

    var isShowing: Bool { panel != nil }
    func isShowing(for tab: BrowserTab) -> Bool { panel != nil && self.tab === tab }

    #if DEBUG
    /// Row titles on screen, for automation.
    var shownTitles: [String] { panel == nil ? [] : model.entries.map(\.title) }
    /// Picks row `index`, as a click would (automation).
    func pick(_ index: Int) { choose(index) }
    #endif

    /// Shows `entries` under `field` (CSS pixels in the tab's main-frame viewport).
    func show(_ entries: [Entry], below field: CGRect, in tab: BrowserTab) {
        let webView = tab.webView
        guard let window = webView.window, !entries.isEmpty else { return }
        hide()
        self.tab = tab
        model.entries = entries
        model.selected = nil
        let panel = SuggestionPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let theme = ThemeManager.forWindow(window)
        let host = FirstClickHostingView(rootView: AnyView(ThemedRoot(manager: theme) {
            SuggestionList(model: self.model) { [weak self] index in self?.choose(index) }
        }))
        panel.contentView = host
        panel.appearance = window.appearance
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.level = window.level
        panel.hidesOnDeactivate = true
        self.panel = panel
        place(below: field)
        window.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        install(parent: window)
    }

    func move(to field: CGRect?, tab: BrowserTab) {
        guard isShowing(for: tab) else { return }
        guard let field else { hide(); return }
        place(below: field)
    }

    func hide(for tab: BrowserTab) {
        if self.tab === tab { hide() }
    }

    func hide() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let panel else { return }
        self.panel = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        model.entries = []
        tab = nil
    }

    private func choose(_ index: Int) {
        guard model.entries.indices.contains(index) else { return }
        let entry = model.entries[index]
        hide()
        entry.pick()
    }

    private func place(below field: CGRect) {
        guard let panel, let tab, let window = tab.webView.window, let host = panel.contentView else { return }
        let webView = tab.webView
        let zoom = max(0.1, webView.pageZoom * webView.magnification)
        let inView = NSRect(x: field.minX * zoom, y: field.minY * zoom, width: field.width * zoom, height: field.height * zoom)
        // Off the visible page: nothing to point at.
        guard inView.maxY > 0, inView.minY < webView.bounds.height else { hide(); return }
        let onScreen = window.convertToScreen(webView.convert(inView, to: nil))
        let size = host.fittingSize
        let width = max(size.width, min(max(onScreen.width, 240), 420))
        var frame = NSRect(x: onScreen.minX, y: onScreen.minY - 4 - size.height, width: width, height: size.height)
        // Not enough room below the field: open above it.
        if let screen = window.screen, frame.minY < screen.visibleFrame.minY { frame.origin.y = onScreen.maxY + 4 }
        panel.setFrame(frame, display: true)
    }

    private func install(parent: NSWindow) {
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            if let self, event.window !== self.panel { self.hide() }
            return event
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel != nil, event.window === parent else { return event }
            return self.handleKey(event) ? nil : event
        } as Any)
        let center = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification, NSWindow.didResizeNotification] {
            observers.append(center.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hide() }
            })
        }
    }

    /// ↓/↑ move through the rows, Return picks the selected one, Esc closes. Other keys reach the page.
    private func handleKey(_ event: NSEvent) -> Bool {
        let count = model.entries.count
        switch event.keyCode {
        case 125: // ↓
            model.selected = model.selected.map { ($0 + 1) % count } ?? 0
            return true
        case 126: // ↑
            model.selected = model.selected.map { ($0 + count - 1) % count } ?? count - 1
            return true
        case 36, 76: // Return, Enter
            guard let selected = model.selected else { hide(); return false }
            choose(selected)
            return true
        case 53: // Esc
            hide()
            return true
        default:
            return false
        }
    }
}

/// Never key: the page keeps the keyboard while the list is open.
private final class SuggestionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A click on a row picks it at once, without first having to focus the list's window.
private final class FirstClickHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct SuggestionList: View {
    @Environment(\.theme) private var theme
    @ObservedObject var model: PasswordSuggestions.Model
    let pick: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(model.entries.enumerated()), id: \.element.id) { index, entry in
                if entry.isFooter { Rectangle().fill(theme.stroke).frame(height: 1).padding(.vertical, 2) }
                SuggestionRow(entry: entry, selected: model.selected == index) { pick(index) }
            }
        }
        .padding(4)
        .frame(minWidth: 240, alignment: .leading)
        .background(theme.surface)
        .clipShape(theme.panelShape)
        .overlay(theme.panelShape.strokeBorder(theme.strokeStrong, lineWidth: 1))
        .fixedSize()
    }
}

private struct SuggestionRow: View {
    @Environment(\.theme) private var theme
    let entry: PasswordSuggestions.Entry
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Icon(entry.symbol, size: 14).foregroundStyle(theme.textSecondary).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title)
                        .font(theme.ui(entry.isFooter ? TypeScale.footnote : TypeScale.callout, entry.isFooter ? .regular : .medium))
                        .foregroundStyle(entry.isFooter ? theme.textSecondary : theme.text)
                        .lineLimit(1)
                    if let detail = entry.detail {
                        Text(detail).font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textTertiary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.controlShape.fill(selected || hovering ? theme.surfaceHover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(entry.detail.map { "\(entry.title), \($0)" } ?? entry.title)
    }
}

// MARK: - Save or update after a sign-in

/// "Save password for example.com?" under the toolbar, after the person signs in or signs up.
struct PasswordSavePromptView: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @State private var username = ""
    @State private var reveal = false

    var body: some View {
        Group {
            if let prompt = tab.passwordPrompt {
                card(prompt)
                    .id(prompt.id)
                    .onAppear { username = prompt.username; reveal = false }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: tab.passwordPrompt?.id)
    }

    private func card(_ prompt: PasswordPrompt) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Icon(.keyRound, size: 16).foregroundStyle(theme.accentInkMuted)
                Text(prompt.replacing == nil ? "Save password for \(prompt.origin.displayHost)?"
                                             : "Update password for \(prompt.origin.displayHost)?")
                    .font(theme.ui(TypeScale.callout, .semibold))
                    .foregroundStyle(theme.text)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button { store.dismissPasswordPrompt(in: tab) } label: {
                    Icon(.x, size: 12).foregroundStyle(theme.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            VStack(alignment: .leading, spacing: 8) {
                if prompt.replacing == nil {
                    SettingsField(placeholder: "Username", text: $username)
                } else {
                    Text(prompt.username.isEmpty ? "(no username)" : prompt.username)
                        .font(theme.ui(TypeScale.body)).foregroundStyle(theme.text)
                }
                HStack(spacing: 8) {
                    Text(reveal ? prompt.password : String(repeating: "•", count: min(prompt.password.count, 16)))
                        .font(theme.dataMono(TypeScale.footnote))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                        .textSelection(.disabled)
                    Spacer(minLength: 0)
                    Button { reveal.toggle() } label: {
                        Icon(reveal ? .eyeOff : .eye, size: 13).foregroundStyle(theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help(reveal ? "Hide password" : "Show password")
                    .accessibilityLabel(reveal ? "Hide password" : "Show password")
                }
            }
            HStack(spacing: 8) {
                if prompt.replacing == nil {
                    Button("Never for This Site") { store.neverSavePasswords(for: prompt, in: tab) }
                        .buttonStyle(SettingsButtonStyle())
                } else {
                    Button("Not Now") { store.dismissPasswordPrompt(in: tab) }
                        .buttonStyle(SettingsButtonStyle())
                }
                Spacer(minLength: 0)
                Button(prompt.replacing == nil ? "Save" : "Update Password") {
                    store.acceptPasswordPrompt(prompt, username: prompt.replacing == nil ? username.trimmingCharacters(in: .whitespaces) : nil, in: tab)
                }
                .buttonStyle(SettingsButtonStyle(kind: .primary))
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
        .background(theme.cardShape.fill(theme.surfaceRaised))
        .overlay(theme.cardShape.strokeBorder(theme.strokeStrong))
        .themeShadow()
        .padding(.top, 10)
        .padding(.trailing, 14)
    }
}
