import SwiftUI

/// parallax://history — every page this profile visited, by day, in a tab of its own.
/// Private windows keep no history and show a note instead.
struct HistoryPage: View {
    @ObservedObject var store: TabStore
    @State private var query = ""

    var body: some View {
        BrowserPageFrame(title: "History", searchPrompt: "Search history", query: $query) {
            if let history = store.history {
                Button("Import from Chrome…") { store.importFromBrowser() }
                    .buttonStyle(SettingsButtonStyle())
                ClearHistoryMenu(store: store, history: history)
            }
        } content: {
            if let history = store.history {
                HistoryList(store: store, history: history, query: query)
            } else {
                BrowserPageEmpty(symbol: .eyeOff, text: "Private windows don’t keep history.")
            }
        }
    }
}

private struct HistoryList: View {
    @ObservedObject var store: TabStore
    @ObservedObject var history: HistoryStore
    let query: String

    var body: some View {
        let entries = history.browse(matching: query)
        if entries.isEmpty {
            BrowserPageEmpty(symbol: .history,
                             text: query.isEmpty ? "Pages you visit will appear here." : "No pages match “\(query)”.")
        } else {
            // A search is ranked by match, so it is one list. Browsing is newest first, by day.
            let groups = query.trimmingCharacters(in: .whitespaces).isEmpty
                ? DayLabel.group(entries, date: \.lastVisit)
                : [(title: "Search results", items: entries)]
            ForEach(groups, id: \.title) { group in
                BrowserPageSection(title: group.title) {
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { RowDivider() }
                        HistoryPageRow(entry: entry, showsDate: !query.isEmpty) {
                            openFromBrowserPage(entry.url, store: store)
                        } onDelete: {
                            history.remove(url: entry.url)
                        }
                    }
                }
            }
        }
    }
}

private struct ClearHistoryMenu: View {
    @ObservedObject var store: TabStore
    @ObservedObject var history: HistoryStore

    var body: some View {
        Menu {
            Button("Last Hour") { confirm("the last hour", .lastHour, "Removes pages visited in the last hour.") }
            Button("Today") { confirm("today", .today, "Removes pages visited today.") }
            Button("Everything") { confirm("everything", .everything, "Removes every page in this profile’s history.") }
        } label: {
            Text("Clear History")
        }
        .menuStyle(.button)
        .buttonStyle(SettingsButtonStyle())
        .fixedSize()
        .disabled(history.entries.isEmpty)
    }

    private func confirm(_ label: String, _ range: HistoryRank.ClearRange, _ message: String) {
        store.prompter.confirm(
            title: "Clear history from \(label)?",
            message: message + " Cookies and saved passwords stay.",
            confirmTitle: "Clear", cancelTitle: "Cancel", style: .warning
        ) { ok in
            if ok { history.clear(range) }
        }
    }
}

private struct HistoryPageRow: View {
    @Environment(\.theme) private var theme
    let entry: HistoryEntry
    let showsDate: Bool
    let onOpen: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 14) {
            Button(action: onOpen) {
                HStack(spacing: 14) {
                    Text(timeText)
                        .font(theme.dataMono(TypeScale.footnote))
                        .foregroundStyle(theme.textTertiary)
                        .frame(width: showsDate ? 120 : 64, alignment: .leading)
                    Icon(.globe, size: 14.5)
                        .foregroundStyle(theme.textTertiary)
                    Text(entry.title.isEmpty ? (entry.url.host() ?? entry.url.absoluteString) : entry.title)
                        .font(theme.ui(TypeScale.body, .medium))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Text(HostDisplay.string(for: entry.url))
                        .font(theme.dataMono(TypeScale.caption))
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 9)
                .padding(.leading, 16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(entry.url.absoluteString)
            ChromeButton(symbol: .x, help: "Remove from history", size: 24, action: onDelete)
                .opacity(hovering ? 1 : 0)
                .padding(.trailing, 10)
                .accessibilityLabel("Remove \(entry.title) from history")
        }
        .background(theme.controlShape.fill(hovering ? theme.surfaceHover : .clear))
        .overlay(alignment: .leading) {
            if hovering { Rectangle().fill(theme.glow).frame(width: 2) }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Open") { onOpen() }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.url.absoluteString, forType: .string)
            }
            Divider()
            Button("Remove from History", action: onDelete)
        }
    }

    private var timeText: String {
        showsDate
            ? entry.lastVisit.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            : entry.lastVisit.formatted(date: .omitted, time: .shortened)
    }
}
