import SwiftUI
import AppKit

/// Commands this task ran (with their output, live) and files it made (with Undo), newest first.
/// Opened from the column header's terminal button; replaces the thread until closed.
struct PanelActivityView: View {
    @ObservedObject var panel: AssistantSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                if panel.activity.isEmpty {
                    Text("Commands the assistant runs and files it makes in Computer mode show up here, with their output.")
                        .font(.ui(TypeScale.body))
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Theme.Space.s)
                } else {
                    ForEach(panel.activity.reversed()) { item in
                        PanelActivityRow(panel: panel, item: item)
                    }
                    Text("Files it made can be undone. Commands can’t: what a command changed stays changed.")
                        .font(.ui(TypeScale.caption))
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Theme.Space.xs)
                }
            }
            .padding(.horizontal, Theme.Space.l)
            .padding(.vertical, Theme.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct PanelActivityRow: View {
    @ObservedObject var panel: AssistantSession
    let item: AssistantActivity
    @State private var expanded: Bool?

    private var isOpen: Bool { expanded ?? (item.state == .running || item.state == .failed) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(alignment: .top, spacing: 10) {
                Icon(item.kind == .command ? .terminal : .fileText, size: 16)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(item.kind == .command ? .dataMono(TypeScale.footnote) : .ui(TypeScale.callout, .medium))
                        .foregroundStyle(item.state == .undone ? Theme.textTertiary : Theme.text)
                        .strikethrough(item.state == .undone)
                        .lineLimit(isOpen ? 8 : 2)
                        .textSelection(.enabled)
                    HStack(spacing: 6) {
                        stateMark
                        Text(statusText)
                            .font(.ui(TypeScale.caption))
                            .foregroundStyle(statusColor)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: Theme.Space.xs)
                trailing
            }
            if item.kind == .command && isOpen {
                output
            }
            if !item.undoError.isEmpty && item.kind == .file {
                Text(item.undoError)
                    .font(.ui(TypeScale.caption))
                    .foregroundStyle(Theme.danger)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardShape.fill(Theme.surfaceRaised))
        .overlay(Theme.cardShape.strokeBorder(Theme.stroke))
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
                        .font(.ui(TypeScale.footnote, .medium))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .overlay(Theme.controlShape.strokeBorder(Theme.strokeStrong))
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
                    .font(.dataMono(TypeScale.caption))
                    .foregroundStyle(item.output.isEmpty ? Theme.textTertiary : Theme.textSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                Color.clear.frame(height: 1).id("end")
            }
            .frame(maxHeight: 220)
            .fixedSize(horizontal: false, vertical: true)
            .background(Theme.controlShape.fill(Theme.window))
            .overlay(Theme.controlShape.strokeBorder(Theme.stroke))
            .onChange(of: item.output) { _, _ in
                if item.state == .running { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private var stateMark: some View {
        switch item.state {
        case .running: ProgressView().controlSize(.mini).frame(width: 12, height: 12)
        case .done: Icon(.check, size: 11).foregroundStyle(Theme.success)
        case .failed: Icon(.x, size: 11).foregroundStyle(Theme.danger)
        case .stopped: Icon(.squareFill, size: 9).foregroundStyle(Theme.textTertiary)
        case .undone: Icon(.undo, size: 11).foregroundStyle(Theme.textTertiary)
        }
    }

    private var statusColor: Color {
        item.state == .failed ? Theme.danger : Theme.textTertiary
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
