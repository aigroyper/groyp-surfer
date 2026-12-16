import SwiftUI
import AppKit

/// The local new-tab page: an optional assistant prompt and the user's shortcut tiles
/// (Settings ▸ New Tab). Rendered natively, no web content.
struct StartPageView: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @State private var prompt = ""
    @State private var keyMonitor: Any?
    /// The add/edit dialog, drawn over the page.
    @State private var editing: ShortcutEditTarget?
    @FocusState private var promptFocused: Bool
    @ObservedObject private var siteArt = SiteArtStore.shared
    /// Drag to rearrange: the tile being moved, where it was grabbed, and every tile's frame in the grid.
    @State private var drag: ShortcutDrag?
    /// The grid's size; tile slots are worked out from it, so tiles never write state while laid out.
    @State private var gridSize: CGSize = .zero
    /// A drag ends with a mouse-up over the tile; that release must not also open the site.
    @State private var suppressOpenUntil = Date.distantPast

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
                            shortcutsGrid
                                .padding(.top, 56)
                            Spacer(minLength: 0)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity, minHeight: geo.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
            if let editing {
                ShortcutEditor(settings: settings, target: editing) { self.editing = nil }
                    .id(editing.id)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: editing)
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

    /// Logo and wordmark on the left, the local date and time on the right.
    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            HStack(alignment: .center, spacing: 12) {
                Image("GroypSurferLogo")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 26, height: 26)
                    .accessibilityHidden(true)
                Text("GROYP SURFER")
                    .font(theme.wordmark(19))
                    .tracking(7)
                    .foregroundStyle(theme.text)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Groyp Surfer")
            Spacer(minLength: 12)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(Self.clock(context.date))
                    .font(theme.dataMono(10.5))
                    .tracking(1.2)
                    .foregroundStyle(theme.textTertiary)
                    .monospacedDigit()
            }
        }
        .frame(height: 28)
    }

    /// The Mac's own time zone and locale (12/24-hour follows the system), e.g. "16 NOV 2026 · 10:36:12 AM CST".
    static func clock(_ date: Date, timeZone: TimeZone = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
        let day = date.formatted(Date.FormatStyle(timeZone: timeZone).locale(locale).day(.twoDigits).month(.abbreviated).year())
        let time = date.formatted(Date.FormatStyle(timeZone: timeZone).locale(locale).hour().minute(.twoDigits).second(.twoDigits))
        let zone = timeZone.abbreviation(for: date) ?? timeZone.identifier
        return "\(day)  ·  \(time) \(zone)".uppercased()
    }

    private var hero: some View {
        VStack(spacing: 0) {
            Text("Where to next?")
                .font(theme.display(40))
                .labelCase(tracking: 6)
                .foregroundStyle(theme.text)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .padding(.horizontal, 32)
            if settings.showAssistantPrompt {
                promptField
                    .frame(maxWidth: 680)
                    .padding(.horizontal, 32)
                    .padding(.top, 34)
                Text("Answers in the assistant column  ·  ⌘L for the address bar")
                    .spaceLabel(9.5, tracking: 1.4, weight: .medium)
                    .foregroundStyle(theme.textTertiary)
                    .padding(.top, 14)
            } else {
                Text("Press ⌘L to search or enter an address")
                    .spaceLabel(10, tracking: 1.6, weight: .medium)
                    .foregroundStyle(theme.textTertiary)
                    .padding(.top, 28)
            }
        }
    }

    /// Model-neutral: the column may be backed by any assistant.
    private let promptPlaceholder = "Ask anything…"

    private var canSend: Bool { !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var promptField: some View {
        HStack(spacing: 14) {
            TextField(promptPlaceholder, text: $prompt)
                .textFieldStyle(.plain)
                .font(theme.ui(16))
                .foregroundStyle(theme.text)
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
        .background(theme.cardShape.fill(theme.window.opacity(0.65)))
        .background(.ultraThinMaterial.opacity(0.4), in: theme.cardShape)
        .overlay(
            theme.cardShape
                .strokeBorder(promptFocused ? theme.text.opacity(0.85) : theme.strokeStrong, lineWidth: 1)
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
                    .foregroundStyle(theme.textSecondary)
                Rectangle().fill(theme.stroke).frame(height: 1)
                Text(String(format: "%02d", settings.startShortcuts.count))
                    .font(theme.dataMono(10))
                    .foregroundStyle(theme.textTertiary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 12), count: 3),
                      spacing: 12) {
                ForEach(Array(settings.startShortcuts.enumerated()), id: \.element.id) { index, s in
                    ShortcutTile(shortcut: s, keyLabel: index < 9 ? "\(index + 1)" : nil,
                                 art: settings.showSiteArt ? siteArt.art(for: s.url) : nil) {
                        guard drag == nil, Date() >= suppressOpenUntil else { return }
                        // ⌘-click opens a background tab, ⇧⌘-click a foreground one, as on bookmarks and links.
                        openFromBrowserPage(s.url, store: store)
                    }
                    // Site art is fetched outside any window's proxy: Tor windows show only what is cached.
                    .task(id: s.url) { if settings.showSiteArt && !store.isTor { siteArt.request(s.url) } }
                    // While held, the tile's slot stays in the grid (so the others make room) but is
                    // drawn by the floating copy below instead, which never animates away from the pointer.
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
                }
                if !settings.shortcutsFull {
                    AddShortcutTile { editing = .add }
                }
            }
            .overlay(alignment: .topLeading) { heldTile }
            .coordinateSpace(.named(Self.gridSpace))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                if size.width.isFinite, size.height.isFinite { gridSize = size }
            }
            .animation(.easeOut(duration: 0.22), value: settings.startShortcuts.map(\.id))
        }
        .frame(maxWidth: 776)
        .padding(.horizontal, 32)
    }

    private static let gridSpace = "shortcutGrid"

    private static let columns = 3
    private static let gap: CGFloat = 12

    /// Slot `index` in the grid, from the grid's size (every tile is the same size).
    private func slotFrame(_ index: Int) -> CGRect? {
        let count = settings.startShortcuts.count + (settings.shortcutsFull ? 0 : 1)
        let rows = max(1, (count + Self.columns - 1) / Self.columns)
        let w = (gridSize.width - Self.gap * CGFloat(Self.columns - 1)) / CGFloat(Self.columns)
        let h = (gridSize.height - Self.gap * CGFloat(rows - 1)) / CGFloat(rows)
        guard w > 0, h > 0, w.isFinite, h.isFinite else { return nil }
        return CGRect(x: CGFloat(index % Self.columns) * (w + Self.gap),
                      y: CGFloat(index / Self.columns) * (h + Self.gap), width: w, height: h)
    }

    /// The shortcut slot under a point, if any.
    private func slotIndex(at p: CGPoint) -> Int? {
        settings.startShortcuts.indices.first { slotFrame($0)?.contains(p) == true }
    }

    /// The card being dragged, pinned to the pointer and outside the grid's reorder animation.
    @ViewBuilder private var heldTile: some View {
        if let drag, let index = settings.startShortcuts.firstIndex(where: { $0.id == drag.id }),
           let slot = slotFrame(index) {
            let s = settings.startShortcuts[index]
            let x = drag.location.x - drag.grab.width, y = drag.location.y - drag.grab.height
            if x.isFinite, y.isFinite {
                ShortcutTile(shortcut: s, keyLabel: index < 9 ? "\(index + 1)" : nil,
                             art: settings.showSiteArt ? siteArt.art(for: s.url) : nil) {}
                    .frame(width: slot.width, height: slot.height)
                    .scaleEffect(1.03)
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
                    .offset(x: x, y: y)
                    .allowsHitTesting(false)
                    .transaction { $0.animation = nil }
            }
        }
    }

    private func dragChanged(_ id: String, _ value: DragGesture.Value) {
        guard value.location.x.isFinite, value.location.y.isFinite,
              value.startLocation.x.isFinite, value.startLocation.y.isFinite else { return }
        if drag == nil {
            guard let index = settings.startShortcuts.firstIndex(where: { $0.id == id }),
                  let frame = slotFrame(index) else { return }
            drag = ShortcutDrag(id: id, grab: CGSize(width: value.startLocation.x - frame.minX,
                                                     height: value.startLocation.y - frame.minY),
                                location: value.location)
        }
        drag?.location = value.location
        // The tile under the pointer gives up its slot; the ones between shift by one.
        if let target = slotIndex(at: value.location),
           let from = settings.startShortcuts.firstIndex(where: { $0.id == id }), target != from {
            settings.moveShortcut(id: id, onto: settings.startShortcuts[target].id)
        }
    }

    private func dragEnded() {
        suppressOpenUntil = Date().addingTimeInterval(0.35)
        withAnimation(.easeOut(duration: 0.2)) { drag = nil }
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
        store.sendToAssistant(text)
    }
}

/// Icon and tint for a shortcut: hand-drawn for the built-in sites, a monogram otherwise.
private struct ShortcutGlyph: View {
    @Environment(\.theme) private var theme
    let shortcut: StartShortcut

    var tint: Color {
        if shortcut.usesAFMark { return theme.text }
        switch shortcut.id {
        case "x": return theme.text
        case "youtube": return Color(hex: 0xFF2D3D)
        case "spotify": return Color(hex: 0x1DB954)
        case "grok": return theme.text
        case "amazon": return Color(hex: 0xFF9F1A)
        default: return theme.textSecondary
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
            default: Text(String(shortcut.title.first ?? "?").uppercased()).font(theme.display(22))
            }
        }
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

private struct ShortcutTile: View {
    @Environment(\.theme) private var theme
    let shortcut: StartShortcut
    var keyLabel: String?
    /// The site's own image, icon and color, when found. Without it the card keeps the plain look.
    var art: SiteArt?
    let action: () -> Void
    @State private var hovering = false

    private var tint: Color { ShortcutGlyph(shortcut: shortcut).tint }
    private var branded: Bool { art.map { !$0.isEmpty } ?? false }

    // On site art the ink is always white over a dark scrim, whatever the theme.
    private var ink: Color { branded ? .white : theme.text }
    private var inkMuted: Color { branded ? .white.opacity(0.72) : theme.textTertiary }
    private var barTint: Color { branded ? .white : tint }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 8) {
                    Text(keyLabel.map { "0\($0)" } ?? "—")
                        .font(theme.dataMono(10.5, .medium))
                        .tracking(1)
                        .foregroundStyle(branded ? (hovering ? ink : inkMuted) : (hovering ? theme.text : theme.textTertiary))
                    Spacer(minLength: 0)
                    mark
                }
                Spacer(minLength: 22)
                HStack(alignment: .bottom, spacing: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(shortcut.title)
                            .font(theme.display(14))
                            .labelCase(tracking: 2.2)
                            .foregroundStyle(ink)
                            .lineLimit(1)
                        Text(shortcut.subtitle)
                            .font(theme.dataMono(11))
                            .foregroundStyle(inkMuted)
                            .lineLimit(1)
                    }
                    .shadow(color: branded ? .black.opacity(0.5) : .clear, radius: 3, y: 1)
                    Spacer(minLength: 0)
                    Icon(.arrowUpRight, size: 13)
                        .foregroundStyle(ink)
                        .opacity(hovering ? 1 : 0)
                        .offset(x: hovering ? 0 : -6, y: hovering ? 0 : 6)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: 128, alignment: .leading)
            .background { backdrop }
            .overlay(alignment: .bottom) {
                // Accent bar wipes in from the left on hover.
                Rectangle().fill(barTint)
                    .frame(height: 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .scaleEffect(x: hovering ? 1 : 0, anchor: .leading)
            }
            .clipShape(theme.cardShape)
            .overlay(theme.cardShape.strokeBorder(hovering ? theme.text.opacity(0.7) : theme.stroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(keyLabel.map { "Open \(shortcut.subtitle) · \($0)" } ?? "Open \(shortcut.subtitle)")
        .accessibilityLabel(keyLabel.map { "\(shortcut.title), shortcut \($0)" } ?? shortcut.title)
        .animation(.easeOut(duration: 0.28), value: hovering)
        .animation(.easeOut(duration: 0.35), value: art)
    }

    /// Top-right mark: the site's icon on a share image or brand color, else the drawn glyph.
    @ViewBuilder private var mark: some View {
        if branded, art?.hero != nil {
            // The share image already carries the brand.
            EmptyView()
        } else if branded, let icon = art?.icon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 30, height: 30)
                .clipShape(theme.controlShape)
                .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
        } else {
            ShortcutGlyph(shortcut: shortcut)
                .scaleEffect(0.78)
                .foregroundStyle(branded ? ink : (hovering ? tint : theme.textSecondary))
                .frame(width: 30, height: 30)
        }
    }

    @ViewBuilder private var backdrop: some View {
        if let art, !art.isEmpty {
            ZStack {
                Rectangle().fill(art.brand.map { Color(nsColor: $0.ns) } ?? .black)
                if let hero = art.hero {
                    GeometryReader { geo in
                        // Share images often center a logo: draw a little taller and pin to the top,
                        // so the logo sits clear of the name at the bottom.
                        Image(nsImage: hero)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fill)
                            .frame(width: geo.size.width, height: geo.size.height + 44)
                            .clipped()
                            .scaleEffect(hovering ? 1.04 : 1)
                            .position(x: geo.size.width / 2, y: geo.size.height / 2 - 22)
                    }
                    .clipped()
                } else if let icon = art.icon {
                    // No share image: a large, soft copy of the icon over the brand color.
                    Image(nsImage: icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 150, height: 150)
                        .blur(radius: 1.5)
                        .opacity(0.22)
                        .rotationEffect(.degrees(-8))
                        .offset(x: 70, y: 18)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .clipped()
                }
                // Scrim: light at the top for the key number and icon, dark at the bottom for the name.
                LinearGradient(stops: [
                    .init(color: .black.opacity(art.hero == nil ? 0.08 : 0.22), location: 0),
                    .init(color: .black.opacity(art.hero == nil ? 0.12 : 0.18), location: 0.38),
                    .init(color: .black.opacity(art.hero == nil ? 0.45 : 0.78), location: 0.72),
                    .init(color: .black.opacity(art.hero == nil ? 0.6 : 0.9), location: 1),
                ], startPoint: .top, endPoint: .bottom)
                Rectangle().fill(.black.opacity(hovering ? 0 : 0.06))
            }
        } else {
            ZStack {
                theme.cardShape.fill(theme.window.opacity(hovering ? 0.85 : 0.7))
                LinearGradient(colors: [theme.text.opacity(hovering ? 0.06 : 0.02), .clear],
                               startPoint: .top, endPoint: .bottom)
            }
        }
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

/// The last tile in the grid: a dashed outline and a plus. Opens the add dialog.
private struct AddShortcutTile: View {
    @Environment(\.theme) private var theme
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 8) {
                    Text("NEW")
                        .font(theme.dataMono(10.5, .medium))
                        .tracking(1)
                        .foregroundStyle(hovering ? theme.text : theme.textTertiary)
                    Spacer(minLength: 0)
                    Icon(.plus, size: 20)
                        .foregroundStyle(hovering ? theme.accentInk : theme.textSecondary)
                        .frame(width: 30, height: 30)
                }
                Spacer(minLength: 22)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Add shortcut")
                        .font(theme.display(14))
                        .labelCase(tracking: 2.2)
                        .foregroundStyle(hovering ? theme.text : theme.textSecondary)
                        .lineLimit(1)
                    Text("Name and address")
                        .font(theme.dataMono(11))
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: 128, alignment: .leading)
            .background(theme.cardShape.fill(theme.window.opacity(hovering ? 0.6 : 0.35)))
            .overlay(
                theme.cardShape.strokeBorder(hovering ? theme.text.opacity(0.7) : theme.stroke,
                                             style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Add a shortcut to the New Tab page")
        .accessibilityLabel("Add shortcut")
        .animation(.easeOut(duration: 0.2), value: hovering)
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
