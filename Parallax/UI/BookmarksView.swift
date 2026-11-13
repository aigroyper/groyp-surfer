import SwiftUI

/// Searchable bookmark list for the current profile. Private windows have no bookmarks.
struct BookmarksOverlay: View {
    @ObservedObject var store: TabStore
    @ObservedObject var bookmarks: BookmarkStore
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        let items = bookmarks.browse(matching: query)
        ZStack {
            Theme.scrim
                .onTapGesture { store.hideBookmarks() }
            VStack(spacing: 0) {
                HStack {
                    Text("Bookmarks")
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
                TextField("Search bookmarks", text: $query)
                    .textFieldStyle(.plain)
                    .font(.ui(14))
                    .foregroundStyle(Theme.text)
                    .focused($focused)
                    .onExitCommand { store.hideBookmarks() }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                Rectangle().fill(Theme.stroke).frame(height: 1)
                ScrollView {
                    if items.isEmpty {
                        Text(query.isEmpty ? "No bookmarks yet. Press ⌘D on a page to add one." : "No matching bookmarks.")
                            .font(.ui(13))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(items) { item in
                                BookmarkRow(bookmark: item) {
                                    store.hideBookmarks()
                                    store.navigateSelected(to: item.url)
                                } onDelete: {
                                    bookmarks.remove(url: item.url)
                                }
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            }
            .frame(maxWidth: 640, maxHeight: 520)
            .background(Theme.surface)
            .overlay(Rectangle().strokeBorder(Theme.strokeStrong))
            .padding(16)
        }
        .onAppear { focused = true }
    }
}

private struct BookmarkRow: View {
    let bookmark: Bookmark
    let onOpen: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(bookmark.title.isEmpty ? (bookmark.url.host() ?? bookmark.url.absoluteString) : bookmark.title)
                        .font(.ui(13, .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(bookmark.url.absoluteString)
                        .font(.dataMono(11))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            Button(action: onDelete) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("Remove bookmark")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(hovering ? Theme.surfaceHover : Color.clear)
        .onHover { hovering = $0 }
    }
}
