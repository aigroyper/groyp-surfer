import AppKit
import SwiftUI

/// A command the assistant wants to run, inline in the conversation (Cursor-style): what it does in
/// plain words, the command itself (highlighted, folded to a few lines), and Run / Skip / Always allow.
/// Once answered the buttons give way to how it went, and the command's output fills in below.
struct PanelCommandCard: View {
    @Environment(\.theme) private var theme
    let card: CommandApproval
    /// The bridge's report of the run, once it started.
    let run: AssistantActivity?
    @ObservedObject var panel: AssistantSession
    @State private var codeOpen = false
    @State private var outputOpen = false

    private static let foldedLines = 6
    private static let foldedOutputLines = 8

    private var pending: Bool { card.decision == .pending }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, theme.space.m)
                .padding(.top, theme.space.m)
                .padding(.bottom, theme.space.s)
            if !card.note.isEmpty {
                Text("“\(card.note)”")
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .help("The assistant’s own description. The command below is what runs.")
                    .padding(.horizontal, theme.space.m)
                    .padding(.bottom, theme.space.s)
            }
            code
            if pending && (!card.warnings.isEmpty || card.flagged) {
                warnings
                    .padding(.horizontal, theme.space.m)
                    .padding(.top, theme.space.s)
            }
            if pending {
                actions
                    .padding(theme.space.m)
            } else if let run {
                output(run)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.cardShape.fill(theme.surface))
        .overlay(theme.cardShape.strokeBorder(pending ? theme.strokeStrong : theme.stroke, lineWidth: 1))
        .clipShape(theme.cardShape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(pending ? "The assistant wants to run a command: \(card.summary)" : "Command: \(card.summary)")
        .id(card.id)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.space.s) {
            Icon(.terminal, size: 13)
                .foregroundStyle(theme.textSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.summary)
                    .font(theme.ui(TypeScale.body, .semibold))
                    .foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text("in \(card.cwd)")
                    .font(theme.dataMono(TypeScale.caption))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: theme.space.s)
            status
        }
    }

    @ViewBuilder
    private var status: some View {
        let (label, symbol, color) = statusLine
        if !label.isEmpty {
            HStack(spacing: 4) {
                if let symbol {
                    Icon(symbol, size: 11)
                } else {
                    ProgressView().controlSize(.mini)
                }
                Text(label)
                    .lineLimit(1)
            }
            .font(theme.ui(TypeScale.caption, .medium))
            .foregroundStyle(color)
            .help(statusHelp)
        }
    }

    /// What happened, for the header's right edge. A nil symbol shows a spinner.
    private var statusLine: (String, Lucide?, Color) {
        switch card.decision {
        case .pending: return ("", .circleDashed, theme.textTertiary)
        case .skipped: return ("Skipped", .octagonX, theme.textTertiary)
        case .timedOut: return ("Skipped, no answer", .octagonX, theme.textTertiary)
        case .ran, .always, .allowedBefore, .auto:
            guard let run else { return ("Starting", nil, theme.textSecondary) }
            switch run.state {
            case .running: return ("Running", nil, theme.textSecondary)
            case .done: return (finishedLabel(run), .circleCheck, theme.success)
            case .failed: return (finishedLabel(run), .circleX, theme.danger)
            case .stopped: return ("Stopped", .octagonX, theme.danger)
            case .undone: return ("Done", .circleCheck, theme.success)
            }
        }
    }

    private func finishedLabel(_ run: AssistantActivity) -> String {
        var parts: [String] = []
        if let code = run.exitCode, code != 0 { parts.append("Exit \(code)") } else { parts.append("Done") }
        if let seconds = run.seconds { parts.append(seconds < 10 ? String(format: "%.1fs", seconds) : PanelWorkLabel.clock(Int(seconds.rounded()))) }
        return parts.joined(separator: " · ")
    }

    private var statusHelp: String {
        switch card.decision {
        case .allowedBefore(let key): "Ran without asking: you always allow “\(key)”. Remove it in Settings → Assistant."
        case .always(let key): "You chose to always allow “\(key)”. Remove it in Settings → Assistant."
        case .auto: "Ran without asking: Computer mode’s auto mode is on."
        case .timedOut: "Nobody answered in time, so it didn’t run."
        case .skipped: "You skipped it, so it didn’t run."
        default: ""
        }
    }

    // MARK: Command

    private var codeLines: Int { card.lineCount }
    private var foldsCode: Bool { codeLines > Self.foldedLines || card.command.count > 480 }

    private var code: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(highlighted(card.command))
                .font(theme.dataMono(TypeScale.caption))
                .lineLimit(codeOpen || !foldsCode ? nil : Self.foldedLines)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, theme.space.m)
                .padding(.trailing, theme.space.m + 22)
                .padding(.vertical, theme.space.s)
            if foldsCode {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { codeOpen.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Icon(codeOpen ? .chevronUp : .chevronDown, size: 10)
                        Text(codeOpen ? "Show less" : "Show all \(codeLines) lines")
                    }
                    .font(theme.ui(TypeScale.caption, .medium))
                    .foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, theme.space.m)
                    .padding(.bottom, theme.space.s)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(theme.surfaceRaised)
        .overlay(alignment: .top) { Rectangle().fill(theme.stroke).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(theme.stroke).frame(height: 1) }
        .overlay(alignment: .topTrailing) {
            CopyIconButton(text: card.command)
                .padding(4)
        }
    }

    private func highlighted(_ text: String) -> AttributedString {
        var out = AttributedString()
        for piece in CommandSyntax.pieces(text) {
            var part = AttributedString(piece.text)
            switch piece.kind {
            case .plain: part.foregroundColor = theme.text
            case .program: part.foregroundColor = theme.text; part.font = theme.dataMono(TypeScale.caption, .semibold)
            case .keyword: part.foregroundColor = theme.accentInk; part.font = theme.dataMono(TypeScale.caption, .semibold)
            case .string: part.foregroundColor = theme.success
            case .comment: part.foregroundColor = theme.textTertiary
            case .flag: part.foregroundColor = theme.textSecondary
            case .variable, .number: part.foregroundColor = theme.warning
            }
            out += part
        }
        return out
    }

    // MARK: Asking

    private var warnings: some View {
        VStack(alignment: .leading, spacing: 4) {
            if card.flagged {
                warningLine("Earlier in this reply the assistant read a page that tries to instruct it. Make sure you asked for this.")
            }
            ForEach(card.warnings, id: \.self) { warningLine($0) }
        }
    }

    private func warningLine(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Icon(.triangleAlert, size: 11)
                .foregroundStyle(theme.warning)
                .accessibilityHidden(true)
            Text(text)
                .font(theme.ui(TypeScale.footnote))
                .foregroundStyle(theme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: theme.space.s) {
            HStack(spacing: theme.space.s) {
                Button {
                    panel.resolveCommand(card.id, .ran)
                } label: {
                    Label { Text("Run") } icon: { Icon(.play, size: 11) }
                }
                .buttonStyle(SettingsButtonStyle(kind: .primary))
                .keyboardShortcut(.return, modifiers: .command)
                .help("Run it once (⌘↩)")
                Button("Skip") { panel.resolveCommand(card.id, .skipped) }
                    .buttonStyle(SettingsButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .help("Don’t run it. The assistant is told you skipped it (esc)")
                Spacer(minLength: 0)
                if let key = card.allowKey {
                    Button("Always allow “\(key)”") { panel.resolveCommand(card.id, .always(key)) }
                        .buttonStyle(SettingsButtonStyle())
                        .lineLimit(1)
                        .help("Later “\(key)” commands run without asking. Remove it in Settings → Assistant.")
                }
            }
            Text("Runs as you, with no input, for up to 10 minutes. Stop ends it.")
                .font(theme.ui(TypeScale.caption))
                .foregroundStyle(theme.textTertiary)
        }
    }

    // MARK: Output

    @ViewBuilder
    private func output(_ run: AssistantActivity) -> some View {
        let text = run.output.trimmingCharacters(in: .newlines)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let folds = lines.count > Self.foldedOutputLines
        if text.isEmpty {
            if run.state != .running {
                Text(run.undoError.isEmpty ? "No output" : run.undoError)
                    .font(theme.ui(TypeScale.caption))
                    .foregroundStyle(theme.textTertiary)
                    .padding(.horizontal, theme.space.m)
                    .padding(.vertical, theme.space.s)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if folds {
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) { outputOpen.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Icon(outputOpen ? .chevronUp : .chevronDown, size: 10)
                            Text(outputOpen ? "Show the last \(Self.foldedOutputLines) lines" : "Show all \(lines.count) lines of output")
                        }
                        .font(theme.ui(TypeScale.caption, .medium))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.horizontal, theme.space.m)
                        .padding(.top, theme.space.s)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                // The end is where results and errors are, so the folded view keeps the tail.
                Text(outputOpen || !folds ? text : lines.suffix(Self.foldedOutputLines).joined(separator: "\n"))
                    .font(theme.dataMono(TypeScale.caption))
                    .foregroundStyle(run.state == .failed ? theme.danger : theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, theme.space.m)
                    .padding(.vertical, theme.space.s)
                if !run.undoError.isEmpty {
                    Text(run.undoError)
                        .font(theme.ui(TypeScale.caption))
                        .foregroundStyle(theme.danger)
                        .padding(.horizontal, theme.space.m)
                        .padding(.bottom, theme.space.s)
                }
            }
        }
    }
}

/// A small copy button that shows a check for a moment after copying.
private struct CopyIconButton: View {
    @Environment(\.theme) private var theme
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.2))
                copied = false
            }
        } label: {
            Icon(copied ? .check : .copy, size: 12)
                .foregroundStyle(theme.textTertiary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Copy the command")
        .accessibilityLabel("Copy the command")
    }
}
