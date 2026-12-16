import SwiftUI

/// Chrome's right-click on Back or Forward: the pages that button would reach, nearest first,
/// and Show Full History.
struct HistoryButtonMenu: ViewModifier {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    let forward: Bool

    func body(content: Content) -> some View {
        content.contextMenu {
            let rows = tab.internalPage == nil ? tab.historyMenu(forward: forward) : []
            ForEach(rows) { row in
                Button(Self.label(for: row)) { tab.goHistory(delta: row.delta) }
            }
            if store.history != nil {
                if !rows.isEmpty { Divider() }
                Button("Show Full History") { store.showHistory() }
            }
        }
    }

    static func label(for row: BrowserTab.HistoryMenuEntry) -> String {
        let title = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = title.isEmpty ? (row.url.host() ?? row.url.absoluteString) : title
        return text.count > 60 ? String(text.prefix(60)) + "…" : text
    }
}

extension View {
    func historyMenu(store: TabStore, tab: BrowserTab, forward: Bool) -> some View {
        modifier(HistoryButtonMenu(store: store, tab: tab, forward: forward))
    }
}
