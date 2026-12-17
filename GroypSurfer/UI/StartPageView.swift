import SwiftUI
import AppKit

/// The local new-tab page, rendered natively (no web content). Top to bottom, each part only while
/// Settings ▸ New Tab shows it: the time, the search box, the shortcut tiles and recent pages.
/// With every part off the page is just the theme's backdrop.
struct StartPageView: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @State private var keyMonitor: Any?
    /// The add/edit dialog, drawn over the page.
    @State private var editing: ShortcutEditTarget?
    @ObservedObject private var siteArt = SiteArtStore.shared
    /// Drag to rearrange: the tile being moved, where it was grabbed, and where the pointer is.
    @State private var drag: ShortcutDrag?
    /// A drag ends with a mouse-up over the tile; that release must not also open the site.
    @State private var suppressOpenUntil = Date.distantPast

    /// The column the search box and recent pages share.
    private static let columnWidth: CGFloat = 680
    /// The widest a row of shortcut tiles may be.
    private static let gridWidth: CGFloat = 720

    var body: some View {
        ZStack {
            ThemeBackdrop()
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        sections
                            // Sit a little above true center, where the eye expects it.
                            .padding(.bottom, min(geo.size.height * 0.08, 72))
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 40)
                    .padding(.horizontal, 32)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            if let editing {
                ShortcutEditor(settings: settings, target: editing) { self.editing = nil }
                    .id(editing.id)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: editing)
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: layoutKey)
        .environment(\.colorScheme, inkScheme ?? colorScheme)
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .debugOpenShortcutEditor)) { _ in editing = .add }
        #endif
        .onAppear(perform: installShortcutKeys)
        .onDisappear(perform: removeShortcutKeys)
    }

    @Environment(\.colorScheme) private var colorScheme

    /// Over a backdrop, use the palette whose text reads on it: dark ink on a pale backdrop, light ink otherwise.
    private var inkScheme: ColorScheme? {
        let bg = theme.spec.background
        switch bg.kind {
        case .none: return nil
        case .image: return .dark
        case .color, .gradient:
            let mid = bg.kind == .color ? bg.color.luminance : (bg.color.luminance + bg.gradientEnd.luminance) / 2
            // Dimming darkens the backdrop toward black.
            return mid * (1 - bg.dim) > 0.35 ? .light : .dark
        }
    }

    /// Changes when a part is switched on or off, so the rest glides to its new place.
    private var layoutKey: [String] {
        [settings.showStartClock, settings.showStartSearch, settings.showStartShortcuts, settings.showStartRecents]
            .map { $0 ? "1" : "0" } + [settings.shortcutSize.rawValue]
    }

    /// Recent pages need a history: private and Tor windows keep none.
    private var recentsHistory: HistoryStore? {
        settings.showStartRecents && !store.profile.isPrivate ? store.history : nil
    }

    private var sections: some View {
        VStack(spacing: 0) {
            if settings.showStartClock {
                clock
                    .padding(.bottom, settings.showStartSearch ? 28 : 44)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
            if settings.showStartSearch {
                NewTabSearchBox(store: store, settings: settings)
                    .frame(maxWidth: Self.columnWidth)
                    .padding(.bottom, 44)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if settings.showStartShortcuts {
                shortcutsGrid
                    .padding(.bottom, 44)
                    .transition(.opacity)
            }
            if let history = recentsHistory {
                NewTabRecents(store: store, history: history)
                    .frame(maxWidth: Self.columnWidth)
                    .padding(.bottom, 44)
                    .transition(.opacity)
            }
        }
        // The last part's bottom gap is not part of the centered block.
        .padding(.bottom, -44)
    }

    // MARK: Time

    /// Just the time, large, in the title font. Updates each minute.
    private var clock: some View {
        TimelineView(.everyMinute) { context in
            Text(StartClock.text(context.date))
                .font(theme.display(68))
                .monospacedDigit()
                .foregroundStyle(theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText())
                .animation(.easeOut(duration: 0.3), value: StartClock.text(context.date))
        }
        .accessibilityLabel("Time")
    }

    // MARK: Shortcuts

    private static let gridSpace = "shortcutGrid"

    private func metrics() -> ShortcutGridMetrics {
        ShortcutGridMetrics(count: settings.startShortcuts.count + (settings.shortcutsFull ? 0 : 1),
                            size: settings.shortcutSize, maxWidth: Self.gridWidth)
    }

    private func art(for s: StartShortcut) -> SiteArt? {
        settings.showSiteArt ? siteArt.art(for: s.url) : nil
    }

    private var shortcutsGrid: some View {
        let m = metrics()
        let shortcuts = settings.startShortcuts
        let tile = settings.shortcutSize.tile
        return ZStack(alignment: .topLeading) {
            ForEach(Array(shortcuts.enumerated()), id: \.element.id) { index, s in
                let f = m.frame(index)
                ShortcutTile(shortcut: s, art: art(for: s), tile: tile,
                             edit: { editing = .edit(s.id) }) {
                    guard drag == nil, Date() >= suppressOpenUntil else { return }
                    // ⌘-click opens a background tab, ⇧⌘-click a foreground one, as on bookmarks and links.
                    openFromBrowserPage(s.url, store: store)
                }
                .frame(width: f.width, height: f.height)
                // Site icons are fetched outside any window's proxy: Tor windows show only what is cached.
                .task(id: s.url) { if settings.showSiteArt && !store.isTor { siteArt.request(s.url) } }
                // While held, the tile's slot stays (so the others make room) but the floating copy
                // below draws it, pinned to the pointer.
                .opacity(drag?.id == s.id ? 0.001 : 1)
                // Drag a tile onto another to take its place. A plain gesture, not a system drag,
                // so the page's web view underneath can't swallow the drop.
                .simultaneousGesture(
                    DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.gridSpace))
                        .onChanged { value in dragChanged(s.id, value) }
                        .onEnded { _ in dragEnded() }
                )
                .contextMenu {
                    Button("Open in New Tab") { store.newTab(url: s.url, after: store.selectedTab, focusAddressBar: false) }
                    Divider()
                    Button("Edit…") { editing = .edit(s.id) }
                    Button("Remove") { settings.removeShortcut(id: s.id) }
                }
                .offset(x: f.minX, y: f.minY)
            }
            if !settings.shortcutsFull {
                let f = m.frame(shortcuts.count)
                AddShortcutTile(tile: tile, alone: shortcuts.isEmpty) { editing = .add }
                    .frame(width: f.width, height: f.height)
                    .offset(x: f.minX, y: f.minY)
            }
            heldTile(m)
        }
        .frame(width: m.size.width, height: m.size.height, alignment: .topLeading)
        .coordinateSpace(.named(Self.gridSpace))
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: shortcuts.map(\.id))
    }

    /// The tile being dragged, pinned to the pointer and outside the grid's reorder animation.
    @ViewBuilder private func heldTile(_ m: ShortcutGridMetrics) -> some View {
        if let drag, let s = settings.startShortcuts.first(where: { $0.id == drag.id }) {
            let x = drag.location.x - drag.grab.width, y = drag.location.y - drag.grab.height
            if x.isFinite, y.isFinite {
                ShortcutTile(shortcut: s, art: art(for: s), tile: settings.shortcutSize.tile, held: true) {}
                    .frame(width: m.item.width, height: m.item.height)
                    .scaleEffect(1.06)
                    .offset(x: x, y: y)
                    .allowsHitTesting(false)
                    .transaction { $0.animation = nil }
            }
        }
    }

    private func dragChanged(_ id: String, _ value: DragGesture.Value) {
        guard value.location.x.isFinite, value.location.y.isFinite,
              value.startLocation.x.isFinite, value.startLocation.y.isFinite else { return }
        let m = metrics()
        let shortcuts = settings.startShortcuts
        if drag == nil {
            guard let index = shortcuts.firstIndex(where: { $0.id == id }) else { return }
            let frame = m.frame(index)
            drag = ShortcutDrag(id: id, grab: CGSize(width: value.startLocation.x - frame.minX,
                                                     height: value.startLocation.y - frame.minY),
                                location: value.location)
        }
        drag?.location = value.location
        // The tile under the pointer gives up its slot; the ones between shift by one.
        if let target = m.index(at: value.location, among: shortcuts.count),
           let from = shortcuts.firstIndex(where: { $0.id == id }), target != from {
            settings.moveShortcut(id: id, onto: shortcuts[target].id)
        }
    }

    private func dragEnded() {
        suppressOpenUntil = Date().addingTimeInterval(0.35)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { drag = nil }
    }

    // MARK: Keys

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
}

struct ShortcutDrag: Equatable {
    var id: String
    /// Pointer position inside the tile when the drag began.
    var grab: CGSize
    var location: CGPoint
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

/// A shortcut tile: the site's icon in a box with the theme's card corners, its name below.
private struct ShortcutTile: View {
    @Environment(\.theme) private var theme
    let shortcut: StartShortcut
    /// The site's own icon, when Settings ▸ New Tab allows fetching it and one was found.
    var art: SiteArt?
    let tile: CGFloat
    /// Drawn under the pointer while dragging.
    var held = false
    var edit: (() -> Void)?
    let action: () -> Void
    @State private var hovering = false

    private var lifted: Bool { hovering || held }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                box
                Text(shortcut.title)
                    .font(theme.ui(labelSize))
                    .foregroundStyle(lifted ? theme.text : theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) {
            if hovering, !held, let edit {
                TileEditButton(action: edit)
                    .offset(x: tile / 2 - 1, y: -7)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .onHover { hovering = $0 }
        .help("Open \(shortcut.subtitle)")
        .accessibilityLabel(shortcut.title)
        .accessibilityHint("Opens \(shortcut.subtitle)")
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: hovering)
        .animation(.easeOut(duration: 0.3), value: art)
    }

    private var labelSize: CGFloat { tile < 50 ? 11.5 : tile < 64 ? 12.5 : 13.5 }

    private var box: some View {
        glyph
            .frame(width: tile, height: tile)
            .background(theme.cardShape.fill(lifted ? theme.surfaceRaised : theme.surface))
            .overlay(theme.cardShape.strokeBorder(lifted ? theme.strokeStrong : theme.stroke))
            .shadow(color: .black.opacity(lifted ? 0.55 : 0), radius: held ? 20 : 12, y: held ? 10 : 6)
            .scaleEffect(hovering && !held ? 1.05 : 1)
            .offset(y: hovering && !held ? -2 : 0)
    }

    @ViewBuilder private var glyph: some View {
        if let icon = art?.icon {
            let plate = IconTone.needsLightPlate(icon)
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                // A dark mark on a clear background (GitHub's) would vanish on black: give it a light plate.
                .frame(width: tile * (plate ? 0.36 : 0.5), height: tile * (plate ? 0.36 : 0.5))
                .frame(width: tile * 0.5, height: tile * 0.5)
                .background(plate ? Color.white.opacity(0.92) : .clear)
                .clipShape(RoundedRectangle(cornerRadius: theme.radius.control * 0.8, style: .continuous))
        } else if shortcut.usesAFMark {
            Text("AF")
                .font(.system(size: tile * 0.32, weight: .black))
                .tracking(-0.5)
                .foregroundStyle(lifted ? theme.text : theme.textSecondary)
        } else {
            Text(String(shortcut.title.first ?? "?").uppercased())
                .font(theme.display(tile * 0.42))
                .foregroundStyle(lifted ? theme.text : theme.textSecondary)
        }
    }
}

/// The small pencil that appears on a tile's corner on hover.
private struct TileEditButton: View {
    @Environment(\.theme) private var theme
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Icon(.pencil, size: 10)
                .foregroundStyle(hovering ? theme.text : theme.textSecondary)
                .frame(width: 20, height: 20)
                .background(theme.controlShape.fill(theme.surfaceRaised))
                .overlay(theme.controlShape.strokeBorder(hovering ? theme.strokeStrong : theme.stroke))
                .contentShape(theme.controlShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Edit shortcut")
        .accessibilityLabel("Edit shortcut")
    }
}

/// The last tile: a dashed box with a plus. Opens the add dialog.
private struct AddShortcutTile: View {
    @Environment(\.theme) private var theme
    let tile: CGFloat
    /// The only tile on the page: name it in full.
    var alone = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Icon(.plus, size: max(14, tile * 0.3))
                    .foregroundStyle(hovering ? theme.accentInk : theme.textTertiary)
                    .frame(width: tile, height: tile)
                    .background(theme.cardShape.fill(hovering ? theme.surface : .clear))
                    .overlay(theme.cardShape.strokeBorder(hovering ? theme.accentInk.opacity(0.6) : theme.strokeStrong,
                                                          style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                    .scaleEffect(hovering ? 1.05 : 1)
                    .offset(y: hovering ? -2 : 0)
                Text(alone ? "Add shortcut" : "Add")
                    .font(theme.ui(tile < 50 ? 11.5 : tile < 64 ? 12.5 : 13.5))
                    .foregroundStyle(hovering ? theme.text : theme.textTertiary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .opacity(hovering || alone ? 1 : 0.6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Add a shortcut to the New Tab page")
        .accessibilityLabel("Add shortcut")
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: hovering)
    }
}

// MARK: - Add / edit a shortcut

enum ShortcutEditTarget: Equatable, Identifiable {
    case add
    case edit(String)
    var id: String {
        switch self {
        case .add: "add"
        case .edit(let id): "edit:" + id
        }
    }
}

/// Name and address for a new or existing tile, in a card over the page (never a separate window).
private struct ShortcutEditor: View {
    @Environment(\.theme) private var theme
    @ObservedObject var settings: BrowserSettings
    let target: ShortcutEditTarget
    let close: () -> Void
    @State private var name = ""
    @State private var address = ""
    @State private var invalid = false

    private var canSave: Bool { !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        ZStack {
            Theme.scrim
                .contentShape(Rectangle())
                .onTapGesture(perform: close)
            ModalCard(title: target == .add ? "Add shortcut" : "Edit shortcut") {
                FieldLabel("Name") {
                    SettingsField(placeholder: "Name (optional)", text: $name, autofocus: target != .add, onSubmit: save)
                }
                FieldLabel("URL") {
                    SettingsField(placeholder: "example.com", text: $address, mono: true, autofocus: target == .add, onSubmit: save)
                }
                if invalid {
                    Text("Enter a web address like example.com or https://example.com.")
                        .font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.danger)
                }
                HStack(spacing: 8) {
                    if case .edit(let id) = target {
                        Button("Remove") { settings.removeShortcut(id: id); close() }
                            .buttonStyle(SettingsButtonStyle(kind: .danger))
                    }
                    Spacer()
                    Button("Cancel", action: close).buttonStyle(SettingsButtonStyle())
                    Button(target == .add ? "Add" : "Save", action: save)
                        .buttonStyle(SettingsButtonStyle(kind: .primary))
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSave)
                }
            }
        }
        .background {
            Button("", action: close)
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
        .onChange(of: address) { invalid = false }
        .onAppear {
            if case .edit(let id) = target, let s = settings.startShortcuts.first(where: { $0.id == id }) {
                name = s.title
                address = s.url.absoluteString
            }
        }
    }

    private func save() {
        guard canSave else { return }
        let ok: Bool
        switch target {
        case .add: ok = settings.addShortcut(title: name, address: address)
        case .edit(let id): ok = settings.updateShortcut(id: id, title: name, address: address)
        }
        if ok { close() } else { invalid = true }
    }
}

#if DEBUG
extension Notification.Name {
    /// Automation `shortcuteditor`: opens the New Tab page's add dialog.
    static let debugOpenShortcutEditor = Notification.Name("GroypSurferDebugOpenShortcutEditor")
}
#endif
