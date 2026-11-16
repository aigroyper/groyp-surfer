import SwiftUI
import AppKit

/// The button at the right end of the tab strip that holds hidden tabs. A click lists them; a
/// tab dragged onto it is hidden (it lights up while one is over it). A count shows how many
/// are hidden, and a speaker shows when one of them is playing.
struct HiddenTabsButton: View {
    @ObservedObject var store: TabStore
    @State private var hovering = false

    var body: some View {
        let hidden = store.hiddenTabs
        let targeted = store.hideDropTargeted
        Icon(.archive, size: 15)
            .foregroundStyle(hovering || targeted || !hidden.isEmpty ? Theme.text : Theme.textSecondary)
            .frame(width: 28, height: 28)
            .background(Theme.controlShape.fill(targeted ? Theme.surfaceRaised : (hovering ? Theme.surfaceHover : .clear)))
            .overlay(Theme.controlShape.strokeBorder(targeted ? Theme.accentInk : .clear, lineWidth: 1.5))
            .overlay(alignment: .topTrailing) {
                if !hidden.isEmpty {
                    Text(hidden.count > 9 ? "9+" : "\(hidden.count)")
                        .font(.dataMono(8.5))
                        .foregroundStyle(Theme.window)
                        .padding(.horizontal, 2.5)
                        .frame(minWidth: 11, minHeight: 11)
                        .background(Theme.controlShape.fill(Theme.text))
                        .offset(x: 1, y: -1)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                // One per hidden tab, drawn on the same spot: any playing tab shows the speaker.
                ZStack {
                    ForEach(hidden, id: \.id) { HiddenAudioMark(tab: $0) }
                }
                .offset(x: 1, y: 1)
                .allowsHitTesting(false)
            }
            .background {
                TitlebarButton(help: hidden.isEmpty ? "Hidden tabs" : "Hidden tabs (\(hidden.count))",
                               onHover: { hovering = $0 }) {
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
    }
}

/// The speaker on the hidden-tabs button, shown while this hidden tab is playing.
private struct HiddenAudioMark: View {
    @ObservedObject var tab: BrowserTab

    var body: some View {
        if tab.isAudible && !tab.isAudioMuted {
            Icon(.volume, size: 9)
                .foregroundStyle(Theme.text)
                .padding(1)
                .background(Theme.controlShape.fill(Theme.window))
        }
    }
}

/// The list under the hidden-tabs button: each hidden tab with its icon, title and speaker. A
/// click puts it back on the strip and selects it. Also Show All, and Search Tabs, which this
/// button used to open.
struct HiddenTabsList: View {
    @ObservedObject var store: TabStore

    var body: some View {
        let hidden = store.hiddenTabs
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Hidden Tabs")
                    .font(.ui(TypeScale.caption, .semibold))
                    .labelCase(tracking: 1.2)
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                if !hidden.isEmpty {
                    Button("Show All") { store.unhideAllTabs() }
                        .buttonStyle(.plain)
                        .font(.ui(TypeScale.caption, .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .help("Put every hidden tab back on the strip")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 6)

            if hidden.isEmpty {
                Text("Right-click a tab and choose Hide Tab, or drag a tab here. It keeps running, so music keeps playing.")
                    .font(.ui(TypeScale.footnote))
                    .foregroundStyle(Theme.textSecondary)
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

            Divider().overlay(Theme.stroke).padding(.vertical, 6)
            Button {
                store.isHiddenTabsVisible = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { store.showTabSearch() }
            } label: {
                HStack(spacing: 10) {
                    Icon(.search, size: 14.5)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 18)
                    Text("Search Tabs")
                        .font(.ui(TypeScale.body))
                        .foregroundStyle(Theme.text)
                    Spacer(minLength: 8)
                    Text("⇧⌘A")
                        .font(.dataMono(TypeScale.caption))
                        .foregroundStyle(Theme.textTertiary)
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
                        .font(.ui(TypeScale.body))
                        .foregroundStyle(Theme.text)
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
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tab.isAudioMuted ? "Unmute Site" : "Mute Site")
            }
            Button { store.closeHiddenTab(tab) } label: {
                Icon(.x, size: 12)
                    .foregroundStyle(hovering ? Theme.text : Theme.textTertiary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close Tab")
            .accessibilityLabel("Close \(tab.displayTitle)")
        }
        .padding(.trailing, 4)
        .background(Theme.controlShape.fill(hovering ? Theme.surfaceHover : .clear))
        .onHover { hovering = $0 }
    }
}
