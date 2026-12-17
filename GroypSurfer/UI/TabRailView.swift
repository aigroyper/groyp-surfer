import AppKit
import SwiftUI

// The side tab rail (Settings ▸ Appearance ▸ Tabs: Side). It takes the strip's place in the
// title bar: the traffic lights sit at its top, empty space up there moves the window, and the
// tabs run down the left as a list (title over address), pinned tabs as tiles above them.
// Collapsed, it is a column of favicons with a hover card for each.

/// Sizes of the side rail, and the window-drag band it owns in the title bar.
enum TabRailMetrics {
    static let expandedWidth: CGFloat = 248
    /// Narrow, but wide enough that the traffic lights (which end 69pt in) stay over the rail.
    static let collapsedWidth: CGFloat = 72
    /// The rail's top band, as tall as the strip's: the traffic lights and the collapse button.
    /// The toolbar beside it sits in the page frame, `Theme.frameInset` below the window's top.
    static let headerHeight: CGFloat = TabMetrics.barHeight
    /// The traffic lights' row: AppKit centers them 16pt from the top.
    static let lightsRowHeight: CGFloat = 32
    /// Inset of the rows from the rail's edges.
    static let inset: CGFloat = 10
    static let rowHeight: CGFloat = 44
    static let collapsedRowSide: CGFloat = 38
    static let rowSpacing: CGFloat = 2
    static let iconColumn: CGFloat = 16
    /// Gap between the icon and the title.
    static let iconGap: CGFloat = 10
    static let tileHeight: CGFloat = 38
    static let tileSpacing: CGFloat = 6
    /// Most pinned tiles across one line of the expanded rail.
    static let maxTileColumns = 4

    static func width(collapsed: Bool) -> CGFloat { collapsed ? collapsedWidth : expandedWidth }

    /// Columns of the pinned-tab grid: one per tab up to `maxTileColumns`, a single column collapsed.
    static func tileColumns(pinnedCount: Int, collapsed: Bool) -> Int {
        collapsed ? 1 : max(1, min(pinnedCount, maxTileColumns))
    }

    /// True where a press in the title-bar band of a side-rail window moves the window: over the
    /// rail, or in the thin gap above the page frame. `point` is in window coordinates
    /// (origin bottom-left). The toolbar beside the rail keeps its own clicks.
    static func isWindowDragBand(_ point: NSPoint, windowSize: NSSize, railWidth: CGFloat) -> Bool {
        let fromTop = windowSize.height - point.y
        return point.x <= railWidth || fromTop <= Theme.frameInset
    }

    /// The second line of a tab's row: the site ("x.com"), a browser page's address, or nothing
    /// for a blank new tab.
    @MainActor
    static func subtitle(for tab: BrowserTab) -> String? {
        if let page = tab.internalPage { return page.url.absoluteString }
        if tab.isStartPage { return nil }
        guard let url = tab.displayURL else { return nil }
        return TabHoverCard.site(of: url)
    }
}

/// Reordering in the rail. Items are laid out in slots (rows down the list, or tiles in the
/// pinned grid); a dragged item goes to the slot whose middle is nearest its own, and the items
/// between slide one slot toward the gap it left.
enum RailReorder {
    /// The slot index a dragged item would drop into. `slots` are the frames of its section, in order.
    static func target(from: Int, translation: CGSize, slots: [CGRect]) -> Int {
        guard slots.indices.contains(from) else { return from }
        let center = CGPoint(x: slots[from].midX + translation.width, y: slots[from].midY + translation.height)
        func distance(_ rect: CGRect) -> CGFloat { hypot(rect.midX - center.x, rect.midY - center.y) }
        var best = from
        for index in slots.indices where distance(slots[index]) < distance(slots[best]) - 0.5 {
            best = index
        }
        return best
    }

    /// How far the item at `index` is drawn from its own slot while another moves from `from` to `target`.
    static func offset(index: Int, from: Int, target: Int, slots: [CGRect]) -> CGSize {
        guard slots.indices.contains(index), index != from else { return .zero }
        var neighbor: Int?
        if from < target, index > from, index <= target { neighbor = index - 1 }
        if target < from, index >= target, index < from { neighbor = index + 1 }
        guard let neighbor, slots.indices.contains(neighbor) else { return .zero }
        return CGSize(width: slots[neighbor].minX - slots[index].minX, height: slots[neighbor].minY - slots[index].minY)
    }

    /// The drag offset to keep a dropped item under the pointer once it has moved from slot `from`
    /// to slot `target`, so it can slide the rest of the way home.
    static func residual(translation: CGSize, from: Int, target: Int, slots: [CGRect]) -> CGSize {
        guard slots.indices.contains(from), slots.indices.contains(target) else { return .zero }
        return CGSize(width: translation.width - (slots[target].minX - slots[from].minX),
                      height: translation.height - (slots[target].minY - slots[from].minY))
    }

    /// The index in `tabs` a tab takes to land in visible slot `target` of its section: the
    /// index of the tab drawn there now.
    static func realIndex(forSlot target: Int, section: [UUID], in tabs: [UUID]) -> Int? {
        guard section.indices.contains(target) else { return nil }
        return tabs.firstIndex(of: section[target])
    }
}

// MARK: - Drag model

/// One window's rail drag: which tab is lifted, how far it has moved, and the frames of every
/// row and tile (in the rail's coordinate space) that the reorder math works from.
@MainActor
final class RailDragModel: ObservableObject {
    @Published private(set) var tabID: UUID?
    @Published private(set) var translation: CGSize = .zero
    /// Pulled off the window: a new window opens where it is dropped.
    @Published private(set) var detached = false
    /// The order is committed and the tab slides home; neighbors stay in their slots.
    @Published private(set) var settling = false
    var frames: [UUID: CGRect] = [:]
    private var session = UUID()
    private var ghost: TabGhostPanel?

    static let space = "tabRail"

    func route(_ event: TabDragEvent, tab: BrowserTab, store: TabStore) {
        switch event.phase {
        case .lifted:
            session = UUID()
            settling = false
            tabID = tab.id
            store.hoverTab(nil, frame: .zero)
            follow(event, tab: tab, store: store)
        case .moved:
            guard tabID == tab.id else { return }
            follow(event, tab: tab, store: store)
        case .ended:
            guard tabID == tab.id else { return }
            follow(event, tab: tab, store: store)
            drop(event, tab: tab, store: store)
        case .cancelled:
            guard tabID == tab.id else { return }
            closeGhost()
            detached = false
            let current = session
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                translation = .zero
            } completion: { [weak self] in
                guard let self, self.session == current else { return }
                self.tabID = nil
            }
        }
    }

    /// The tabs of the section (pinned or not) the tab belongs to, as drawn.
    static func section(of tab: BrowserTab, in store: TabStore) -> [BrowserTab] {
        store.visibleTabs.filter { $0.isPinned == tab.isPinned }
    }

    private func slots(for section: [BrowserTab]) -> [CGRect] {
        section.map { frames[$0.id] ?? .zero }
    }

    /// Where the dragged tab would land, as a slot of its section.
    func target(in section: [BrowserTab]) -> Int? {
        guard let tabID, !detached, let from = section.firstIndex(where: { $0.id == tabID }) else { return nil }
        return RailReorder.target(from: from, translation: translation, slots: slots(for: section))
    }

    /// How far `tab` is drawn from its slot right now.
    func offset(for tab: BrowserTab, store: TabStore) -> CGSize {
        guard let tabID else { return .zero }
        if tab.id == tabID { return detached ? .zero : translation }
        guard !settling, !detached else { return .zero }
        let section = Self.section(of: tab, in: store)
        guard let from = section.firstIndex(where: { $0.id == tabID }),
              let index = section.firstIndex(where: { $0.id == tab.id }),
              let target = target(in: section) else { return .zero }
        return RailReorder.offset(index: index, from: from, target: target, slots: slots(for: section))
    }

    private func follow(_ event: TabDragEvent, tab: BrowserTab, store: TabStore) {
        // Screen y grows upward; the rail's grows down.
        translation = CGSize(width: event.point.x - event.origin.x, height: event.origin.y - event.point.y)
        guard let window = event.window ?? store.window, canLeave(tab, store: store, window: window) else { return }
        let distance = TabDrag.distance(from: event.point, to: window.frame)
        let off = !TabDrag.staysInStrip(distance: distance, wasInStrip: !detached)
        if off != detached { detached = off }
        if off {
            if ghost == nil { ghost = TabGhostPanel(tab: tab, chipWidth: TabMetrics.openWidth) }
            ghost?.showWindow(frame: newWindowFrame(event, window: window))
        } else {
            ghost?.orderOut(nil)
        }
    }

    private func canLeave(_ tab: BrowserTab, store: TabStore, window: NSWindow) -> Bool {
        store.app != nil && store.tabs.count > 1 && !store.agentAttention
            && tab.webView.fullscreenState == .notInFullscreen && !window.styleMask.contains(.fullScreen)
    }

    private func newWindowFrame(_ event: TabDragEvent, window: NSWindow) -> NSRect {
        let screen = NSScreen.screens.first { $0.frame.contains(event.point) } ?? window.screen
        return TabDrag.windowFrame(pointer: event.point, grab: event.grab, size: window.frame.size, visible: screen?.visibleFrame)
    }

    private func drop(_ event: TabDragEvent, tab: BrowserTab, store: TabStore) {
        defer { closeGhost() }
        let current = session
        if detached, let app = store.app, let window = event.window ?? store.window {
            let frame = newWindowFrame(event, window: window)
            withoutAnimation {
                tabID = nil
                detached = false
                translation = .zero
                app.detach(tab, from: store, frame: frame)
            }
            return
        }
        let section = Self.section(of: tab, in: store)
        let slots = slots(for: section)
        guard let from = section.firstIndex(where: { $0.id == tab.id }),
              let target = target(in: section) else {
            tabID = nil
            return
        }
        withoutAnimation {
            settling = true
            if target != from, let index = RailReorder.realIndex(forSlot: target, section: section.map(\.id),
                                                                    in: store.tabs.map(\.id)) {
                store.moveTab(tab.id, to: index)
            }
            translation = RailReorder.residual(translation: translation, from: from, target: target, slots: slots)
        }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            translation = .zero
        } completion: { [weak self] in
            guard let self, self.session == current else { return }
            self.tabID = nil
            self.settling = false
        }
    }

    private func closeGhost() {
        ghost?.orderOut(nil)
        ghost = nil
    }

    private func withoutAnimation(_ body: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, body)
    }
}

// MARK: - Rail

struct TabRailView: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    let collapsed: Bool
    @StateObject private var drag = RailDragModel()

    private let spring = Animation.spring(response: 0.3, dampingFraction: 0.85)

    var body: some View {
        let width = TabRailMetrics.width(collapsed: collapsed)
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        pinnedSection
                        tabList
                        RailNewTabRow(collapsed: collapsed) { store.newTab() }
                            .padding(.top, 4)
                    }
                    .padding(.horizontal, TabRailMetrics.inset)
                    .padding(.bottom, 12)
                    .coordinateSpace(name: RailDragModel.space)
                }
                .scrollDisabled(drag.tabID != nil)
                .onChange(of: store.selectedID) { _, id in
                    if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
                }
            }
            RailFooter(store: store, collapsed: collapsed)
        }
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.window)
        .clipped()
        .background(RailWindowReporter(width: width))
        .animation(spring, value: store.stripItems.map(\.id))
        .animation(spring, value: store.tabs.filter(\.isPinned).map(\.id))
    }

    /// Traffic lights on the left (AppKit draws them), the collapse button on the right. Empty
    /// space here moves the window (`TabDragGate`). Collapsed, the button drops below the lights.
    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                if !collapsed {
                    RailIconButton(symbol: .panelLeft, help: "Collapse Tabs") {
                        store.settings.tabRailCollapsed = true
                    }
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, TabRailMetrics.inset - 2)
            .frame(height: TabRailMetrics.lightsRowHeight)
            .padding(.bottom, TabRailMetrics.headerHeight - TabRailMetrics.lightsRowHeight)
            if collapsed {
                RailIconButton(symbol: .panelLeft, help: "Expand Tabs") {
                    store.settings.tabRailCollapsed = false
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 6)
                .transition(.opacity)
            }
        }
    }

    // MARK: Pinned

    @ViewBuilder
    private var pinnedSection: some View {
        let pinned = store.visibleTabs.filter(\.isPinned)
        if !pinned.isEmpty {
            let columns = TabRailMetrics.tileColumns(pinnedCount: pinned.count, collapsed: collapsed)
            let grid = Array(repeating: GridItem(.flexible(), spacing: TabRailMetrics.tileSpacing), count: columns)
            LazyVGrid(columns: grid, spacing: TabRailMetrics.tileSpacing) {
                ForEach(pinned, id: \.id) { tab in
                    RailPinnedTile(store: store, tab: tab, drag: drag, collapsed: collapsed,
                                   isSelected: tab.id == store.selectedID)
                        .id(tab.id)
                }
            }
            .padding(.bottom, 10)
            Rectangle().fill(theme.stroke).frame(height: 1)
                .padding(.horizontal, collapsed ? 6 : 4)
                .padding(.bottom, 8)
        }
    }

    // MARK: Tabs and groups

    private var tabList: some View {
        VStack(alignment: .leading, spacing: TabRailMetrics.rowSpacing) {
            ForEach(store.stripItems) { item in
                switch item {
                case .header(let group):
                    RailGroupHeader(store: store, group: group, collapsed: collapsed)
                        .padding(.top, 6)
                case .tab(let tab):
                    if !tab.isPinned {
                        RailTabRow(store: store, tab: tab, drag: drag, collapsed: collapsed,
                                   isSelected: tab.id == store.selectedID,
                                   inSplit: store.split(of: tab) != nil,
                                   splitShown: tab.id != store.selectedID && store.isShowing(tab))
                            .id(tab.id)
                    }
                }
            }
        }
    }
}

// MARK: - Rows

/// One tab in the rail: favicon, title, and the site under it. The selected tab sits on a raised
/// fill with a lavender mark at its left edge; hover lifts the row and offers ×. A sleeping tab
/// says so quietly on the right.
private struct RailTabRow: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @ObservedObject var drag: RailDragModel
    let collapsed: Bool
    let isSelected: Bool
    var inSplit = false
    var splitShown = false
    @ObservedObject private var watches = TabWatches.shared
    @State private var hovering = false
    @State private var closeHovering = false
    @State private var globalFrame: CGRect = .zero

    private var hovered: Bool { hovering || closeHovering }
    private var dragging: Bool { drag.tabID == tab.id }
    private var showsAudio: Bool { !tab.isStartPage && (tab.isAudible || tab.isAudioMuted) }

    var body: some View {
        ZStack(alignment: .leading) {
            content
                .allowsHitTesting(false)
            TabDragHandle(
                tabID: tab.id,
                onHover: { hovering = $0 },
                onPress: { store.select(tab) },
                onDragEvent: { drag.route($0, tab: tab, store: store) },
                onContext: { event, view in
                    NSMenu.popUpContextMenu(TabContextMenu.make(for: tab, store: store, extended: true), with: event, for: view)
                },
                onMiddleClick: { store.closeTab(tab) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !collapsed {
                trailing
                    .padding(.trailing, 6)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(height: collapsed ? TabRailMetrics.collapsedRowSide : TabRailMetrics.rowHeight)
        .frame(maxWidth: .infinity)
        .background(RailSelectionFill(selected: isSelected, hovered: hovered || dragging, splitShown: splitShown))
        .overlay(alignment: .leading) { if isSelected { RailMarker() } }
        .overlay(alignment: .leading) { groupLine }
        .opacity(dragging && drag.detached ? 0.35 : 1)
        .offset(drag.offset(for: tab, store: store))
        .zIndex(dragging ? 1 : 0)
        .shadow(color: dragging && !drag.detached ? .black.opacity(0.5) : .clear, radius: 10, y: 4)
        .background(RailFrameReader(id: tab.id, drag: drag))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { globalFrame = $0 }
        // Collapsed, the title lives in a hover card beside the icon.
        .onChange(of: hovered) { _, now in
            if collapsed { store.hoverTab(now && !dragging ? tab : nil, frame: globalFrame) }
        }
        .onChange(of: collapsed) { _, _ in store.hoverTab(nil, frame: .zero) }
        .animation(.easeOut(duration: 0.12), value: hovered)
        .animation(dragging ? nil : .spring(response: 0.3, dampingFraction: 0.85), value: drag.offset(for: tab, store: store))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tab.displayTitle)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var content: some View {
        HStack(spacing: TabRailMetrics.iconGap) {
            RailFavicon(store: store, tab: tab, showsAudio: collapsed && showsAudio)
                .frame(width: collapsed ? nil : TabRailMetrics.iconColumn)
                .frame(maxWidth: collapsed ? .infinity : nil)
            if !collapsed {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tab.displayTitle)
                        .font(theme.ui(13.5))
                        .foregroundStyle(isSelected || splitShown || hovered ? theme.text : theme.text.opacity(0.82))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let subtitle = TabRailMetrics.subtitle(for: tab) {
                        Text(subtitle)
                            .font(theme.ui(11.5))
                            .foregroundStyle(theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .padding(.trailing, trailingRoom)
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, collapsed ? 0 : TabRailMetrics.inset)
    }

    /// Room kept clear of the title for what sits on the right.
    private var trailingRoom: CGFloat {
        var room: CGFloat = hovered ? 26 : (tab.isAsleep ? 44 : 4)
        if showsAudio { room += 24 }
        if store.isAgentWorking(in: tab) || !watches.watches(on: tab.id).isEmpty || inSplit { room += 18 }
        return room
    }

    /// Agent and split marks, the speaker, and "Asleep" (or × under the pointer).
    private var trailing: some View {
        HStack(spacing: 4) {
            if store.isAgentWorking(in: tab) {
                Icon(.sparkles, size: 12).foregroundStyle(theme.accentInk)
                    .help("The assistant is working in this tab")
                    .allowsHitTesting(false)
            } else if !watches.watches(on: tab.id).isEmpty {
                Icon(.eye, size: 12).foregroundStyle(theme.accentInk)
                    .help("Watched: " + watches.watches(on: tab.id).map(\.title).joined(separator: ", "))
                    .allowsHitTesting(false)
            } else if inSplit {
                Icon(.columns2, size: 12).foregroundStyle(theme.textTertiary)
                    .allowsHitTesting(false)
            }
            if showsAudio {
                TitlebarButton(help: tab.isAudioMuted ? "Unmute Site" : "Mute Site", enabled: !tab.isStartPage) {
                    store.toggleMute(tab)
                }
                .frame(width: 20, height: 20)
                .overlay {
                    Icon(tab.isAudioMuted ? .volumeX : .volume, size: 12)
                        .foregroundStyle(tab.isAudioMuted ? theme.textTertiary : theme.textSecondary)
                        .allowsHitTesting(false)
                }
            }
            ZStack(alignment: .trailing) {
                if tab.isAsleep && !hovered {
                    Text("Asleep")
                        .font(theme.ui(11))
                        .foregroundStyle(theme.textTertiary)
                        .fixedSize()
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                TabCloseButton(hovering: $closeHovering) { store.closeTab(tab) }
                    .opacity(hovered && !dragging ? 1 : 0)
                    .allowsHitTesting(hovered && !dragging)
            }
            // × takes room only under the pointer, so the speaker otherwise sits at the edge.
            .frame(width: hovered ? 22 : (tab.isAsleep ? nil : 0), alignment: .trailing)
        }
    }

    /// A grouped tab carries its group's color down the rail's left edge, joined to its neighbors.
    @ViewBuilder
    private var groupLine: some View {
        if let group = store.group(of: tab) {
            Rectangle().fill(group.color.color.opacity(0.75))
                .frame(width: 2)
                .padding(.vertical, -TabRailMetrics.rowSpacing / 2)
                .offset(x: -TabRailMetrics.inset + 3)
                .allowsHitTesting(false)
        }
    }
}

/// A pinned tab: a favicon tile in the grid above the list (a column of them, collapsed).
private struct RailPinnedTile: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @ObservedObject var drag: RailDragModel
    let collapsed: Bool
    let isSelected: Bool
    @State private var hovering = false
    @State private var globalFrame: CGRect = .zero

    private var dragging: Bool { drag.tabID == tab.id }

    var body: some View {
        ZStack {
            RailFavicon(store: store, tab: tab, showsAudio: !tab.isStartPage && (tab.isAudible || tab.isAudioMuted))
                .allowsHitTesting(false)
            TabDragHandle(
                tabID: tab.id,
                onHover: { hovering = $0 },
                onPress: { store.select(tab) },
                onDragEvent: { drag.route($0, tab: tab, store: store) },
                onContext: { event, view in
                    NSMenu.popUpContextMenu(TabContextMenu.make(for: tab, store: store, extended: true), with: event, for: view)
                },
                onMiddleClick: { store.closeTab(tab) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: collapsed ? TabRailMetrics.collapsedRowSide : TabRailMetrics.tileHeight)
        .frame(maxWidth: .infinity)
        .background(theme.controlShape.fill(isSelected ? theme.surfaceRaised : (hovering || dragging ? theme.surfaceHover : .clear)))
        .overlay(theme.controlShape.strokeBorder(isSelected || !collapsed ? theme.stroke : .clear))
        .overlay(alignment: .leading) { if isSelected { RailMarker(height: 14) } }
        .opacity(dragging && drag.detached ? 0.35 : 1)
        .offset(drag.offset(for: tab, store: store))
        .zIndex(dragging ? 1 : 0)
        .shadow(color: dragging && !drag.detached ? .black.opacity(0.5) : .clear, radius: 10, y: 4)
        .background(RailFrameReader(id: tab.id, drag: drag))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { globalFrame = $0 }
        .onChange(of: hovering) { _, now in store.hoverTab(now && !dragging ? tab : nil, frame: globalFrame) }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(dragging ? nil : .spring(response: 0.3, dampingFraction: 0.85), value: drag.offset(for: tab, store: store))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pinned: \(tab.displayTitle)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// The tab's favicon (with Memory Saver's sleep ring), and a small speaker on its corner when
/// there is no room for the row's own speaker button.
private struct RailFavicon: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    let showsAudio: Bool

    var body: some View {
        TabIcon(tab: tab)
            .overlay { if tab.isAsleep { SleepRing(settings: store.settings) } }
            .overlay(alignment: .bottomTrailing) {
                if showsAudio {
                    Icon(tab.isAudioMuted ? .volumeX : .volume, size: 8)
                        .foregroundStyle(theme.text)
                        .padding(1.5)
                        .background(theme.controlShape.fill(theme.surfaceRaised))
                        .offset(x: 7, y: 6)
                }
            }
    }
}

/// The selected row's fill: raised, with a hairline; hover is a quieter lift.
private struct RailSelectionFill: View {
    @Environment(\.theme) private var theme
    let selected: Bool
    let hovered: Bool
    var splitShown = false

    var body: some View {
        theme.controlShape
            .fill(selected ? theme.surfaceRaised : (splitShown ? theme.surfaceRaised.opacity(0.55) : (hovered ? theme.surfaceHover : .clear)))
            .overlay(theme.controlShape.strokeBorder(selected ? theme.stroke : .clear))
    }
}

/// The thin lavender mark on the selected tab's left edge, with a faint glow.
private struct RailMarker: View {
    @Environment(\.theme) private var theme
    var height: CGFloat = 18

    var body: some View {
        Rectangle()
            .fill(theme.accentInk)
            .frame(width: 2, height: height)
            .shadow(color: theme.accentInk.opacity(0.7), radius: 4)
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}

/// Records a row's frame in the rail's space for the reorder math.
private struct RailFrameReader: View {
    let id: UUID
    let drag: RailDragModel

    var body: some View {
        Color.clear
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(RailDragModel.space)) } action: { frame in
                drag.frames[id] = frame
            }
    }
}

/// A tab group's header: its color, its name and a chevron, like a section of the Claude-style
/// sidebar. Click collapses or expands the group; right-click edits it. Collapsed rail: a bar of
/// the group's color.
private struct RailGroupHeader: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    let group: TabGroup
    let collapsed: Bool
    @State private var hovering = false

    var body: some View {
        let editing = Binding(get: { store.editingGroupID == group.id },
                              set: { if !$0, store.editingGroupID == group.id { store.editingGroupID = nil } })
        Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { store.toggleCollapsed(group.id) }
        } label: {
            Group {
                if collapsed {
                    Rectangle().fill(group.color.color.opacity(group.collapsed ? 0.5 : 0.9))
                        .frame(width: group.collapsed ? 14 : 22, height: 3)
                        .frame(maxWidth: .infinity)
                        .frame(height: 16)
                } else {
                    HStack(spacing: 8) {
                        // A small square of the group's color: never a dot, even with Round corners.
                        RoundedRectangle(cornerRadius: min(2, theme.radius.control), style: .continuous)
                            .fill(group.color.color)
                            .frame(width: 8, height: 8)
                            .frame(width: TabRailMetrics.iconColumn)
                        Text(group.title.isEmpty ? "\(group.color.label) group" : group.title)
                            .font(theme.ui(12.5))
                            .foregroundStyle(hovering ? theme.text : theme.textSecondary)
                            .lineLimit(1)
                        Icon(group.collapsed ? .chevronRight : .chevronDown, size: 11)
                            .foregroundStyle(theme.textTertiary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, TabRailMetrics.inset)
                    .frame(height: 28)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(group.collapsed ? "Expand group" : "Collapse group")
        .contextMenu {
            Button("Edit Group…") { store.editingGroupID = group.id }
            Button("New Tab in Group") { store.newTab(inGroup: group.id) }
            Divider()
            Button("Ungroup") { store.ungroup(group.id) }
            Button("Close Group") { store.closeGroup(group.id) }
        }
        .windowPopup(isPresented: editing, alignment: .leading) {
            TabGroupEditor(store: store, groupID: group.id)
        }
        .accessibilityLabel("Tab group \(group.title.isEmpty ? group.color.label : group.title)")
    }
}

/// "New tab" under the list, with its shortcut in tertiary text. Collapsed: just the plus.
private struct RailNewTabRow: View {
    @Environment(\.theme) private var theme
    let collapsed: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: TabRailMetrics.iconGap) {
                Icon(.plus, size: 15)
                    .foregroundStyle(hovering ? theme.text : theme.textSecondary)
                    .frame(width: collapsed ? nil : TabRailMetrics.iconColumn)
                    .frame(maxWidth: collapsed ? .infinity : nil)
                if !collapsed {
                    Text("New tab")
                        .font(theme.ui(13.5))
                        .foregroundStyle(hovering ? theme.text : theme.textSecondary)
                    Spacer(minLength: 0)
                    Text("⌘T")
                        .font(theme.ui(11.5))
                        .foregroundStyle(theme.textTertiary)
                        .opacity(hovering ? 1 : 0.8)
                }
            }
            .padding(.horizontal, collapsed ? 0 : TabRailMetrics.inset)
            .frame(height: collapsed ? TabRailMetrics.collapsedRowSide : 36)
            .background(theme.controlShape.fill(hovering ? theme.surfaceHover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("New Tab (⌘T)")
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// The rail's bottom edge, shown only when it has something to say: the Private or Tor mark,
/// and hidden tabs when there are some. Profiles live in the ⋮ menu, not here.
private struct RailFooter: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    let collapsed: Bool

    var body: some View {
        let hidden = !store.hiddenTabs.isEmpty
        if hidden || store.profile.isPrivate {
            let layout = collapsed ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
            layout {
                if store.profile.isTor {
                    TorBadge()
                } else if store.profile.isPrivate {
                    Text("Private")
                        .font(theme.ui(12))
                        .foregroundStyle(theme.warning)
                        .fixedSize()
                }
                if !collapsed { Spacer(minLength: 0) }
                if hidden {
                    RailIconButton(symbol: .archive, help: "Hidden Tabs") { store.isHiddenTabsVisible = true }
                        .windowPopup(isPresented: $store.isHiddenTabsVisible, alignment: .leading, edge: .above) {
                            HiddenTabsList(store: store)
                        }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, TabRailMetrics.inset - 2)
            .padding(.vertical, 8)
            .overlay(alignment: .top) {
                Rectangle().fill(theme.stroke).frame(height: 1).padding(.horizontal, TabRailMetrics.inset)
            }
            .transition(.opacity)
        }
    }
}

/// A small square icon button for the rail. AppKit takes the click (`TitlebarButton`), so the
/// one in the title-bar band isn't swallowed by the window drag; it brightens on hover.
private struct RailIconButton<Label: View>: View {
    @Environment(\.theme) private var theme
    let help: String
    let action: () -> Void
    @ViewBuilder let label: (Bool) -> Label
    @State private var hovering = false

    var body: some View {
        label(hovering)
            .frame(width: 28, height: 28)
            .background(theme.controlShape.fill(hovering ? theme.surfaceHover : .clear))
            .allowsHitTesting(false)
            .overlay { TitlebarButton(help: help, onHover: { hovering = $0 }, action: action) }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(help)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

extension RailIconButton where Label == RailIconGlyph {
    init(symbol: Lucide, help: String, action: @escaping () -> Void) {
        self.help = help
        self.action = action
        self.label = { RailIconGlyph(symbol: symbol, hovering: $0) }
    }
}

struct RailIconGlyph: View {
    @Environment(\.theme) private var theme
    let symbol: Lucide
    let hovering: Bool

    var body: some View {
        Icon(symbol, size: 16).foregroundStyle(hovering ? theme.text : theme.textSecondary)
    }
}

/// Tells `TabDragGate` this window shows the rail, and how wide it is, so its title-bar band
/// moves the window only over the rail.
private struct RailWindowReporter: NSViewRepresentable {
    let width: CGFloat

    func makeNSView(context: Context) -> ReporterView {
        let view = ReporterView()
        view.width = width
        return view
    }

    func updateNSView(_ view: ReporterView, context: Context) { view.width = width }

    final class ReporterView: NSView {
        var width: CGFloat = 0 { didSet { if width != oldValue { report() } } }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil, let window { TabDragGate.shared.setRailWidth(nil, for: window) }
            super.viewWillMove(toWindow: newWindow)
        }
        private func report() {
            guard let window else { return }
            TabDragGate.shared.setRailWidth(width, for: window)
        }
    }
}

// MARK: - Toolbar window drag

/// In side-rail windows the toolbar sits at the top of the window, so dragging its empty space
/// moves the window and a double-click zooms it, as the title bar does. Its buttons and the
/// address field keep their clicks.
struct ToolbarWindowDrag: ViewModifier {
    let enabled: Bool
    let window: () -> NSWindow?
    @State private var tracker = WindowDragTracker()

    func body(content: Content) -> some View {
        content
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { _ in
                        guard let window = window() else { return }
                        tracker.begin(window)
                    }
                    .onEnded { _ in tracker.end() },
                including: enabled ? .all : .subviews
            )
            .gesture(
                TapGesture(count: 2).onEnded { if let window = window() { WindowTitlebarAction.perform(on: window) } },
                including: enabled ? .all : .subviews
            )
    }
}

/// One window move per press. It hands the press to the system drag (snapping and tiling); if
/// the system doesn't take it, it moves the window with the pointer itself until the button is up.
@MainActor
final class WindowDragTracker {
    private var active = false
    private var startMouse: NSPoint = .zero
    private var startOrigin: NSPoint = .zero
    private var startTime = Date()
    private weak var window: NSWindow?

    func begin(_ window: NSWindow) {
        if active {
            follow()
            return
        }
        guard let event = NSApp.currentEvent,
              event.type == .leftMouseDragged || event.type == .leftMouseDown else { return }
        active = true
        self.window = window
        startMouse = NSEvent.mouseLocation
        startOrigin = window.frame.origin
        startTime = Date()
        WindowDragSwizzle.drag(window, with: event)
        waitForRelease()
    }

    /// The system drag didn't move the window: follow the pointer by hand. It waits a moment
    /// first, so a system drag that is just starting isn't fought.
    private func follow() {
        guard let window else { return }
        if !moving {
            let mouse = NSEvent.mouseLocation
            guard window.frame.origin == startOrigin, Date().timeIntervalSince(startTime) > 0.12,
                  hypot(mouse.x - startMouse.x, mouse.y - startMouse.y) > 4 else { return }
        }
        moving = true
        let mouse = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(x: startOrigin.x + mouse.x - startMouse.x, y: startOrigin.y + mouse.y - startMouse.y))
    }
    private var moving = false

    func end() {
        active = false
        moving = false
    }

    private func waitForRelease() {
        if NSEvent.pressedMouseButtons & 1 == 0 {
            end()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated { self?.waitForRelease() }
        }
    }
}

// MARK: - Hover card beside the rail

extension TabHoverCard {
    /// Top-left corner for the card beside a collapsed rail's icon, in window coordinates: just
    /// right of it, level with its top, pulled up from the window's bottom edge.
    static func origin(beside tab: CGRect, in window: CGSize, gap: CGFloat = 10, margin: CGFloat = 8) -> CGPoint {
        let maxY = max(margin, window.height - 220 - margin)
        return CGPoint(x: tab.maxX + gap, y: min(max(margin, tab.minY), maxY))
    }
}
