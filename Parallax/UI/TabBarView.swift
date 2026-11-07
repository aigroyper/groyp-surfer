import SwiftUI

struct TabBarView: View {
    @ObservedObject var store: TabStore

    var body: some View {
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(store.tabs) { tab in
                            TabPill(tab: tab, isSelected: tab.id == store.selectedID,
                                    onSelect: { store.select(tab) },
                                    onClose: { store.closeTab(tab) })
                                .id(tab.id)
                        }
                        // Sits right after the last tab and scrolls with the tabs.
                        ChromeButton(symbol: "plus", help: "New Tab (⌘T)", size: 26) { store.newTab() }
                            .id("newTab")
                    }
                    .padding(.vertical, 6)
                }
                .onChange(of: store.selectedID) { _, id in
                    if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
                }
            }
        }
        .padding(.leading, 78) // room for the traffic lights
        .padding(.trailing, 10)
        .frame(height: 42)
        .background(Theme.window)
    }
}

private struct TabPill: View {
    @ObservedObject var tab: BrowserTab
    let isSelected: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            TabIcon(tab: tab)
            Text(tab.displayTitle)
                .font(.ui(12, isSelected ? .medium : .regular))
                .foregroundStyle(isSelected ? Theme.text : Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 16, height: 16)
                    .background(Rectangle().fill(hovering ? Theme.strokeStrong : .clear))
            }
            .buttonStyle(.plain)
            .opacity(isSelected || hovering ? 1 : 0)
            .help("Close Tab (⌘W)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(width: 196, height: 30)
        .background(
            Rectangle()
                .fill(isSelected ? Theme.surfaceRaised : (hovering ? Theme.surface : .clear))
        )
        .overlay(
            Rectangle()
                .strokeBorder(isSelected ? Theme.strokeStrong : .clear, lineWidth: 1)
        )
        .overlay(alignment: .top) {
            if isSelected {
                Rectangle().fill(Theme.glow).frame(height: 1.5).padding(.horizontal, 22)
                    .shadow(color: Theme.glowViolet.opacity(0.3), radius: 3)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        .help(tab.displayURL?.absoluteString ?? "New Tab")
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct TabIcon: View {
    @ObservedObject var tab: BrowserTab

    var body: some View {
        Group {
            if tab.isLoading && tab.favicon == nil {
                ProgressView().controlSize(.mini).scaleEffect(0.8)
            } else if let icon = tab.favicon {
                Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .clipShape(Rectangle())
            } else if tab.isStartPage || GrokLink.isGrok(tab.displayURL) {
                Image(systemName: "sparkle").foregroundStyle(Theme.glowDiagonal)
                    .font(.system(size: 11, weight: .semibold))
            } else {
                Image(systemName: "globe").foregroundStyle(Theme.textTertiary)
                    .font(.system(size: 11))
            }
        }
        .frame(width: 15, height: 15)
    }
}
