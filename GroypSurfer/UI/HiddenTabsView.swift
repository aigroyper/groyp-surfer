import SwiftUI
import AppKit

/// The button at the right end of the tab strip that holds hidden tabs. A click lists them; a
/// tab dragged onto it is hidden (it lights up while one is over it). A count shows how many
/// are hidden, and a speaker shows when one of them is playing.
struct HiddenTabsButton: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @State private var hovering = false
    @State private var peekWork: DispatchWorkItem?

    var body: some View {
        let hidden = store.hiddenTabs
        let targeted = store.hideDropTargeted
        // Everything drawn here is decoration; the AppKit button on top takes the click. A SwiftUI
        // shape over it (even a clear outline) would make the hosting view take the click instead.
        Icon(.archive, size: 15)
            .foregroundStyle(hovering || targeted || !hidden.isEmpty ? theme.text : theme.textSecondary)
            .frame(width: 28, height: 28)
            .background(theme.controlShape.fill(targeted ? theme.surfaceRaised : (hovering ? theme.surfaceHover : .clear)))
            .overlay(theme.controlShape.strokeBorder(targeted ? theme.accentInk : .clear, lineWidth: 1.5))
            .overlay(alignment: .topTrailing) {
                if !hidden.isEmpty {
                    Text(hidden.count > 9 ? "9+" : "\(hidden.count)")
                        .font(theme.dataMono(8.5))
                        .foregroundStyle(theme.window)
                        .padding(.horizontal, 2.5)
                        .frame(minWidth: 11, minHeight: 11)
                        .background(theme.controlShape.fill(theme.text))
                        .offset(x: 1, y: -1)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                // One per hidden tab, drawn on the same spot: any playing tab shows the speaker.
                ZStack {
                    ForEach(hidden, id: \.id) { HiddenAudioMark(tab: $0) }
                }
                .offset(x: 1, y: 1)
            }
            .allowsHitTesting(false)
            .overlay {
                TitlebarButton(help: "", onHover: hover) {
                    cancelPeek()
                    store.isHiddenTabsVisible = true
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { store.hideButtonFrame = $0 }
            .windowPopup(isPresented: $store.isHiddenTabsVisible, alignment: .trailing) {
                HiddenTabsList(store: store)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(hidden.isEmpty ? "Hidden tabs" : "Hidden tabs, \(hidden.count)")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { store.isHiddenTabsVisible = true }
            .animation(.easeOut(duration: 0.12), value: targeted)
            .onChange(of: store.isHiddenTabsVisible) { _, open in if open { cancelPeek() } }
    }

    /// Resting on the button shows the hidden tabs under it, as a tab's hover card does.
    private func hover(_ inside: Bool) {
        hovering = inside
        guard inside else { return cancelPeek() }
        peekWork?.cancel()
        let work = DispatchWorkItem { [store] in
            MainActor.assumeIsolated {
                if !store.isHiddenTabsVisible && store.stripDrag == nil { store.hiddenTabsPeek = true }
            }
        }
        peekWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func cancelPeek() {
        peekWork?.cancel()
        peekWork = nil
        if store.hiddenTabsPeek { store.hiddenTabsPeek = false }
    }
}

/// What resting the pointer on the hidden-tabs button shows: a compact list of the hidden tabs
/// (icon, title, speaker) right under the button, inside the window. Click the button for the
/// full list, where a tab can be brought back.
struct HiddenTabsPeek: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    static let width: CGFloat = 260

    var body: some View {
        let hidden = store.hiddenTabs
        VStack(alignment: .leading, spacing: 0) {
            Text(hidden.isEmpty ? "No Hidden Tabs" : "Hidden Tabs")
                .font(theme.ui(TypeScale.caption, .semibold))
                .labelCase(tracking: 1.2)
                .foregroundStyle(theme.textTertiary)
                .padding(.bottom, hidden.isEmpty ? 0 : 4)
            if hidden.isEmpty {
                Text("Right-click a tab ▸ Hide Tab, or drag a tab here.")
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            ForEach(hidden.prefix(8), id: \.id) { tab in
                HiddenPeekRow(tab: tab)
            }
            if hidden.count > 8 {
                Text("\(hidden.count - 8) more")
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textSecondary)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: Self.width, alignment: .leading)
        .background(theme.surface)
        .clipShape(theme.panelShape)
        .overlay(theme.panelShape.strokeBorder(theme.strokeStrong, lineWidth: 1))
        .themeShadow(Theme.shadowSmall)
    }

    /// Right edge under the button's right edge, kept inside the window.
    static func origin(below button: CGRect, in window: CGSize, gap: CGFloat = 4, margin: CGFloat = 8) -> CGPoint {
        let x = min(max(margin, button.maxX - width), window.width - width - margin)
        return CGPoint(x: x, y: button.maxY + gap)
    }
}

private struct HiddenPeekRow: View {
    @Environment(\.theme) private var theme
    @ObservedObject var tab: BrowserTab

    var body: some View {
        HStack(spacing: 8) {
            TabIcon(tab: tab)
            Text(tab.displayTitle)
                .font(theme.ui(TypeScale.footnote))
                .foregroundStyle(theme.text)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if !tab.isStartPage && (tab.isAudible || tab.isAudioMuted) {
                Icon(tab.isAudioMuted ? .volumeX : .volume, size: 11)
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .frame(height: 24)
    }
}

/// The speaker on the hidden-tabs button, shown while this hidden tab is playing.
private struct HiddenAudioMark: View {
    @Environment(\.theme) private var theme
    @ObservedObject var tab: BrowserTab

    var body: some View {
        if tab.isAudible && !tab.isAudioMuted {
            Icon(.volume, size: 9)
                .foregroundStyle(theme.text)
                .padding(1)
                .background(theme.controlShape.fill(theme.window))
        }
    }
}

/// The list under the hidden-tabs button: each hidden tab with its icon, title and speaker. A
/// click puts it back on the strip and selects it. Also Show All, and Search Tabs, which this
/// button used to open.
struct HiddenTabsList: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore

    var body: some View {
        let hidden = store.hiddenTabs
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Hidden Tabs")
                    .font(theme.ui(TypeScale.caption, .semibold))
                    .labelCase(tracking: 1.2)
                    .foregroundStyle(theme.textTertiary)
                Spacer()
                if !hidden.isEmpty {
                    Button("Show All") { store.unhideAllTabs() }
                        .buttonStyle(.plain)
                        .font(theme.ui(TypeScale.caption, .semibold))
                        .foregroundStyle(theme.textSecondary)
                        .help("Put every hidden tab back on the strip")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 6)

            if hidden.isEmpty {
                Text("Right-click a tab and choose Hide Tab, or drag a tab here. It keeps running, so music keeps playing.")
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(hidden, id: \.id) { tab in
                            HiddenTabRow(store: store, tab: tab)
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .frame(maxHeight: 320)
                .fixedSize(horizontal: false, vertical: true)
            }

            Divider().overlay(theme.stroke).padding(.vertical, 6)
            Button {
                store.isHiddenTabsVisible = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { store.showTabSearch() }
            } label: {
                HStack(spacing: 10) {
                    Icon(.search, size: 14.5)
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 18)
                    Text("Search Tabs")
                        .font(theme.ui(TypeScale.body))
                        .foregroundStyle(theme.text)
                    Spacer(minLength: 8)
                    Text("⇧⌘A")
                        .font(theme.dataMono(TypeScale.caption))
                        .foregroundStyle(theme.textTertiary)
                }
                .padding(.horizontal, 14)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(MenuRowStyle())
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
        }
        .frame(width: 300, alignment: .leading)
    }
}

private struct HiddenTabRow: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Button { store.unhideTab(tab) } label: {
                HStack(spacing: 10) {
                    TabIcon(tab: tab)
                        .frame(width: 18)
                    Text(tab.displayTitle)
                        .font(theme.ui(TypeScale.body))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                }
                .padding(.leading, 8)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(tab.displayURL?.absoluteString ?? tab.displayTitle)
            .accessibilityLabel("Show \(tab.displayTitle)")

            if !tab.isStartPage && (tab.isAudible || tab.isAudioMuted) {
                Button { store.toggleMute(tab) } label: {
                    Icon(tab.isAudioMuted ? .volumeX : .volume, size: 12)
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tab.isAudioMuted ? "Unmute Site" : "Mute Site")
            }
            Button { store.closeHiddenTab(tab) } label: {
                Icon(.x, size: 12)
                    .foregroundStyle(hovering ? theme.text : theme.textTertiary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close Tab")
            .accessibilityLabel("Close \(tab.displayTitle)")
        }
        .padding(.trailing, 4)
        .background(theme.controlShape.fill(hovering ? theme.surfaceHover : .clear))
        .onHover { hovering = $0 }
    }
}
