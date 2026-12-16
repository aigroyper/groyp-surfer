import SwiftUI
import AppKit
import WebKit

/// The toolbar's extension buttons: one per pinned extension, then the puzzle-piece menu that
/// lists every extension, as in Chrome. Nothing shows before macOS 15.4 or in private windows.
struct ExtensionToolbarItems: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab

    var body: some View {
        if #available(macOS 15.4, *), let manager = ExtensionHub.shared.manager(for: store.profile) {
            ExtensionButtons(manager: manager, store: store, tab: tab)
        }
    }
}

@available(macOS 15.4, *)
private struct ExtensionButtons: View {
    @ObservedObject var manager: ExtensionManager
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @State private var menuOpen = false
    @State private var puzzleAnchor = AnchorBox()

    var body: some View {
        let _ = manager.actionRevision
        HStack(spacing: 2) {
            ForEach(manager.records.filter { $0.enabled && $0.pinned && manager.contexts[$0.id] != nil }) { record in
                ExtensionActionButton(manager: manager, store: store, tab: tab, id: record.id)
            }
            ChromeButton(symbol: .puzzle, help: "Extensions") { menuOpen.toggle() }
                .background(AnchorReader(box: puzzleAnchor))
                .windowPopup(isPresented: $menuOpen, alignment: .trailing) {
                    ExtensionsMenu(manager: manager, store: store, tab: tab, anchor: puzzleAnchor) { menuOpen = false }
                }
        }
    }
}

/// Remembers the NSView behind a SwiftUI button so a popup can drop from it.
private struct AnchorReader: NSViewRepresentable {
    let box: AnchorBox
    func makeNSView(context: Context) -> NSView {
        let view = PassThroughView()
        box.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { box.view = view }

    final class PassThroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

final class AnchorBox {
    weak var view: NSView?
}

@available(macOS 15.4, *)
@MainActor
private func runAction(_ manager: ExtensionManager, id: String, store: TabStore, anchor: NSView?) {
    if let anchor, let window = anchor.window {
        ExtensionHub.shared.lastAnchor = (window, anchor.convert(anchor.bounds, to: nil))
    } else {
        ExtensionHub.shared.lastAnchor = nil
    }
    manager.performAction(id: id, in: store)
}

/// One extension's toolbar button: its icon for the current tab, with its badge.
@available(macOS 15.4, *)
private struct ExtensionActionButton: View {
    @Environment(\.theme) private var theme
    @ObservedObject var manager: ExtensionManager
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    let id: String
    @State private var hovering = false
    @State private var anchor = AnchorBox()

    var body: some View {
        let _ = manager.actionRevision
        let action = manager.action(id: id, tab: tab)
        let ext = manager.extensions[id]
        let icon = action?.icon(for: CGSize(width: 16, height: 16)) ?? ext?.actionIcon(for: CGSize(width: 16, height: 16))
        let label = action?.label ?? ext?.displayName ?? "Extension"
        let enabled = action?.isEnabled ?? true
        Button {
            runAction(manager, id: id, store: store, anchor: anchor.view)
        } label: {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let icon {
                        Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                    } else {
                        Icon(.puzzle, size: 16).foregroundStyle(theme.textSecondary)
                    }
                }
                .frame(width: 16, height: 16)
                .frame(width: 28, height: 28)
                .opacity(enabled ? 1 : 0.45)
                if let badge = action?.badgeText, !badge.isEmpty {
                    Text(badge)
                        .font(theme.ui(9, .bold))
                        .foregroundStyle(theme.window)
                        .lineLimit(1)
                        .padding(.horizontal, 3)
                        .frame(minWidth: 13, minHeight: 12)
                        .background(theme.controlShape.fill(theme.text))
                        .offset(x: 1, y: -1)
                }
            }
            .background(theme.controlShape.fill(hovering ? theme.surface : .clear))
            .overlay(theme.controlShape.stroke(hovering ? theme.strokeStrong : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(AnchorReader(box: anchor))
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
        .contextMenu {
            Button("Unpin from Toolbar") { manager.setPinned(false, id: id) }
            if manager.contexts[id]?.optionsPageURL != nil {
                Button("Options") { manager.openOptions(id: id) }
            }
            Button("Manage Extensions") { store.open(.extensions) }
        }
    }
}

/// The puzzle-piece menu: every extension with its pin, and a link to the Extensions page.
@available(macOS 15.4, *)
private struct ExtensionsMenu: View {
    @Environment(\.theme) private var theme
    @ObservedObject var manager: ExtensionManager
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    let anchor: AnchorBox
    let dismiss: () -> Void

    var body: some View {
        let _ = manager.actionRevision
        VStack(alignment: .leading, spacing: 0) {
            Text("Extensions")
                .font(theme.ui(TypeScale.footnote, .semibold))
                .labelCase(tracking: 1.2)
                .foregroundStyle(theme.textTertiary)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 6)
            let running = manager.records.filter { manager.contexts[$0.id] != nil }
            if running.isEmpty {
                Text(manager.records.isEmpty ? "No extensions yet." : "All extensions are turned off.")
                    .font(theme.ui(TypeScale.callout))
                    .foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
            ForEach(running) { record in
                MenuRow(manager: manager, store: store, tab: tab, record: record, anchor: anchor, dismiss: dismiss)
            }
            Rectangle().fill(theme.stroke).frame(height: 1).padding(.vertical, 6)
            Button {
                dismiss()
                store.open(.extensions)
            } label: {
                HStack(spacing: 10) {
                    Icon(.settings, size: 15).foregroundStyle(theme.textSecondary)
                    Text("Manage Extensions").font(theme.ui(TypeScale.callout)).foregroundStyle(theme.text)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(BrowserPageRowStyle())
            .padding(.horizontal, 4)
            .padding(.bottom, 6)
        }
        .frame(width: 300)
    }

    private struct MenuRow: View {
        @Environment(\.theme) private var theme
        @ObservedObject var manager: ExtensionManager
        @ObservedObject var store: TabStore
        @ObservedObject var tab: BrowserTab
        let record: ExtensionRecord
        let anchor: AnchorBox
        let dismiss: () -> Void

        var body: some View {
            let ext = manager.extensions[record.id]
            let action = manager.action(id: record.id, tab: tab)
            HStack(spacing: 0) {
                Button {
                    // The popup drops from the puzzle button, which stays on screen.
                    let view = anchor.view
                    dismiss()
                    runAction(manager, id: record.id, store: store, anchor: view)
                } label: {
                    HStack(spacing: 10) {
                        ExtensionIcon(image: action?.icon(for: CGSize(width: 18, height: 18)) ?? ext?.icon(for: CGSize(width: 18, height: 18)), size: 18)
                        Text(ext?.displayName ?? "Extension")
                            .font(theme.ui(TypeScale.callout))
                            .foregroundStyle(theme.text)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                    }
                    .padding(.leading, 10)
                    .frame(height: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(BrowserPageRowStyle())
                ChromeButton(symbol: record.pinned ? .pinOff : .pin,
                             help: record.pinned ? "Unpin from toolbar" : "Pin to toolbar", size: 28) {
                    manager.setPinned(!record.pinned, id: record.id)
                }
                .padding(.trailing, 6)
            }
            .padding(.horizontal, 4)
        }
    }
}

/// An extension's icon, or the puzzle piece when it has none.
struct ExtensionIcon: View {
    @Environment(\.theme) private var theme
    let image: NSImage?
    var size: CGFloat = 32

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                Icon(.puzzle, size: size * 0.8).foregroundStyle(theme.textSecondary)
            }
        }
        .frame(width: size, height: size)
    }
}
