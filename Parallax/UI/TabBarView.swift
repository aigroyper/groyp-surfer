import AppKit
import ObjectiveC
import SwiftUI
import UniformTypeIdentifiers

/// Slot sizes shared by the tab pills and the drag math.
enum TabMetrics {
    static let spacing: CGFloat = 4
    static let pinnedWidth: CGFloat = 44
    /// Widest an unpinned tab gets, with room to spare.
    static let openWidth: CGFloat = 200
    /// Narrowest an unpinned tab gets before the strip starts scrolling.
    static let minOpenWidth: CGFloat = 72
    /// Below this an inactive tab drops its close button, as Chrome does, to keep room for the title.
    static let closeButtonMinWidth: CGFloat = 96
    /// The new-tab button after the last tab.
    static let newTabWidth: CGFloat = 26
    /// Height of the strip across the top of the window, traffic lights included.
    static let barHeight: CGFloat = 42
    /// Room left of the first tab for the traffic lights.
    static let leadingInset: CGFloat = 78
    /// Gap above and below the tabs inside the strip.
    static let verticalInset: CGFloat = 6
    static let tabHeight: CGFloat = 30

    static func width(pinned: Bool, open: CGFloat = openWidth) -> CGFloat { pinned ? pinnedWidth : open }
    static func step(pinned: Bool, open: CGFloat = openWidth) -> CGFloat { width(pinned: pinned, open: open) + spacing }

    /// Unpinned tabs share the strip: full width while they fit, shrinking to `minOpenWidth`,
    /// and only then does the strip scroll.
    static func openWidth(available: CGFloat, openCount: Int, pinnedCount: Int) -> CGFloat {
        guard openCount > 0, available > 0 else { return openWidth }
        let fixed = CGFloat(pinnedCount) * step(pinned: true) + newTabWidth
        let each = (available - fixed) / CGFloat(openCount) - spacing
        return min(openWidth, max(minOpenWidth, floor(each)))
    }

    /// Width of every tab plus the new-tab button.
    static func contentWidth(openCount: Int, pinnedCount: Int, open: CGFloat) -> CGFloat {
        CGFloat(pinnedCount) * step(pinned: true) + CGFloat(openCount) * step(pinned: false, open: open) + newTabWidth
    }
}

/// Where a dragged tab sits, and how far its neighbors slide to open that slot.
enum TabDrag {
    static let liftThreshold: CGFloat = 4
    /// A tab this far outside its strip comes off it.
    static let detachDistance: CGFloat = 28
    /// A torn-off tab this close to its strip goes back to reordering. Less than
    /// `detachDistance`, so the tab doesn't flicker on and off at the boundary.
    static let reattachDistance: CGFloat = 14

    /// The tab strip across the top of a window frame, in screen coordinates.
    static func stripBand(of frame: NSRect) -> NSRect {
        NSRect(x: frame.minX, y: frame.maxY - TabMetrics.barHeight, width: frame.width, height: TabMetrics.barHeight)
    }

    /// How far `point` is outside `band`, or 0 inside it.
    static func distance(from point: NSPoint, to band: NSRect) -> CGFloat {
        let dx = max(band.minX - point.x, 0, point.x - band.maxX)
        let dy = max(band.minY - point.y, 0, point.y - band.maxY)
        return max(dx, dy)
    }

    /// True while a dragged tab belongs to its strip, with hysteresis between leaving and coming back.
    static func staysInStrip(distance: CGFloat, wasInStrip: Bool) -> Bool {
        distance <= (wasInStrip ? detachDistance : reattachDistance)
    }

    /// The slot a tab dropped onto another strip takes: after every tab of its own group
    /// (pinned or not) whose middle is left of the pointer. `mids` is nil for a tab not on screen.
    static func insertionIndex(pointerX: CGFloat, pinnedFlags: [Bool], mids: [CGFloat?], pinned: Bool) -> Int {
        let firstUnpinned = pinnedFlags.firstIndex(of: false) ?? pinnedFlags.count
        let before = pinnedFlags.indices.filter { index in
            guard pinnedFlags[index] == pinned, mids.indices.contains(index), let mid = mids[index] else { return false }
            return mid < pointerX
        }.count
        return (pinned ? 0 : firstUnpinned) + before
    }

    /// Frame for a window made from a torn-off tab: the same size as its old window, placed so
    /// the tab (first in the new strip) stays under the pointer where it was grabbed. The strip
    /// stays on `visible` (the screen minus the menu bar and Dock) so the window can be grabbed again.
    static func windowFrame(pointer: NSPoint, grab: NSPoint, size: NSSize, visible: NSRect?) -> NSRect {
        var origin = NSPoint(
            x: pointer.x - TabMetrics.leadingInset - grab.x,
            y: pointer.y + TabMetrics.verticalInset + grab.y - size.height
        )
        if let visible {
            origin.y = min(origin.y, visible.maxY - size.height)
            origin.y = max(origin.y, visible.minY + TabMetrics.barHeight - size.height)
            origin.x = min(max(origin.x, visible.minX - size.width + 120), visible.maxX - 120)
        }
        return NSRect(origin: origin, size: size)
    }

    static func targetIndex(from: Int, translation: CGFloat, lower: Int, upper: Int, step: CGFloat) -> Int {
        guard step > 0, upper >= lower else { return from }
        let limited = min(max(translation, CGFloat(lower - from) * step), CGFloat(upper - from) * step)
        let shift = Int((limited / step).rounded())
        return min(max(from + shift, lower), upper)
    }

    static func offset(index: Int, from: Int, translation: CGFloat, lower: Int, upper: Int, step: CGFloat) -> CGFloat {
        let target = targetIndex(from: from, translation: translation, lower: lower, upper: upper, step: step)
        let limited = min(max(translation, CGFloat(lower - from) * step), CGFloat(upper - from) * step)
        if index == from { return limited }
        if from < target, index > from, index <= target { return -step }
        if target < from, index >= target, index < from { return step }
        return 0
    }
}

struct TabBarView: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @State private var plusHovering = false
    @State private var receivingDrop = false
    /// Width the tabs can use, measured from the strip.
    @State private var stripWidth: CGFloat = 0

    private var pinnedCount: Int { store.visibleTabs.filter(\.isPinned).count }
    /// Unpinned tabs on screen. Tabs of a collapsed group take no room.
    private var openCount: Int { store.visibleTabs.count - pinnedCount }
    /// Room taken by group chips, which the tabs share the strip with.
    private var chipsWidth: CGFloat {
        store.groups.filter { group in store.tabs.contains { $0.groupID == group.id } }
            .reduce(0) { $0 + TabGroupChip.width(for: $1) + TabMetrics.spacing }
    }
    private var openWidth: CGFloat {
        TabMetrics.openWidth(available: stripWidth - chipsWidth, openCount: openCount, pinnedCount: pinnedCount)
    }
    /// True once even the narrowest tabs don't fit, so the strip scrolls and its edges fade.
    private var overflows: Bool {
        stripWidth > 0 && TabMetrics.contentWidth(openCount: openCount, pinnedCount: pinnedCount, open: openWidth) + chipsWidth > stripWidth + 0.5
    }

    /// Changes whenever a neighbor has to slide: the reorder slot, a tab leaving, or one arriving.
    private var layoutKey: [Int] {
        let drag = store.stripDrag
        return [drag.flatMap { store.reorderTarget(for: $0) } ?? -1, drag?.detached == true ? 1 : 0,
                store.incomingSlot?.index ?? -1]
    }

    var body: some View {
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: TabMetrics.spacing) {
                        ForEach(store.stripItems) { item in
                            switch item {
                            case .header(let group):
                                TabGroupChip(store: store, group: group)
                                    .id("group-\(group.id)")
                            case .tab(let tab):
                                let dragged = store.stripDrag?.tabID == tab.id
                                TabPill(
                                    store: store,
                                    tab: tab,
                                    width: TabMetrics.width(pinned: tab.isPinned, open: openWidth),
                                    isSelected: tab.id == store.selectedID,
                                    isDragging: dragged,
                                    inSplit: store.split(of: tab) != nil,
                                    splitShown: tab.id != store.selectedID && store.isShowing(tab)
                                )
                                .offset(x: store.dragOffset(for: tab.id))
                                // A tab carried out of the window leaves its slot empty until it comes back.
                                .opacity(dragged && store.stripDrag?.detached == true ? 0 : 1)
                                .animation(dragged && store.stripDrag?.detached != true ? nil : .easeOut(duration: 0.12), value: layoutKey)
                                .zIndex(dragged ? 1 : 0)
                                .id(tab.id)
                            }
                        }
                        // Sits right after the last tab and scrolls with the tabs.
                        // A plain SwiftUI button here is not an NSControl, so the strip's
                        // window drag was swallowing the first click.
                        TitlebarButton(help: "New Tab (⌘T)", onHover: { plusHovering = $0 }) { store.newTab() }
                            .frame(width: TabMetrics.newTabWidth, height: 26)
                            .background(theme.controlShape.strokeBorder(plusHovering ? theme.strokeStrong : .clear))
                            .overlay {
                                Icon(.plus, size: 14.5)
                                    .foregroundStyle(plusHovering ? theme.text : theme.textSecondary)
                                    .allowsHitTesting(false)
                            }
                            .offset(x: store.newTabButtonOffset)
                            .animation(.easeOut(duration: 0.12), value: layoutKey)
                            .id("newTab")
                    }
                    .padding(.vertical, TabMetrics.verticalInset)
                }
                .scrollDisabled(store.stripDrag != nil || store.incomingSlot != nil)
                // Fade both ends when tabs run past the strip, so it reads as scrollable.
                .mask {
                    LinearGradient(
                        stops: overflows
                            ? [.init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                               .init(color: .black, location: 0.96), .init(color: .clear, location: 1)]
                            : [.init(color: .black, location: 0), .init(color: .black, location: 1)],
                        startPoint: .leading, endPoint: .trailing)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { stripWidth = $0 }
                .onChange(of: openWidth, initial: true) { _, width in store.openTabWidth = width }
                .onChange(of: store.selectedID) { _, id in
                    if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
                }
            }
            // Top right: the private or Tor marker (only those windows are marked), hidden tabs,
            // and the profile avatar. The assistant toggle lives at the end of the toolbar.
            // Tab search moved to ⇧⌘A, ⋮ ▸ Tabs, and the hidden-tabs list.
            if store.profile.isTor {
                TorBadge()
            } else if store.profile.isPrivate {
                Text("PRIVATE")
                    .spaceLabel(10, tracking: 2.4)
                    .foregroundStyle(theme.warning)
                    .fixedSize()
                    .padding(.horizontal, 4)
            }
            HiddenTabsButton(store: store)
            StripCornerButton(help: "Profiles") { store.open(.profiles) } content: { _ in
                ProfileAvatar(info: store.app?.profiles.info(for: store.ownerProfile),
                              isPrivate: store.profile.isPrivate, size: 20)
            }
        }
        .padding(.leading, TabMetrics.leadingInset) // room for the traffic lights
        .padding(.trailing, 8)
        .frame(height: TabMetrics.barHeight)
        .background(receivingDrop ? theme.surfaceRaised : theme.window)
        .onDrop(of: [UTType.fileURL, UTType.url, UTType.plainText], isTargeted: $receivingDrop) { providers in
            LinkDrop.open(providers, opened: { url in
                store.newTab(url: url, select: true, focusAddressBar: false)
            }, files: { files in
                for file in files {
                    store.newTab(select: true, focusAddressBar: false).loadFile(file)
                }
            })
        }
    }
}

/// A small control at the right end of the strip. The strip sits in the title bar, so an
/// AppKit control takes the click (a SwiftUI button loses its first click to the window drag).
private struct StripCornerButton<Content: View>: View {
    @Environment(\.theme) private var theme
    let help: String
    let action: () -> Void
    @ViewBuilder let content: (Bool) -> Content
    @State private var hovering = false

    var body: some View {
        content(hovering)
            .frame(width: 28, height: 28)
            .background(theme.controlShape.fill(hovering ? theme.surfaceHover : .clear))
            .background {
                TitlebarButton(help: help, onHover: { hovering = $0 }, action: action)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(help)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

private struct TabPill: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    let width: CGFloat
    let isSelected: Bool
    let isDragging: Bool
    /// A pane of a split view: marked with the split glyph.
    var inSplit = false
    /// On screen as an unfocused pane of the split beside the selected tab.
    var splitShown = false
    @ObservedObject private var watches = TabWatches.shared
    @State private var hovering = false
    /// Tracked apart from `hovering`: the title's drag handle reports an exit when the pointer
    /// moves onto the close button, and the tab should still count as hovered there.
    @State private var closeHovering = false
    @State private var frame: CGRect = .zero

    private var tabHovered: Bool { hovering || closeHovering }

    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .leading) {
                HStack(spacing: 6) {
                    if showsIcon {
                        TabIcon(tab: tab)
                            .overlay { if tab.isAsleep { SleepRing(settings: store.settings) } }
                    }
                    if store.isAgentWorking(in: tab) {
                        Icon(.sparkles, size: 12)
                            .foregroundStyle(theme.accentInk)
                            .help("The assistant is working in this tab")
                            .accessibilityLabel("The assistant is working in this tab")
                    }
                    if !watches.watches(on: tab.id).isEmpty {
                        Icon(.eye, size: 12)
                            .foregroundStyle(theme.accentInk)
                            .help("Watched: " + watches.watches(on: tab.id).map(\.title).joined(separator: ", "))
                            .accessibilityLabel("Watched by the assistant")
                    }
                    if inSplit && !tab.isPinned {
                        Icon(.columns2, size: 12)
                            .foregroundStyle(isSelected || splitShown ? theme.text : theme.textTertiary)
                            .help("In a split view")
                            .accessibilityLabel("In a split view")
                    }
                    if !tab.isPinned {
                        Text(tab.displayTitle)
                            .font(theme.ui(TypeScale.body, .regular))
                            .foregroundStyle(isSelected || splitShown || tabHovered ? theme.text : theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.leading, tab.isPinned ? 8 : 10)
                .padding(.trailing, tab.isPinned && !showsAudio ? 8 : 0)
                // The tab strip sits in the transparent title bar. This handle takes the
                // click so a drag reorders the tab instead of moving the window.
                // Close and mute stay outside it, as later siblings.
                TabDragHandle(
                    tabID: tab.id,
                    onHover: { hovering = $0 },
                    onPress: { store.select(tab) },
                    onDragEvent: { TabDragSession.route($0, tab: tab, store: store) },
                    onContext: { event, view in
                        let menu = NSMenu()
                        if !tab.isPinned {
                            menu.addItem(menuItem("Add Tab to New Group") { store.addToNewGroup(tab) })
                            let others = store.groups.filter { $0.id != tab.groupID }
                            if !others.isEmpty {
                                let parent = NSMenuItem(title: "Add Tab to Group", action: nil, keyEquivalent: "")
                                let sub = NSMenu()
                                for group in others {
                                    let item = menuItem(group.title.isEmpty ? "Unnamed group" : group.title) {
                                        store.addTab(tab, to: group.id)
                                    }
                                    item.image = TabGroupChip.swatch(group.color)
                                    sub.addItem(item)
                                }
                                parent.submenu = sub
                                menu.addItem(parent)
                            }
                            if tab.groupID != nil {
                                menu.addItem(menuItem("Remove from Group") { store.removeFromGroup(tab) })
                            }
                            menu.addItem(.separator())
                        }
                        for item in splitMenuItems() { menu.addItem(item) }
                        menu.addItem(menuItem(tab.isPinned ? "Unpin Tab" : "Pin Tab") { store.togglePin(tab) })
                        menu.addItem(menuItem("Hide Tab") { store.hideTab(tab) })
                        if TabWatches.shared.isWatching(tab.id) {
                            menu.addItem(menuItem("Stop Watching") { TabWatches.shared.stopAll(on: tab.id) })
                        }
                        let mute = menuItem(tab.isAudioMuted ? "Unmute Site" : "Mute Site") { store.toggleMute(tab) }
                        mute.isEnabled = !tab.isStartPage
                        menu.addItem(mute)
                        menu.addItem(.separator())
                        menu.addItem(menuItem("Close Tab") { store.closeTab(tab) })
                        NSMenu.popUpContextMenu(menu, with: event, for: view)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

            if showsAudio || !tab.isPinned {
                HStack(spacing: 8) {
                    if showsAudio {
                        TitlebarButton(help: tab.isAudioMuted ? "Unmute Site" : "Mute Site", enabled: !tab.isStartPage) {
                            store.toggleMute(tab)
                        }
                        .frame(width: 16, height: 16)
                        .overlay {
                            Icon(tab.isAudioMuted ? .volumeX : .volume, size: 11)
                                .foregroundStyle(theme.textSecondary)
                                .allowsHitTesting(false)
                        }
                    }
                    if !tab.isPinned {
                        TabCloseButton(hovering: $closeHovering) { store.closeTab(tab) }
                            .opacity(showsClose ? 1 : 0)
                            .allowsHitTesting(showsClose)
                    }
                }
                .padding(.leading, 4)
                .padding(.trailing, tab.isPinned ? 8 : 4)
            }
        }
        .frame(width: width, height: TabMetrics.tabHeight)
        // Selected: a raised, softly outlined pill. Others are bare text that lifts on hover.
        .background(
            theme.cardShape.fill(isSelected ? theme.surfaceRaised
                                 : (splitShown ? theme.surfaceRaised.opacity(0.55) : (tabHovered ? theme.surfaceHover : .clear)))
        )
        .overlay(theme.cardShape.strokeBorder(isSelected ? theme.stroke : (splitShown ? theme.stroke.opacity(0.6) : .clear)))
        // A grouped tab carries its group's color along the bottom edge, as Chrome's group line.
        .overlay(alignment: .bottom) {
            if let group = store.group(of: tab) {
                Capsule().fill(group.color.color).frame(height: 2).padding(.horizontal, 10)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        .onChange(of: tabHovered) { _, now in store.hoverTab(now ? tab : nil, frame: frame) }
        .onChange(of: isDragging) { _, dragging in if dragging { store.hoverTab(nil, frame: frame) } }
        .contextMenu {
            if store.canOpenInSplit(tab) && !(store.isShowing(tab) && store.visibleSplit != nil) {
                Button(tab.id == store.selectedID ? "New Split View" : "Open in Split View") { store.openInSplit(tab) }
            }
            if store.split(of: tab) != nil {
                Button("Remove from Split View") { store.removeFromSplit(tab) }
                Button("Separate Split View") { store.separateSplit(containing: tab) }
            }
            Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") { store.togglePin(tab) }
            Button("Hide Tab") { store.hideTab(tab) }
            if watches.isWatching(tab.id) {
                Button("Stop Watching") { watches.stopAll(on: tab.id) }
            }
            Button("Duplicate Tab") { store.duplicateTab(tab) }
            Button(tab.isAudioMuted ? "Unmute Site" : "Mute Site") { store.toggleMute(tab) }
                .disabled(tab.isStartPage)
            Divider()
            Button("Close Other Tabs") { store.closeOtherTabs(keeping: tab) }
                .disabled(!store.tabs.contains { $0.id != tab.id && !$0.isPinned && !$0.isHiddenFromStrip })
            Button("Close Tab") { store.closeTab(tab) }
        }
        .shadow(color: isDragging ? Theme.shadowSmall.color : .clear, radius: isDragging ? 5 : 0, y: 1)
        .animation(.easeOut(duration: 0.12), value: tabHovered)
    }

    /// Split View entries for the tab's right-click menu, then a separator.
    private func splitMenuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        // "Open in Split View" puts this tab beside the selected one, as Arc does. On the selected
        // tab (or a pane already on screen) it starts or grows the split with a new tab.
        if store.canOpenInSplit(tab) {
            let shownPane = store.isShowing(tab) && store.visibleSplit != nil
            let title = tab.id == store.selectedID || shownPane ? "Add New Tab to Split View" : "Open in Split View"
            let item = menuItem(title) { shownPane ? store.addSplitPane() : store.openInSplit(tab) }
            item.image = Lucide.columns2.nsImage(size: 14)
            items.append(item)
        }
        if store.split(of: tab) != nil {
            items.append(menuItem("Remove from Split View") { store.removeFromSplit(tab) })
            items.append(menuItem("Separate Split View") { store.separateSplit(containing: tab) })
        }
        if !items.isEmpty { items.append(.separator()) }
        return items
    }

    /// Close shows only while the pointer is on the tab. A narrow inactive tab leaves it out
    /// to keep room for the title, as Chrome does; the active tab always offers it on hover.
    private var showsClose: Bool { tabHovered && (isSelected || width >= TabMetrics.closeButtonMinWidth) }

    private var showsAudio: Bool { !tab.isStartPage && (tab.isAudible || tab.isAudioMuted) }

    /// A blank new tab has no glyph, including one you came back to. Loading and other pages do.
    private var showsIcon: Bool { !tab.isStartPage || tab.internalPage != nil }
}

/// A tab's close button: a bare X that gets a background under the pointer and a stronger one
/// while pressed. The shape follows the theme's control radius (square at radius 0).
private struct TabCloseButton: View {
    @Environment(\.theme) private var theme
    @Binding var hovering: Bool
    let action: () -> Void
    @State private var pressed = false

    var body: some View {
        TitlebarButton(help: "Close Tab (⌘W)",
                       onHover: { hovering = $0; if !$0 { pressed = false } },
                       onPressChange: { pressed = $0 },
                       action: action)
            .frame(width: 22, height: 22)
            .background(theme.controlShape.fill(fill).allowsHitTesting(false))
            .overlay {
                Icon(.x, size: 12)
                    .foregroundStyle(hovering ? theme.text : theme.textSecondary)
                    .allowsHitTesting(false)
            }
    }

    private var fill: Color {
        if pressed { return theme.text.opacity(0.18) }
        return hovering ? theme.text.opacity(0.09) : .clear
    }
}

/// Holds a menu action for the life of the menu. `NSMenuItem.target` does not retain.
private final class MenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire(_ sender: Any?) { run() }
}

private func menuItem(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
    let action = MenuAction(run)
    let item = NSMenuItem(title: title, action: #selector(MenuAction.fire(_:)), keyEquivalent: "")
    item.target = action
    item.representedObject = action
    return item
}

struct TabIcon: View {
    @Environment(\.theme) private var theme
    @ObservedObject var tab: BrowserTab

    var body: some View {
        Group {
            if let page = tab.internalPage {
                Icon(page.symbol, size: 13).foregroundStyle(theme.textSecondary)
            } else if tab.isLoading && tab.favicon == nil {
                ProgressView().controlSize(.mini).scaleEffect(0.8)
            } else if let icon = tab.favicon {
                Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .clipShape(Rectangle())
            } else if GrokLink.isGrok(tab.displayURL) {
                Icon(.sparkles, size: 13).foregroundStyle(theme.glowDiagonal)
            } else {
                Icon(.globe, size: 13).foregroundStyle(theme.textTertiary)
            }
        }
        .frame(width: 15, height: 15)
        // A sleeping tab's page is unloaded. Its icon fades, as in Chrome.
        .opacity(tab.isAsleep ? 0.45 : 1)
    }
}

/// Chrome's discard ring: a dashed circle around a sleeping tab's icon, when Settings ▸
/// Performance has it on.
struct SleepRing: View {
    @Environment(\.theme) private var theme
    @ObservedObject var settings: BrowserSettings

    var body: some View {
        if settings.sleepingTabRing {
            Circle()
                .strokeBorder(theme.textSecondary, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                .frame(width: 21, height: 21)
                .accessibilityLabel("Sleeping")
        }
    }
}

/// Chrome's tab hover card, shown right under the hovered tab: the title, the site, a picture of
/// an inactive page, and a footer with the tab's memory use (or that it is sleeping).
struct TabHoverCard: View {
    @Environment(\.theme) private var theme
    @ObservedObject var tab: BrowserTab
    let isSelected: Bool

    static let width: CGFloat = 240

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(tab.displayTitle)
                    .font(theme.ui(TypeScale.footnote, .semibold))
                    .foregroundStyle(theme.text)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let site = siteText {
                    Text(site)
                        .font(theme.ui(TypeScale.caption))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 11)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !isSelected, let image = tab.previewImage {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: Self.width, height: 135, alignment: .top)
                    .clipped()
                    .opacity(tab.isAsleep ? 0.6 : 1)
            }
            if let footer {
                Rectangle().fill(theme.stroke).frame(height: 1)
                footer
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.text.opacity(0.03))
            }
        }
        .frame(width: Self.width, alignment: .leading)
        .background(theme.surfaceRaised)
        .clipShape(theme.cardShape)
        .overlay(theme.cardShape.strokeBorder(theme.stroke))
        .themeShadow()
        .allowsHitTesting(false)
    }

    private var footer: AnyView? {
        if tab.isAsleep {
            return AnyView(row(.moon, "Sleeping to save memory", theme.textSecondary))
        }
        guard let bytes = TabMemory.footprint(of: tab) else { return nil }
        return AnyView(row(.gauge, "Memory usage: \(TabMemory.format(bytes))",
                           bytes > TabMemory.warningBytes ? theme.warning : theme.textSecondary))
    }

    private func row(_ icon: Lucide, _ text: String, _ color: Color) -> some View {
        HStack(spacing: 7) {
            Icon(icon, size: 12)
            Text(text).font(theme.ui(TypeScale.caption))
        }
        .foregroundStyle(color)
    }

    private var siteText: String? {
        if let page = tab.internalPage { return page.url.absoluteString }
        guard let url = tab.displayURL else { return nil }
        return Self.site(of: url)
    }

    /// The site as Chrome's card names it: the bare host ("x.com"), without "www.".
    /// Pages with no host (files, data URLs) show their full address.
    static func site(of url: URL) -> String {
        guard let host = url.host(percentEncoded: false), !host.isEmpty else { return HostDisplay.string(for: url) }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Top-left corner for the card in window coordinates: flush with the tab's left edge and just
    /// under it, pulled in from the window's right edge so it never spills out.
    static func origin(below tab: CGRect, in window: CGSize, gap: CGFloat = 4, margin: CGFloat = 8) -> CGPoint {
        let maxX = max(margin, window.width - width - margin)
        return CGPoint(x: min(max(margin, tab.minX), maxX), y: tab.maxY + gap)
    }
}

/// A tab group's label in the strip. Click collapses or expands the group; right-click (or a
/// click on an unnamed group's dot while it's new) opens the editor: name, color and actions.
struct TabGroupChip: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    let group: TabGroup
    @State private var hovering = false

    var body: some View {
        let editing = Binding(get: { store.editingGroupID == group.id },
                              set: { if !$0, store.editingGroupID == group.id { store.editingGroupID = nil } })
        TitlebarButton(help: group.collapsed ? "Expand group" : "Collapse group",
                       onHover: { hovering = $0 },
                       onRightClick: { _, _ in store.editingGroupID = group.id }) {
            store.toggleCollapsed(group.id)
        }
        .frame(width: Self.width(for: group), height: 22)
        .overlay {
            HStack(spacing: 5) {
                if group.title.isEmpty {
                    Rectangle().fill(group.color.color).frame(width: 10, height: 10)
                } else {
                    Text(group.title)
                        .font(theme.ui(11, .semibold))
                        .foregroundStyle(Color.black.opacity(0.85))
                        .lineLimit(1)
                }
                if group.collapsed {
                    Text("\(store.tabs(in: group.id).count)")
                        .font(theme.dataMono(10))
                        .foregroundStyle(group.title.isEmpty ? theme.textSecondary : Color.black.opacity(0.7))
                }
            }
            .padding(.horizontal, group.title.isEmpty ? 0 : 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.controlShape.fill(group.title.isEmpty ? Color.clear : group.color.color.opacity(hovering ? 1 : 0.9)))
            .overlay(theme.controlShape.strokeBorder(group.title.isEmpty ? group.color.color.opacity(hovering ? 1 : 0.6) : .clear))
            .allowsHitTesting(false)
        }
        .windowPopup(isPresented: editing, alignment: .leading) {
            TabGroupEditor(store: store, groupID: group.id)
        }
        .accessibilityLabel("Tab group \(group.title.isEmpty ? group.color.label : group.title)")
    }

    static func width(for group: TabGroup) -> CGFloat {
        guard !group.title.isEmpty else { return group.collapsed ? 40 : 24 }
        let text = CGFloat(min(group.title.count, 18)) * 6.6 + 18
        return min(140, text + (group.collapsed ? 18 : 0))
    }

    /// A square of the group's color for menus.
    static func swatch(_ color: TabGroupColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 10, height: 10))
        image.lockFocus()
        NSColor(color.color).setFill()
        NSRect(x: 0, y: 0, width: 10, height: 10).fill()
        image.unlockFocus()
        return image
    }
}

/// Chrome's group editor bubble: name, color, and New Tab in Group / Ungroup / Close Group.
struct TabGroupEditor: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    let groupID: UUID
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        let group = store.groups.first { $0.id == groupID }
        VStack(alignment: .leading, spacing: 12) {
            TextField("Name this group", text: $name)
                .textFieldStyle(.plain)
                .font(theme.ui(TypeScale.callout))
                .foregroundStyle(theme.text)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .overlay(theme.controlShape.strokeBorder(focused ? theme.text.opacity(0.85) : theme.stroke))
                .focused($focused)
                .onSubmit { store.editingGroupID = nil }
                .onChange(of: name) { _, value in store.updateGroup(groupID) { $0.title = value } }
            HStack(spacing: 6) {
                ForEach(TabGroupColor.allCases) { color in
                    Button { store.updateGroup(groupID) { $0.color = color } } label: {
                        Rectangle().fill(color.color)
                            .frame(width: 20, height: 20)
                            .overlay(theme.controlShape.strokeBorder(theme.text, lineWidth: group?.color == color ? 2 : 0).padding(-3))
                    }
                    .buttonStyle(.plain)
                    .help(color.label)
                    .accessibilityLabel(color.label)
                }
            }
            .padding(.vertical, 3)
            Rectangle().fill(theme.stroke).frame(height: 1)
            VStack(alignment: .leading, spacing: 2) {
                row("New Tab in Group", .plus) { store.editingGroupID = nil; store.newTab(inGroup: groupID) }
                row("Ungroup", .pictureInPicture) { store.ungroup(groupID) }
                row("Close Group", .squareX) { store.closeGroup(groupID) }
            }
        }
        .padding(14)
        .frame(width: 280)
        .background(theme.surface)
        .onAppear {
            name = group?.title ?? ""
            focused = true
        }
    }

    private func row(_ title: String, _ symbol: Lucide, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Icon(symbol, size: 15).frame(width: 16).foregroundStyle(theme.textSecondary)
                Text(title).font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.text)
                Spacer()
            }
            .padding(.horizontal, 6).padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(BrowserPageRowStyle())
    }
}
