import SwiftUI

/// Chrome's status bubble: the address of the link under the pointer, in the page's bottom-left
/// corner. It takes no clicks, so the page under it stays usable.
struct LinkStatusBubble: View {
    @Environment(\.theme) private var theme
    @ObservedObject var tab: BrowserTab

    var body: some View {
        GeometryReader { proxy in
            if let link = tab.hoveredLink, !tab.isStartPage, tab.internalPage == nil {
                Text(Self.display(link))
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(theme.surfaceRaised, in: theme.controlShape)
                    .overlay(theme.controlShape.stroke(theme.stroke, lineWidth: 1))
                    .frame(maxWidth: max(120, proxy.size.width * 0.6), alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .accessibilityLabel("Link: \(link)")
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: tab.hoveredLink)
        .allowsHitTesting(false)
    }

    /// Chrome drops `https://` and a trailing slash on a bare host, and decodes percent escapes.
    static func display(_ link: String) -> String {
        var text = link.removingPercentEncoding ?? link
        if text.hasPrefix("https://") { text.removeFirst("https://".count) }
        if text.hasSuffix("/"), !text.dropLast().contains("/") { text.removeLast() }
        return text
    }
}
