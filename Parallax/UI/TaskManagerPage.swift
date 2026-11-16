import SwiftUI

/// parallax://task-manager — every tab in every window with its memory and state, like Chrome's
/// Task Manager. A background tab can be put to sleep or closed from here.
struct TaskManagerPage: View {
    @ObservedObject var store: TabStore
    @State private var query = ""

    var body: some View {
        BrowserPageFrame(title: "Task Manager", searchPrompt: "Search tabs", query: $query) {
            Button("Sleep Background Tabs") {
                for window in windows { window.sleepIdleTabs(force: true) }
            }
            .buttonStyle(SettingsButtonStyle())
            .fixedSize()
        } content: {
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                let rows = self.rows
                VStack(alignment: .leading, spacing: 22) {
                    BrowserPageSection(title: "Parallax") {
                        TaskRowLayout(icon: AnyView(Image(systemName: "macwindow").foregroundStyle(Theme.textSecondary)),
                                      title: "Browser", detail: "Windows, tabs and the assistant column",
                                      memory: TabMemory.appFootprint, status: "", actions: AnyView(EmptyView()))
                    }
                    if rows.isEmpty {
                        BrowserPageEmpty(symbol: "gauge.with.dots.needle.67percent", text: "No tabs match “\(query)”.")
                    } else {
                        BrowserPageSection(title: "Tabs · \(rows.count)") {
                            ForEach(Array(rows.enumerated()), id: \.element.tab.id) { index, row in
                                if index > 0 { RowDivider() }
                                TaskRow(row: row)
                            }
                        }
                    }
                    Text("Tabs on the same site can share one process, so they show the same number. A sleeping tab uses no page memory until you open it.")
                        .font(.ui(TypeScale.footnote))
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var windows: [TabStore] { store.app?.stores ?? [store] }

    fileprivate struct Row {
        let window: TabStore
        let tab: BrowserTab
    }

    private var rows: [Row] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return windows.flatMap { window in window.tabs.map { Row(window: window, tab: $0) } }
            .filter { row in
                needle.isEmpty || row.tab.displayTitle.lowercased().contains(needle)
                    || (row.tab.displayURL?.absoluteString.lowercased().contains(needle) ?? false)
            }
    }

    private struct TaskRow: View {
        let row: Row

        var body: some View {
            let tab = row.tab, window = row.window
            let selected = tab.id == window.selectedID
            TaskRowLayout(
                icon: AnyView(TabIcon(tab: tab)),
                title: tab.displayTitle,
                detail: tab.displayURL.map(HostDisplay.string(for:)) ?? (tab.internalPage?.url.absoluteString ?? "New Tab"),
                memory: TabMemory.footprint(of: tab),
                status: status(tab, selected: selected, window: window),
                actions: AnyView(HStack(spacing: 4) {
                    ChromeButton(symbol: "arrow.up.forward.square", help: "Show this tab", size: 26) {
                        window.select(tab)
                        window.window?.makeKeyAndOrderFront(nil)
                    }
                    ChromeButton(symbol: "moon.zzz", help: "Sleep this tab", isEnabled: !selected && tab.canSleep, size: 26) {
                        if tab.sleep() { window.rememberInteractions() }
                    }
                    ChromeButton(symbol: "xmark", help: "Close this tab", size: 26) { window.closeTab(tab) }
                })
            )
        }

        private func status(_ tab: BrowserTab, selected: Bool, window: TabStore) -> String {
            if tab.isAsleep || tab.pendingURL != nil { return "Sleeping" }
            if tab.isAudible && !tab.isAudioMuted { return "Playing" }
            if tab.isLoading { return "Loading" }
            if selected { return window.window?.isKeyWindow == true ? "Active" : "Visible" }
            return "Background"
        }
    }
}

private struct TaskRowLayout: View {
    let icon: AnyView
    let title: String
    let detail: String
    let memory: UInt64?
    let status: String
    let actions: AnyView

    var body: some View {
        HStack(spacing: 12) {
            icon.frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.ui(TypeScale.callout, .medium)).foregroundStyle(Theme.text).lineLimit(1)
                Text(detail).font(.dataMono(TypeScale.caption)).foregroundStyle(Theme.textTertiary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Text(status)
                .font(.ui(TypeScale.footnote))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 84, alignment: .leading)
            Text(memory.map(TabMemory.format) ?? "—")
                .font(.dataMono(TypeScale.footnote))
                .foregroundStyle((memory ?? 0) > TabMemory.warningBytes ? Theme.warning : Theme.textSecondary)
                .frame(width: 84, alignment: .trailing)
            actions
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
