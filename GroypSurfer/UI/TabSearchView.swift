import SwiftUI
import AppKit

struct HistorySuggestions: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @State private var hovered: HistoryEntry.ID?

    var body: some View {
        let matches = store.historySuggestions()
        VStack(spacing: 0) {
            ForEach(Array(matches.enumerated()), id: \.element.id) { index, entry in
                let openTab = store.openTab(showing: entry.url) != nil
                HStack(spacing: 10) {
                    Icon(openTab ? .copy : (store.isBookmarked(entry.url) ? .starFill : .clock), size: 13)
                        .foregroundStyle(theme.textTertiary)
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.title.isEmpty ? entry.url.host() ?? entry.url.absoluteString : entry.title)
                            .font(theme.ui(TypeScale.footnote, .medium))
                            .foregroundStyle(theme.text)
                            .lineLimit(1)
                        Text(entry.url.absoluteString)
                            .font(theme.dataMono(11))
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if openTab {
                        Text("Switch to Tab")
                            .spaceLabel(9.5, tracking: 1.2)
                            .foregroundStyle(theme.text)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .overlay(theme.controlShape.strokeBorder(theme.strokeStrong))
                    }
                }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(index == store.suggestionIndex || hovered == entry.id
                                ? theme.surfaceRaised : Color.clear)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { hovered = entry.id } else if hovered == entry.id { hovered = nil }
                    }
                    // A SwiftUI Button fires on mouse-up, but the press already pulls focus out of the
                    // address field, which closes this list first. The row takes the press itself.
                    .overlay(SuggestionPressCatcher { modifiers in
                        store.chooseSuggestion(entry, modifiers: modifiers)
                    })
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { store.chooseSuggestion(entry) }
            }
        }
        .background(theme.surface)
        .clipShape(theme.panelShape)
        .overlay(theme.panelShape.strokeBorder(theme.strokeStrong, lineWidth: 1))
        .themeShadow(Theme.shadowSmall)
    }
}

/// Clear AppKit view over a suggestion row. It never becomes first responder, so the address
/// field keeps focus (and the list stays up) while the row acts on the press.
private struct SuggestionPressCatcher: NSViewRepresentable {
    let action: (NSEvent.ModifierFlags) -> Void

    func makeNSView(context: Context) -> PressView { PressView() }
    func updateNSView(_ view: PressView, context: Context) { view.action = action }

    final class PressView: NSView {
        var action: ((NSEvent.ModifierFlags) -> Void)?
        override var acceptsFirstResponder: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            action?(event.modifierFlags.intersection(.deviceIndependentFlagsMask))
        }
    }
}

struct TabSearchOverlay: View {
    @Environment(\.theme) private var theme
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
                    .font(theme.ui(14))
                    .foregroundStyle(theme.text)
                    .focused($focused)
                    .onSubmit { pick(hits) }
                    .onExitCommand { store.isTabSearchVisible = false }
                    .onKeyPress(.downArrow) { index = min(max(0, hits.count - 1), index + 1); return .handled }
                    .onKeyPress(.upArrow) { index = max(0, index - 1); return .handled }
                    .padding(12)
                Rectangle().fill(theme.stroke).frame(height: 1)
                ScrollView {
                    VStack(spacing: 0) {
                        if hits.isEmpty {
                            Text("No matching tabs")
                                .font(theme.ui(TypeScale.footnote))
                                .foregroundStyle(theme.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                        }
                        ForEach(Array(hits.enumerated()), id: \.element.id) { offset, hit in
                            Button {
                                store.selectSearchHit(hit)
                            } label: {
                                HStack(spacing: 8) {
                                    Text(hit.tab.displayTitle)
                                        .font(theme.ui(13, .medium))
                                        .foregroundStyle(theme.text)
                                        .lineLimit(1)
                                    Spacer(minLength: 8)
                                    if hit.tab.isHiddenFromStrip {
                                        // Picking it brings it back to the strip.
                                        Text("Hidden")
                                            .font(theme.ui(TypeScale.caption, .semibold))
                                            .foregroundStyle(theme.textTertiary)
                                    }
                                    if hit.profile != .personal {
                                        Text(hit.profile.label)
                                            .font(theme.ui(TypeScale.caption, .semibold))
                                            .foregroundStyle(theme.textTertiary)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(offset == index ? theme.surfaceRaised : Color.clear)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
            .frame(maxWidth: 460)
            .background(theme.surface)
            .clipShape(theme.panelShape)
            .overlay(theme.panelShape.strokeBorder(theme.strokeStrong, lineWidth: 1))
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
