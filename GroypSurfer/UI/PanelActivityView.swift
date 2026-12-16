import SwiftUI
import AppKit

/// Commands this task ran (with their output, live) and files it made (with Undo), newest first.
/// Opened from the column header's terminal button; replaces the thread until closed.
struct PanelActivityView: View {
    @Environment(\.theme) private var theme
    @ObservedObject var panel: AssistantSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.space.s) {
                if panel.activity.isEmpty {
                    Text("Commands the assistant runs and files it makes in Computer mode show up here, with their output.")
                        .font(theme.ui(TypeScale.body))
                        .foregroundStyle(theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, theme.space.s)
                } else {
                    ForEach(panel.activity.reversed()) { item in
                        PanelActivityRow(panel: panel, item: item)
                    }
                    Text("Files it made can be undone. Commands can’t: what a command changed stays changed.")
                        .font(theme.ui(TypeScale.caption))
                        .foregroundStyle(theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, theme.space.xs)
                }
            }
            .padding(.horizontal, theme.space.l)
            .padding(.vertical, theme.space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct PanelActivityRow: View {
    @Environment(\.theme) private var theme
    @ObservedObject var panel: AssistantSession
    let item: AssistantActivity
    @State private var expanded: Bool?

    private var isOpen: Bool { expanded ?? (item.state == .running || item.state == .failed) }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space.s) {
            HStack(alignment: .top, spacing: 10) {
                Icon(item.kind == .command ? .terminal : .fileText, size: 16)
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(item.kind == .command ? theme.dataMono(TypeScale.footnote) : theme.ui(TypeScale.callout, .medium))
                        .foregroundStyle(item.state == .undone ? theme.textTertiary : theme.text)
                        .strikethrough(item.state == .undone)
                        .lineLimit(isOpen ? 8 : 2)
                        .textSelection(.enabled)
                    HStack(spacing: 6) {
                        stateMark
                        Text(statusText)
                            .font(theme.ui(TypeScale.caption))
                            .foregroundStyle(statusColor)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: theme.space.xs)
                trailing
            }
            if item.kind == .command && isOpen {
                output
            }
            if !item.undoError.isEmpty && item.kind == .file {
                Text(item.undoError)
                    .font(theme.ui(TypeScale.caption))
                    .foregroundStyle(theme.danger)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.cardShape.fill(theme.surfaceRaised))
        .overlay(theme.cardShape.strokeBorder(theme.stroke))
    }

    @ViewBuilder private var trailing: some View {
        if item.kind == .command {
            PanelChipButton(symbol: isOpen ? .chevronUp : .chevronDown, help: isOpen ? "Hide output" : "Show output") {
                expanded = !isOpen
            }
        } else {
            HStack(spacing: 4) {
                if item.state != .undone {
                    PanelChipButton(symbol: .folderOpen, help: "Show in Finder") { panel.revealActivity(item.id) }
                }
                if item.canUndo {
                    Button { panel.undoActivity(item.id) } label: {
                        HStack(spacing: 4) {
                            Icon(.undo, size: 12)
                            Text("Undo")
                        }
                        .font(theme.ui(TypeScale.footnote, .medium))
                        .foregroundStyle(theme.text)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .overlay(theme.controlShape.strokeBorder(theme.strokeStrong))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(item.previous == nil ? "Move this file to the Trash" : "Put back what the file held before")
                }
            }
        }
    }

    private var output: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(item.output.isEmpty ? (item.state == .running ? "Waiting for output…" : "No output") : item.output)
                    .font(theme.dataMono(TypeScale.caption))
                    .foregroundStyle(item.output.isEmpty ? theme.textTertiary : theme.textSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                Color.clear.frame(height: 1).id("end")
            }
            .frame(maxHeight: 220)
            .fixedSize(horizontal: false, vertical: true)
            .background(theme.controlShape.fill(theme.window))
            .overlay(theme.controlShape.strokeBorder(theme.stroke))
            .onChange(of: item.output) { _, _ in
                if item.state == .running { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private var stateMark: some View {
        switch item.state {
        case .running: ProgressView().controlSize(.mini).frame(width: 12, height: 12)
        case .done: Icon(.check, size: 11).foregroundStyle(theme.success)
        case .failed: Icon(.x, size: 11).foregroundStyle(theme.danger)
        case .stopped: Icon(.squareFill, size: 9).foregroundStyle(theme.textTertiary)
        case .undone: Icon(.undo, size: 11).foregroundStyle(theme.textTertiary)
        }
    }

    private var statusColor: Color {
        item.state == .failed ? theme.danger : theme.textTertiary
    }

    private var statusText: String {
        let seconds = item.seconds.map { $0 < 10 ? String(format: " · %.1fs", $0) : " · \(PanelWorkLabel.clock(Int($0.rounded())))" } ?? ""
        switch item.state {
        case .running:
            return "Running" + (item.detail.isEmpty ? "" : " in \(item.detail)")
        case .done:
            return item.kind == .file ? item.detail : "Exit 0\(seconds)"
        case .failed:
            return "Exit \(item.exitCode.map(String.init) ?? "?")\(seconds)"
        case .stopped:
            return (item.undoError.isEmpty ? "Stopped" : item.undoError) + seconds
        case .undone:
            return item.previous == nil ? "Undone · moved to the Trash" : "Undone · old contents put back"
        }
    }
}
