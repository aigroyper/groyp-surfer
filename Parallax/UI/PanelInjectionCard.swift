import SwiftUI

/// The column's warning when a page tries to instruct the assistant. The reply (or the message about
/// to go out) waits here: nothing goes on until the person picks Continue, Stop, or Always ignore.
struct PanelInjectionCard: View {
    let alert: InjectionAlert
    @ObservedObject var panel: AssistantSession

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                Icon(.shieldAlert, size: 14)
                    .foregroundStyle(Theme.warning)
                Text(alert.headline)
                    .font(.ui(TypeScale.body, .semibold))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(alert.duringTurn
                 ? "The assistant is paused. This page has text that tries to tell it what to do. Parallax kept the hidden parts from it."
                 : "This page has text that tries to tell the assistant what to do. Your message hasn’t been sent yet.")
                .font(.ui(TypeScale.footnote))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(alert.findings.prefix(3).enumerated()), id: \.offset) { _, finding in
                VStack(alignment: .leading, spacing: 2) {
                    Text(finding.reason.prefix(1).uppercased() + finding.reason.dropFirst()
                         + (finding.hiddenHow.map { " · hidden: \($0)" } ?? " · visible on the page"))
                        .font(.ui(TypeScale.caption, .semibold))
                        .foregroundStyle(Theme.textSecondary)
                    Text("“\(finding.snippet)”")
                        .font(.dataMono(TypeScale.caption))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
            }
            if alert.findings.count > 3 {
                Text("\(alert.findings.count - 3) more in Settings → Assistant access.")
                    .font(.ui(TypeScale.caption))
                    .foregroundStyle(Theme.textTertiary)
            }
            HStack(spacing: Theme.Space.s) {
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
        .padding(Theme.Space.m)
        .background(Theme.cardShape.fill(Theme.surfaceRaised))
        .overlay(Theme.cardShape.strokeBorder(Theme.warning.opacity(0.7), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(alert.headline)
    }
}
