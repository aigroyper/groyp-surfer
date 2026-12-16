import SwiftUI
import AppKit

/// The page area: one pane for a plain tab, or the panes of a split view side by side with a
/// draggable divider between each pair (Arc's Split View).
///
/// Panes are keyed by slot, not by tab, so a plain tab keeps the same web container it always
/// had and switching tabs swaps the web view inside it as before.
struct SplitPageArea: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var focused: BrowserTab

    /// Space between panes. The divider's grab area is this wide.
    static let gap: CGFloat = 6
    /// How far left of the window the assistant's off-screen tab is kept.
    static let backstageOffset: CGFloat = 20_000

    private var backstageTabs: [BrowserTab] {
        var tabs = store.agentBackstageTabs
        if let floating = store.floatingBackstageTab, !tabs.contains(where: { $0.id == floating.id }) { tabs.append(floating) }
        return tabs
    }

    var body: some View {
        let panes = store.panes(showing: focused)
        let split = panes.count > 1 ? store.split(of: focused) : nil
        ZStack {
        // The assistant's tab while the person reads another one: in the window at full size, so
        // WebKit keeps painting it and running its timers (TabStore+AgentTabs.swift). It sits
        // past the window's left edge: AppKit stacks a newly added web view above the page, so
        // only being out of view keeps it out of sight.
        // A tab leaving with a playing video sits here too until it has floated (automatic picture in picture).
        ForEach(backstageTabs, id: \.id) { backstage in
            WebContainer(webView: backstage.webView)
                .offset(x: -Self.backstageOffset)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        GeometryReader { geo in
            let gaps = Self.gap * CGFloat(max(0, panes.count - 1))
            let usable = max(0, geo.size.width - gaps)
            let shares = split?.shares(panes.map(\.id)) ?? [1]
            HStack(spacing: 0) {
                ForEach(0..<panes.count, id: \.self) { i in
                    if i > 0, let split {
                        SplitDivider(store: store, splitID: split.id, index: i - 1, total: usable)
                            .frame(width: Self.gap)
                    }
                    SplitPane(store: store, tab: panes[i], focused: panes[i].id == focused.id, inSplit: split != nil)
                        .frame(width: shares.indices.contains(i) ? usable * shares[i] : usable)
                }
            }
        }
        .background(split != nil ? theme.window : theme.chrome)
        }
    }
}

/// One pane: the tab's page, plus, inside a split, its outline and the hover handle on top.
private struct SplitPane: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    let focused: Bool
    let inSplit: Bool

    private struct Placement: Equatable {
        var id: UUID
        var frame: CGRect
    }

    var body: some View {
        ContentArea(store: store, tab: tab, focused: focused)
            .clipShape(inSplit ? theme.cardShape : RoundedRectangle(cornerRadius: 0))
            .overlay {
                if inSplit {
                    // The focused pane is outlined in the accent ink (black in light mode).
                    theme.cardShape
                        .strokeBorder(focused ? theme.accentInk : theme.stroke, lineWidth: focused ? 1.5 : 1)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) {
                if inSplit { PaneHandle(store: store, tab: tab, focused: focused) }
            }
            .onGeometryChange(for: Placement.self) { Placement(id: tab.id, frame: $0.frame(in: .global)) } action: { placed in
                store.paneFrames[placed.id] = placed.frame
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(inSplit ? "Split pane: \(tab.displayTitle)" : tab.displayTitle)
    }
}

/// A short bar centered on the pane's top edge. On hover it opens into the pane's controls,
/// so the page underneath keeps almost all of its top edge.
private struct PaneHandle: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    let tab: BrowserTab
    let focused: Bool
    @State private var hovering = false

    var body: some View {
        ZStack {
            if hovering {
                HStack(spacing: 2) {
                    button(.maximize, "Separate Split View (⌃⇧-)") { store.separateSplit(containing: tab) }
                    button(.columns2, "Remove Tab from Split View") { store.removeFromSplit(tab) }
                    button(.x, "Close Tab") { store.closePane(tab) }
                }
                .padding(3)
                .background(theme.cardShape.fill(theme.surfaceRaised))
                .overlay(theme.cardShape.strokeBorder(theme.stroke).allowsHitTesting(false))
                .shadow(color: Theme.shadowSmall.color.opacity(0.5), radius: 6, y: 2)
                .transition(.opacity)
            } else {
                theme.controlShape
                    .fill(focused ? theme.accentInk : theme.strokeStrong)
                    .frame(width: 36, height: 4)
                    .padding(.top, 4)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(width: hovering ? nil : 96, height: hovering ? 32 : 14)
        .padding(.top, hovering ? 6 : 0)
        .contentShape(Rectangle())
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering = inside } }
    }

    private func button(_ icon: Lucide, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Icon(icon, size: 13)
                .foregroundStyle(theme.textSecondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(PaneButtonStyle())
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct PaneButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PaneButton(configuration: configuration)
    }

    private struct PaneButton: View {
        @Environment(\.theme) private var theme
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(theme.controlShape.fill(configuration.isPressed ? theme.text.opacity(0.18)
                                                    : (hovering ? theme.surfaceHover : .clear)))
                .onHover { hovering = $0 }
        }
    }
}

/// The gap between two panes. Drag it to resize them, double-click to even them out.
private struct SplitDivider: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    let splitID: UUID
    /// The divider sits after this pane.
    let index: Int
    /// Width shared by all panes, without the gaps.
    let total: CGFloat
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        DividerHandle(
            onHover: { hovering = $0 },
            onDrag: { delta in
                dragging = true
                store.moveSplitDivider(splitID, after: index, by: delta, total: total)
            },
            onEnd: {
                dragging = false
                store.scheduleSave()
            },
            onDoubleClick: { store.equalizeSplit(splitID) }
        )
        .overlay {
            Rectangle()
                .fill(hovering || dragging ? theme.accentInk : .clear)
                .frame(width: 2)
                .padding(.vertical, 8)
                .allowsHitTesting(false)
        }
        .accessibilityElement()
        .accessibilityLabel("Split view divider")
        .accessibilityHint("Drag to resize the panes. Double-click to make them equal.")
    }
}

/// AppKit takes the divider's mouse events: it works on the first click in an inactive window,
/// keeps the resize cursor for the whole drag, and keeps tracking over the web views beside it.
/// The assistant column's resize edge uses it too.
struct DividerHandle: NSViewRepresentable {
    let onHover: (Bool) -> Void
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> HandleView { HandleView() }

    func updateNSView(_ view: HandleView, context: Context) {
        view.onHover = onHover
        view.onDrag = onDrag
        view.onEnd = onEnd
        view.onDoubleClick = onDoubleClick
    }

    final class HandleView: NSView {
        var onHover: ((Bool) -> Void)?
        var onDrag: ((CGFloat) -> Void)?
        var onEnd: (() -> Void)?
        var onDoubleClick: (() -> Void)?
        private var lastX: CGFloat?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        override func mouseEntered(with event: NSEvent) { onHover?(true) }
        override func mouseExited(with event: NSEvent) { if lastX == nil { onHover?(false) } }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                onDoubleClick?()
                return
            }
            lastX = event.locationInWindow.x
        }

        override func mouseDragged(with event: NSEvent) {
            guard let last = lastX else { return }
            NSCursor.resizeLeftRight.set()
            let x = event.locationInWindow.x
            lastX = x
            if x != last { onDrag?(x - last) }
        }

        override func mouseUp(with event: NSEvent) {
            guard lastX != nil else { return }
            lastX = nil
            onEnd?()
            let inside = bounds.contains(convert(event.locationInWindow, from: nil))
            if !inside { onHover?(false) }
        }
    }
}
