import SwiftUI

/// Small rounded button used in the assistant column ("Connect", "Check", "Retry").
/// Icon buttons in the column use `ChromeButton(round: true)`.
struct PanelPillStyle: ButtonStyle {
    var filled: Bool

    func makeBody(configuration: Configuration) -> some View {
        PanelPillBody(configuration: configuration, filled: filled)
    }

    private struct PanelPillBody: View {
        @Environment(\.theme) private var theme
        let configuration: ButtonStyleConfiguration
        let filled: Bool
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .spaceLabel(10, tracking: 1.6)
                .foregroundStyle(filled && isEnabled ? theme.window : (isEnabled ? theme.text : theme.textTertiary))
                .padding(.horizontal, theme.space.m)
                .frame(height: 28)
                .background(
                    theme.controlShape
                        .fill(filled && isEnabled ? theme.text : Color.clear)
                )
                .overlay(theme.controlShape.strokeBorder(filled && isEnabled ? Color.clear : theme.strokeStrong))
                .opacity(configuration.isPressed ? 0.75 : 1)
        }
    }
}

/// The tiny × buttons inside the share chip.
struct PanelChipButton: View {
    @Environment(\.theme) private var theme
    let symbol: Lucide
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Icon(symbol, size: 11)
                .foregroundStyle(theme.textSecondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Lays children left to right and wraps to a new line when the row is full.
/// With `centered`, each line sits in the middle of the available width.
struct FlowRow: Layout {
    var spacing: CGFloat = 6
    var centered = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX + (centered ? ((bounds.width - row.width) / 2).rounded() : 0)
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let next = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if next > width, !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
