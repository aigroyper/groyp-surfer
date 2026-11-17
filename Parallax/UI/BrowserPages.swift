import SwiftUI
import AppKit

// MARK: - Shared frame for parallax://history and parallax://downloads

/// A full-tab browser page: title, search field and actions on top, a centered column below.
struct BrowserPageFrame<Actions: View, Content: View>: View {
    let title: String
    let searchPrompt: String
    @Binding var query: String
    @ViewBuilder var actions: Actions
    @ViewBuilder var content: Content
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Text(title)
                    .font(.display(28))
                    .labelCase(tracking: 1.2)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 12)
                searchField
                actions
            }
            .frame(maxWidth: 860)
            .padding(.horizontal, 32)
            .padding(.top, 28)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity)
            Rectangle().fill(Theme.stroke).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) { content }
                    .frame(maxWidth: 860, alignment: .leading)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
        }
        .background(Theme.window)
        .onAppear { searchFocused = true }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Icon(.search, size: 14.5)
                .foregroundStyle(Theme.textTertiary)
            TextField(searchPrompt, text: $query)
                .textFieldStyle(.plain)
                .font(.ui(TypeScale.body))
                .foregroundStyle(Theme.text)
                .focused($searchFocused)
                .onExitCommand { query = "" }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Icon(.circleX, size: 14).foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(minWidth: 180, maxWidth: 320)
        .frame(height: 32)
        .background(Theme.controlShape.fill(searchFocused ? Theme.surface : Theme.surface.opacity(0.6)))
        .overlay(Theme.controlShape.strokeBorder(searchFocused ? Theme.text.opacity(0.85) : Theme.stroke))
        .overlay { if searchFocused { CornerTicks().allowsHitTesting(false) } }
    }
}

/// A titled group of rows on a browser page (one day of history, for example).
struct BrowserPageSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.ui(TypeScale.footnote, .semibold))
                .labelCase(tracking: 1.2)
                .foregroundStyle(Theme.textTertiary)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.cardShape.fill(Theme.surface))
                .clipShape(Theme.cardShape)
                .overlay(Theme.cardShape.strokeBorder(Theme.stroke))
        }
    }
}

struct BrowserPageEmpty: View {
    let symbol: Lucide
    let text: String

    var body: some View {
        VStack(spacing: 12) {
            Icon(symbol, size: 33.5)
                .foregroundStyle(Theme.textTertiary)
            Text(text)
                .font(.ui(TypeScale.callout))
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }
}

/// Hover highlight with the Parallax glow edge, for whole-row buttons on browser pages.
struct BrowserPageRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(Theme.controlShape.fill(configuration.isPressed ? Theme.surfaceRaised : (hovering ? Theme.surfaceHover : .clear)))
                .onHover { hovering = $0 }
        }
    }
}

/// Day headings shared by history and downloads.
enum DayLabel {
    static func of(_ date: Date, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) { return "Today · " + date.formatted(.dateTime.weekday(.wide).month(.wide).day()) }
        if calendar.isDateInYesterday(date) { return "Yesterday · " + date.formatted(.dateTime.weekday(.wide).month(.wide).day()) }
        return date.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
    }

    /// Groups items already sorted newest first into consecutive days.
    static func group<T>(_ items: [T], date: (T) -> Date, calendar: Calendar = .current) -> [(title: String, items: [T])] {
        var result: [(title: String, items: [T])] = []
        for item in items {
            let title = of(date(item), calendar: calendar)
            if result.last?.title == title {
                result[result.count - 1].items.append(item)
            } else {
                result.append((title, [item]))
            }
        }
        return result
    }
}

/// ⌘-click opens a link in a new background tab, as in Chrome.
@MainActor
func openFromBrowserPage(_ url: URL, store: TabStore) {
    let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
    if flags.contains(.command) {
        store.newTab(url: url, select: flags.contains(.shift), after: store.selectedTab, focusAddressBar: false)
    } else {
        store.navigateSelected(to: url)
    }
}
