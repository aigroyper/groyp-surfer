import SwiftUI

/// Searchable visit list for the current profile. Private windows have no history.
struct HistoryOverlay: View {
    @ObservedObject var store: TabStore
    @ObservedObject var history: HistoryStore
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        let entries = history.browse(matching: query)
        ZStack {
            Theme.scrim
                .onTapGesture { store.hideHistory() }
            VStack(spacing: 0) {
                HStack {
                    Text("History")
                        .font(.display(13))
                        .textCase(.uppercase)
                        .tracking(1.2)
                        .foregroundStyle(Theme.text)
                    Spacer()
                    Text(store.profile.label)
                        .font(.ui(TypeScale.caption, .semibold))
                        .textCase(.uppercase)
                        .tracking(1)
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 8)
                TextField("Search history", text: $query)
                    .textFieldStyle(.plain)
                    .font(.ui(14))
                    .foregroundStyle(Theme.text)
                    .focused($focused)
                    .onExitCommand { store.hideHistory() }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                Rectangle().fill(Theme.stroke).frame(height: 1)
                ScrollView {
                    if entries.isEmpty {
                        Text(query.isEmpty ? "No history yet." : "No matching pages.")
                            .font(.ui(13))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(sections(entries), id: \.title) { section in
                                Text(section.title)
                                    .font(.ui(TypeScale.caption, .semibold))
                                    .textCase(.uppercase)
                                    .tracking(1.1)
                                    .foregroundStyle(Theme.textTertiary)
                                    .padding(.horizontal, 16)
                                    .padding(.top, 14)
                                    .padding(.bottom, 4)
                                ForEach(section.entries) { entry in
                                    HistoryRow(entry: entry) {
                                        store.hideHistory()
                                        store.navigateSelected(to: entry.url)
                                    } onDelete: {
                                        history.remove(url: entry.url)
                                    }
                                }
                            }
                        }
                        .padding(.bottom, 8)
                    }
                }
                Rectangle().fill(Theme.stroke).frame(height: 1)
                HStack(spacing: 8) {
                    clearButton("Last hour", .lastHour)
                    clearButton("Today", .today)
                    clearButton("Everything", .everything)
                    Spacer()
                }
                .padding(12)
            }
            .frame(maxWidth: 640, maxHeight: 520)
            .background(Theme.surface)
            .overlay(Rectangle().strokeBorder(Theme.strokeStrong))
            .padding(16)
        }
        .onAppear { focused = true }
    }

    private func clearButton(_ title: String, _ range: HistoryRank.ClearRange) -> some View {
        Button(title) {
            let message: String
            switch range {
            case .lastHour: message = "Removes pages visited in the last hour."
            case .today: message = "Removes pages visited today."
            case .everything: message = "Removes every page in this profile’s history."
            }
            store.prompter.confirm(
                title: "Clear \(title.lowercased())?",
                message: message + " Saved passwords stay.",
                confirmTitle: "Clear", cancelTitle: "Cancel", style: .warning
            ) { ok in
                if ok { history.clear(range) }
            }
        }
        .buttonStyle(.plain)
        .font(.ui(12))
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Rectangle().fill(Theme.surfaceRaised))
        .disabled(history.entries.isEmpty)
    }

    private func sections(_ entries: [HistoryEntry]) -> [(title: String, entries: [HistoryEntry])] {
        var result: [(String, [HistoryEntry])] = []
        let calendar = Calendar.current
        for entry in entries {
            let title = label(entry.lastVisit, calendar: calendar)
            if result.last?.0 == title {
                result[result.count - 1].1.append(entry)
            } else {
                result.append((title, [entry]))
            }
        }
        return result
    }

    private func label(_ date: Date, calendar: Calendar) -> String {
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry
    let onOpen: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title.isEmpty ? (entry.url.host() ?? entry.url.absoluteString) : entry.title)
                        .font(.ui(13, .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(entry.url.absoluteString)
                        .font(.dataMono(11))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            Text(entry.lastVisit.formatted(date: .omitted, time: .shortened))
                .font(.dataMono(11))
                .foregroundStyle(Theme.textTertiary)
            Button(action: onDelete) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("Remove")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(hovering ? Theme.surfaceHover : Color.clear)
        .onHover { hovering = $0 }
    }
}
