import SwiftUI

/// The column's warning when a page tries to instruct the assistant. The reply (or the message about
/// to go out) waits here: nothing goes on until the person picks Continue, Stop, or Always ignore.
struct PanelInjectionCard: View {
    @Environment(\.theme) private var theme
    let alert: InjectionAlert
    @ObservedObject var panel: AssistantSession

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space.s) {
            HStack(alignment: .firstTextBaseline, spacing: theme.space.s) {
                Icon(.shieldAlert, size: 14)
                    .foregroundStyle(theme.warning)
                Text(alert.headline)
                    .font(theme.ui(TypeScale.body, .semibold))
                    .foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(alert.duringTurn
                 ? "The assistant is paused. This page has text that tries to tell it what to do. Groyp Surfer kept the hidden parts from it."
                 : "This page has text that tries to tell the assistant what to do. Your message hasn’t been sent yet.")
                .font(theme.ui(TypeScale.footnote))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(alert.findings.prefix(3).enumerated()), id: \.offset) { _, finding in
                VStack(alignment: .leading, spacing: 2) {
                    Text(finding.reason.prefix(1).uppercased() + finding.reason.dropFirst()
                         + (finding.hiddenHow.map { " · hidden: \($0)" } ?? " · visible on the page"))
                        .font(theme.ui(TypeScale.caption, .semibold))
                        .foregroundStyle(theme.textSecondary)
                    Text("“\(finding.snippet)”")
                        .font(theme.dataMono(TypeScale.caption))
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
            }
            if alert.findings.count > 3 {
                Text("\(alert.findings.count - 3) more in Settings → Assistant access.")
                    .font(theme.ui(TypeScale.caption))
                    .foregroundStyle(theme.textTertiary)
            }
            HStack(spacing: theme.space.s) {
                Button("Stop") { panel.resolveInjection(.stop) }
                    .buttonStyle(SettingsButtonStyle(kind: .primary))
                    .keyboardShortcut(.cancelAction)
                Button("Continue anyway") { panel.resolveInjection(.proceed) }
                    .buttonStyle(SettingsButtonStyle())
                    .help("The assistant gets the page without the hidden parts, told not to follow it. Commands and files then always ask.")
                Spacer(minLength: 0)
                Button("Always ignore this site") { panel.resolveInjection(.ignoreSite) }
                    .buttonStyle(SettingsButtonStyle())
                    .help("No more warnings for \(alert.site). Undo it in Settings → Assistant access.")
            }
            .padding(.top, 2)
        }
        .padding(theme.space.m)
        .background(theme.cardShape.fill(theme.surfaceRaised))
        .overlay(theme.cardShape.strokeBorder(theme.warning.opacity(0.7), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(alert.headline)
    }
}
