import SwiftUI
import AppKit

/// "Recent" on the new tab: the last few pages from history, each a row that opens it.
/// Drawn only when there is history to show (private and Tor windows keep none).
struct NewTabRecents: View {
    @Environment(\.theme) private var theme
    let store: TabStore
    @ObservedObject var history: HistoryStore
    @State private var historyHover = false

    var body: some View {
        let rows = StartRecents.pick(history.entries)
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Recent")
                        .font(theme.ui(13, .medium))
                        .foregroundStyle(theme.textTertiary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { store.showHistory() } label: {
                        HStack(spacing: 3) {
                            Text("History")
                            Icon(.chevronRight, size: 11)
                                .offset(x: historyHover ? 2 : 0)
                        }
                        .font(theme.ui(13))
                        .foregroundStyle(historyHover ? theme.text : theme.textTertiary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { historyHover = $0 }
                    .animation(.spring(response: 0.3, dampingFraction: 0.85), value: historyHover)
                    .help("Show all history (⌘Y)")
                }
                .padding(.horizontal, 10)
                // Re-read the relative times each minute.
                TimelineView(.everyMinute) { context in
                    VStack(spacing: 0) {
                        ForEach(rows) { entry in
                            RecentRow(entry: entry, now: context.date) { openFromBrowserPage(entry.url, store: store) }
                                .contextMenu {
                                    Button("Open in New Tab") {
                                        store.newTab(url: entry.url, after: store.selectedTab, focusAddressBar: false)
                                    }
                                    Divider()
                                    Button("Remove from History") { history.remove(url: entry.url) }
                                }
                        }
                    }
                }
            }
            .transition(.opacity)
        }
    }
}

private struct RecentRow: View {
    @Environment(\.theme) private var theme
    let entry: HistoryEntry
    let now: Date
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                RecentFavicon(url: entry.url)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(StartRecents.title(entry))
                        .font(theme.ui(14))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    Text(StartRecents.domain(entry.url))
                        .font(theme.ui(13))
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 16)
                Text(StartRecents.ago(entry.lastVisit, now: now))
                    .font(theme.ui(12))
                    .foregroundStyle(theme.textTertiary)
                    .monospacedDigit()
                    .fixedSize()
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background(theme.controlShape.fill(hovering ? theme.text.opacity(0.06) : .clear))
            .contentShape(theme.controlShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(entry.url.absoluteString)
        .accessibilityLabel("\(StartRecents.title(entry)), \(StartRecents.domain(entry.url)), \(StartRecents.ago(entry.lastVisit, now: now))")
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// The page's favicon (as bookmarks get theirs), on a light plate when it is a dark mark that would vanish on black.
private struct RecentFavicon: View {
    @Environment(\.theme) private var theme
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                let plate = IconTone.needsLightPlate(image)
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(width: plate ? 12 : 16, height: plate ? 12 : 16)
                    .frame(width: 16, height: 16)
                    .background(plate ? Color.white.opacity(0.92) : .clear)
                    .clipShape(RoundedRectangle(cornerRadius: min(theme.radius.control, 4), style: .continuous))
            } else {
                Icon(.globe, size: 15).foregroundStyle(theme.textTertiary)
            }
        }
        .frame(width: 16, height: 16)
        .task(id: url) {
            image = nil
            FaviconLoader.shared.icon(for: url) { image = $0 }
        }
    }
}
