import SwiftUI

/// The Site Map column's own settings, app-wide like the Grok column's.
@MainActor
final class SiteMapPrefs: ObservableObject {
    static let shared = SiteMapPrefs(defaults: .standard)

    private let defaults: UserDefaults
    private enum Key {
        static let columnWidth = "siteMap.columnWidth"
    }

    /// Width of the column's card, set by dragging its left edge.
    @Published var columnWidth: Double { didSet { defaults.set(columnWidth, forKey: Key.columnWidth) } }
    static let columnWidths: ClosedRange<Double> = 280...720
    /// The Chromium build's side panel width.
    static let defaultColumnWidth: Double = 380

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let width = defaults.object(forKey: Key.columnWidth) as? Double ?? Self.defaultColumnWidth
        columnWidth = min(max(width, Self.columnWidths.lowerBound), Self.columnWidths.upperBound)
    }
}

/// The Site Map column: a card docked at the window's right edge, left of the Grok and assistant
/// columns when they are open, laid out like them (same gaps, theme corners, a draggable left edge).
/// When the window is too narrow to keep the page `BrowserWindowView.minimumPageWidth` wide, it
/// floats over the page instead.
struct SiteMapColumn: View {
    @Environment(\.theme) private var theme
    let store: TabStore
    @ObservedObject var prefs: SiteMapPrefs
    let open: Bool
    /// The width the column has to live in; a narrow window shrinks the card to fit.
    var available: CGFloat = .infinity

    static let inset: CGFloat = Theme.frameInset
    private static let grabOverlap: CGFloat = 6

    /// The card plus its gaps, for docking.
    static func outerWidth(_ prefs: SiteMapPrefs) -> CGFloat { CGFloat(prefs.columnWidth) + inset * 2 }

    private var cardWidth: CGFloat { max(0, min(CGFloat(prefs.columnWidth), available - Self.inset * 2)) }
    private var outerWidth: CGFloat { cardWidth + Self.inset * 2 }

    @State private var edgeHovered = false
    @State private var edgeDragging = false

    var body: some View {
        card
            .padding(Self.inset)
            .frame(width: outerWidth, alignment: .top)
            .fixedSize(horizontal: true, vertical: false)
            .frame(width: open ? outerWidth : 0, alignment: .trailing)
            .clipped()
            .overlay(alignment: .leading) { if open { resizeHandle } }
            .allowsHitTesting(open)
            .animation(.easeOut(duration: 0.18), value: open)
    }

    private var card: some View {
        // The page has its own header (site, Scan, Copy, Close), as in the Chromium build.
        Group {
            if open, let controller = SiteMapController.existing(for: store) {
                SiteMapWebHost(controller: controller)
            } else {
                theme.chrome
            }
        }
        .frame(width: cardWidth)
        .background(theme.chrome)
        .clipShape(theme.panelShape)
        .overlay(theme.panelShape.strokeBorder(edgeDragging ? theme.strokeStrong : theme.stroke)
            .allowsHitTesting(false))
    }

    /// The gap left of the card: drag to resize (saved), double-click for the default width.
    private var resizeHandle: some View {
        DividerHandle(
            onHover: { edgeHovered = $0 },
            onDrag: { delta in
                edgeDragging = true
                let range = SiteMapPrefs.columnWidths
                prefs.columnWidth = min(max(prefs.columnWidth - Double(delta), range.lowerBound), range.upperBound)
            },
            onEnd: { edgeDragging = false },
            onDoubleClick: { prefs.columnWidth = SiteMapPrefs.defaultColumnWidth }
        )
        .frame(width: Self.inset + Self.grabOverlap)
        .padding(.vertical, Self.inset)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(edgeDragging ? theme.accentInk : theme.textSecondary.opacity(0.55))
                .frame(width: 4, height: 36)
                .offset(x: (Self.inset - 4) / 2)
                .opacity(edgeHovered || edgeDragging ? 1 : 0)
                .animation(.easeOut(duration: 0.12), value: edgeHovered || edgeDragging)
                .allowsHitTesting(false)
        }
        .accessibilityElement()
        .accessibilityLabel("Site Map column edge")
        .accessibilityHint("Drag to resize the Site Map column. Double-click for the default width.")
    }
}
