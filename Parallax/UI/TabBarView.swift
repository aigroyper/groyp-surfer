import AppKit
import ObjectiveC
import SwiftUI
import UniformTypeIdentifiers

/// Slot sizes shared by the tab pills and the drag math.
enum TabMetrics {
    static let spacing: CGFloat = 4
    static let pinnedWidth: CGFloat = 44
    /// Widest an unpinned tab gets, with room to spare.
    static let openWidth: CGFloat = 196
    /// Narrowest an unpinned tab gets before the strip starts scrolling.
    static let minOpenWidth: CGFloat = 100
    /// The new-tab button after the last tab.
    static let newTabWidth: CGFloat = 26
    /// Height of the strip across the top of the window, traffic lights included.
    static let barHeight: CGFloat = 42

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
    @ObservedObject var store: TabStore
    @State private var draggingID: UUID?
    @State private var dragTranslation: CGFloat = 0
    @State private var dragToken = 0
    @State private var plusHovering = false
    @State private var receivingDrop = false
    /// Width the tabs can use, measured from the strip.
    @State private var stripWidth: CGFloat = 0

    private var pinnedCount: Int { store.tabs.filter(\.isPinned).count }
    private var openCount: Int { store.tabs.count - pinnedCount }
    private var openWidth: CGFloat {
        TabMetrics.openWidth(available: stripWidth, openCount: openCount, pinnedCount: pinnedCount)
    }
    /// True once even the narrowest tabs don't fit, so the strip scrolls and its edges fade.
    private var overflows: Bool {
        stripWidth > 0 && TabMetrics.contentWidth(openCount: openCount, pinnedCount: pinnedCount, open: openWidth) > stripWidth + 0.5
    }

    var body: some View {
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: TabMetrics.spacing) {
                        ForEach(store.tabs) { tab in
                            TabPill(
                                store: store,
                                tab: tab,
                                width: TabMetrics.width(pinned: tab.isPinned, open: openWidth),
                                isSelected: tab.id == store.selectedID,
                                isDragging: draggingID == tab.id,
                                onDragChanged: { updateDrag(of: tab, translation: $0) },
                                onDragEnded: { finishDrag(of: tab.id, translation: $0) }
                            )
                            .offset(x: slotOffset(for: tab.id))
                            .animation(draggingID == tab.id ? nil : .easeOut(duration: 0.12), value: draggedSlot)
                            .zIndex(draggingID == tab.id ? 1 : 0)
                            .id(tab.id)
                        }
                        // Sits right after the last tab and scrolls with the tabs.
                        // A plain SwiftUI button here is not an NSControl, so the strip's
                        // window drag was swallowing the first click.
                        TitlebarButton(help: "New Tab (⌘T)", onHover: { plusHovering = $0 }) { store.newTab() }
                            .frame(width: TabMetrics.newTabWidth, height: 26)
                            .background(Rectangle().strokeBorder(plusHovering ? Theme.strokeStrong : .clear))
                            .overlay {
                                Image(systemName: "plus")
                                    .font(.system(size: 12, weight: .regular))
                                    .foregroundStyle(plusHovering ? Theme.text : Theme.textSecondary)
                                    .allowsHitTesting(false)
                            }
                            .id("newTab")
                    }
                    .padding(.vertical, 6)
                }
                .scrollDisabled(draggingID != nil)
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
                .onChange(of: store.selectedID) { _, id in
                    if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
                }
            }
        }
        .padding(.leading, 78) // room for the traffic lights
        .padding(.trailing, 10)
        .overlay(alignment: .trailing) {
            if store.profile != .personal {
                Text(store.profile.label.uppercased())
                    .spaceLabel(10, tracking: 2.4)
                    .foregroundStyle(store.profile == .private ? Theme.warning : Theme.textSecondary)
                    .padding(.trailing, 12)
            }
        }
        .frame(height: TabMetrics.barHeight)
        .background(receivingDrop ? Theme.surfaceRaised : Theme.window)
        .onDrop(of: [UTType.url, UTType.plainText], isTargeted: $receivingDrop) { providers in
            LinkDrop.open(providers) { url in
                store.newTab(url: url, select: true, focusAddressBar: false)
            }
        }
    }

    private var draggedSlot: Int? {
        guard let draggingID,
              let from = store.tabs.firstIndex(where: { $0.id == draggingID }) else { return nil }
        let pinned = store.tabs[from].isPinned
        let range = groupRange(pinned: pinned)
        return TabDrag.targetIndex(
            from: from,
            translation: dragTranslation,
            lower: range.lower,
            upper: range.upper,
            step: TabMetrics.step(pinned: pinned, open: openWidth)
        )
    }

    private func slotOffset(for id: UUID) -> CGFloat {
        guard let draggingID,
              let from = store.tabs.firstIndex(where: { $0.id == draggingID }),
              let index = store.tabs.firstIndex(where: { $0.id == id }) else { return 0 }
        let pinned = store.tabs[from].isPinned
        let range = groupRange(pinned: pinned)
        return TabDrag.offset(
            index: index,
            from: from,
            translation: dragTranslation,
            lower: range.lower,
            upper: range.upper,
            step: TabMetrics.step(pinned: pinned, open: openWidth)
        )
    }

    private func groupRange(pinned: Bool) -> (lower: Int, upper: Int) {
        let indexes = store.tabs.indices.filter { store.tabs[$0].isPinned == pinned }
        return (indexes.first ?? 0, indexes.last ?? 0)
    }

    private func updateDrag(of tab: BrowserTab, translation: CGFloat) {
        if draggingID != tab.id {
            dragToken += 1
            draggingID = tab.id
            store.select(tab)
        }
        dragTranslation = translation
    }

    /// Slide the dragged tab into its slot, then commit that order with no second animation.
    private func finishDrag(of id: UUID, translation: CGFloat) {
        guard draggingID == id,
              let from = store.tabs.firstIndex(where: { $0.id == id }) else {
            clearDrag()
            return
        }
        let pinned = store.tabs[from].isPinned
        let range = groupRange(pinned: pinned)
        let step = TabMetrics.step(pinned: pinned, open: openWidth)
        let target = TabDrag.targetIndex(
            from: from,
            translation: translation,
            lower: range.lower,
            upper: range.upper,
            step: step
        )
        let token = dragToken
        let shift = target - from
        // Commit the new order immediately, and keep the same pixels under the pointer
        // by pulling the drag offset back by the distance the slot just moved.
        var snap = Transaction()
        snap.disablesAnimations = true
        withTransaction(snap) {
            if shift != 0 { store.moveTab(id, to: target) }
            dragTranslation = translation - CGFloat(shift) * step
        }
        withAnimation(.easeOut(duration: 0.12)) {
            dragTranslation = 0
        } completion: {
            guard token == dragToken else { return }
            draggingID = nil
            dragTranslation = 0
        }
    }

    private func clearDrag() {
        draggingID = nil
        dragTranslation = 0
    }
}

private struct TabPill: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    let width: CGFloat
    let isSelected: Bool
    let isDragging: Bool
    var onDragChanged: (CGFloat) -> Void
    var onDragEnded: (CGFloat) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .leading) {
                HStack(spacing: 8) {
                    if showsIcon {
                        TabIcon(tab: tab)
                    }
                    if !tab.isPinned {
                        Text(tab.displayTitle)
                            .spaceLabel(10.5, tracking: 1.1, weight: isSelected ? .semibold : .medium)
                            .foregroundStyle(isSelected ? Theme.text : (hovering ? Theme.textSecondary : Theme.textTertiary))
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
                    onHover: { hovering = $0 },
                    onPress: { store.select(tab) },
                    onDrag: onDragChanged,
                    onEnd: onDragEnded,
                    onContext: { event, view in
                        let menu = NSMenu()
                        menu.addItem(menuItem(tab.isPinned ? "Unpin Tab" : "Pin Tab") { store.togglePin(tab) })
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
                            Image(systemName: tab.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Theme.textSecondary)
                                .allowsHitTesting(false)
                        }
                    }
                    if !tab.isPinned {
                        TitlebarButton(help: "Close Tab (⌘W)") { store.closeTab(tab) }
                            .frame(width: 16, height: 16)
                            .background(Rectangle().strokeBorder(hovering ? Theme.strokeStrong : .clear))
                            .overlay {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(Theme.textSecondary)
                                    .allowsHitTesting(false)
                            }
                            .opacity(isSelected || hovering ? 1 : 0)
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, tab.isPinned ? 8 : 6)
            }
        }
        .frame(width: width, height: 30)
        .background(
            LinearGradient(colors: [Theme.text.opacity(isSelected ? 0.0 : 0), Theme.text.opacity(isSelected ? 0.07 : (hovering ? 0.035 : 0))],
                           startPoint: .top, endPoint: .bottom)
        )
        // Selected tab: a bright bar along the bottom edge, like a lit console key.
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Theme.text)
                .frame(height: isSelected ? 2 : 1)
                .opacity(isSelected ? 1 : (hovering ? 0.3 : 0))
                .shadow(color: Theme.text.opacity(isSelected ? 0.5 : 0), radius: 4)
        }
        .overlay(alignment: .trailing) {
            Rectangle().fill(Theme.stroke).frame(width: 1, height: 14)
                .opacity(isSelected ? 0 : 1)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(tab.displayURL?.absoluteString ?? "New Tab")
        .contextMenu {
            Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") { store.togglePin(tab) }
            Button("Duplicate Tab") { store.duplicateTab(tab) }
            Button(tab.isAudioMuted ? "Unmute Site" : "Mute Site") { store.toggleMute(tab) }
                .disabled(tab.isStartPage)
            Divider()
            Button("Close Other Tabs") { store.closeOtherTabs(keeping: tab) }
                .disabled(!store.tabs.contains { $0.id != tab.id && !$0.isPinned })
            Button("Close Tab") { store.closeTab(tab) }
        }
        .shadow(color: isDragging ? Theme.shadowSmall.color : .clear, radius: isDragging ? 5 : 0, y: 1)
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    private var showsAudio: Bool { !tab.isStartPage && (tab.isAudible || tab.isAudioMuted) }

    /// A blank new tab has no glyph, including one you came back to. Loading and other pages do.
    private var showsIcon: Bool { !tab.isStartPage }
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

private struct TabIcon: View {
    @ObservedObject var tab: BrowserTab

    var body: some View {
        Group {
            if tab.isLoading && tab.favicon == nil {
                ProgressView().controlSize(.mini).scaleEffect(0.8)
            } else if let icon = tab.favicon {
                Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .clipShape(Rectangle())
            } else if GrokLink.isGrok(tab.displayURL) {
                Image(systemName: "sparkle").foregroundStyle(Theme.glowDiagonal)
                    .font(.system(size: 11, weight: .semibold))
            } else {
                Image(systemName: "globe").foregroundStyle(Theme.textTertiary)
                    .font(.system(size: 11))
            }
        }
        .frame(width: 15, height: 15)
    }
}
