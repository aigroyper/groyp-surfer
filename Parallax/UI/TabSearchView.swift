import SwiftUI

struct HistorySuggestions: View {
    @ObservedObject var store: TabStore

    var body: some View {
        let matches = store.historySuggestions()
        VStack(spacing: 0) {
            ForEach(Array(matches.enumerated()), id: \.element.id) { index, entry in
                Button {
                    store.chooseSuggestion(entry)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: store.isBookmarked(entry.url) ? "star.fill" : "clock")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textTertiary)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.title.isEmpty ? entry.url.host() ?? entry.url.absoluteString : entry.title)
                                .font(.ui(TypeScale.footnote, .medium))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            Text(entry.url.absoluteString)
                                .font(.dataMono(11))
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(index == store.suggestionIndex ? Theme.surfaceRaised : Color.clear)
                }
                .buttonStyle(.plain)
            }
        }
        .background(Theme.surface)
        .overlay(Rectangle().strokeBorder(Theme.strokeStrong, lineWidth: 1))
        .themeShadow(Theme.shadowSmall)
    }
}

struct TabSearchOverlay: View {
    @ObservedObject var store: TabStore
    @FocusState private var focused: Bool
    @State private var index = 0

    var body: some View {
        let hits = store.tabSearchHits()
        ZStack {
            Theme.scrim
                .onTapGesture { store.isTabSearchVisible = false }
            VStack(spacing: 0) {
                TextField("Search tabs", text: $store.tabSearchQuery)
                    .textFieldStyle(.plain)
                    .font(.ui(14))
                    .foregroundStyle(Theme.text)
                    .focused($focused)
                    .onSubmit { pick(hits) }
                    .onExitCommand { store.isTabSearchVisible = false }
                    .onKeyPress(.downArrow) { index = min(max(0, hits.count - 1), index + 1); return .handled }
                    .onKeyPress(.upArrow) { index = max(0, index - 1); return .handled }
                    .padding(12)
                Rectangle().fill(Theme.stroke).frame(height: 1)
                ScrollView {
                    VStack(spacing: 0) {
                        if hits.isEmpty {
                            Text("No matching tabs")
                                .font(.ui(TypeScale.footnote))
                                .foregroundStyle(Theme.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                        }
                        ForEach(Array(hits.enumerated()), id: \.element.id) { offset, hit in
                            Button {
                                store.selectSearchHit(hit)
                            } label: {
                                HStack(spacing: 8) {
                                    Text(hit.tab.displayTitle)
                                        .font(.ui(13, .medium))
                                        .foregroundStyle(Theme.text)
                                        .lineLimit(1)
                                    Spacer(minLength: 8)
                                    if hit.profile != .personal {
                                        Text(hit.profile.label)
                                            .font(.ui(TypeScale.caption, .semibold))
                                            .foregroundStyle(Theme.textTertiary)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(offset == index ? Theme.surfaceRaised : Color.clear)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
            .frame(maxWidth: 460)
            .background(Theme.surface)
            .overlay(Rectangle().strokeBorder(Theme.strokeStrong, lineWidth: 1))
            .themeShadow()
            .padding(.horizontal, 16)
        }
        .onAppear { focused = true }
        .onChange(of: store.tabSearchQuery) { _, _ in index = 0 }
    }

    private func pick(_ hits: [TabSearchHit]) {
        guard hits.indices.contains(index) else { return }
        store.selectSearchHit(hits[index])
    }
}
