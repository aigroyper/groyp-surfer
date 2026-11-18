import SwiftUI

/// Comet's Search / Computer switch, at the left of the composer row next to +. The active mode
/// shows its name; the other is just its icon. Square in square themes, like the other controls.
struct PanelModeToggle: View {
    @ObservedObject var panel: AssistantSession

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AssistantMode.allCases, id: \.self) { mode in
                segment(mode)
            }
        }
        .padding(2)
        .background(Theme.controlShape.fill(Theme.surface))
        .overlay(Theme.controlShape.strokeBorder(Theme.stroke))
        .animation(.easeOut(duration: 0.15), value: panel.mode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Assistant mode")
    }

    private func segment(_ mode: AssistantMode) -> some View {
        let active = panel.mode == mode
        return Button { panel.mode = mode } label: {
            HStack(spacing: 6) {
                Icon(mode.symbol, size: 15)
                if active {
                    Text(mode.title)
                        .font(.ui(TypeScale.footnote, .medium))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(active ? Theme.window : Theme.textSecondary)
            .padding(.horizontal, active ? 10 : 8)
            .frame(height: 30)
            .background(Theme.controlShape.fill(active ? Theme.text : .clear))
            .contentShape(Theme.controlShape)
        }
        .buttonStyle(.plain)
        .help(mode.help)
        .accessibilityLabel(mode.title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// One line above the composer while Computer is on, so it is never on by surprise.
struct PanelComputerBanner: View {
    /// Local models don't get the Computer tools, so the banner says so instead of promising them.
    var local = false
    /// Auto mode (Settings → Assistant access), switchable here too.
    @ObservedObject var settings: BrowserSettings

    private var text: String {
        if local { return "Computer mode needs a cloud assistant. Local models can't create files or run commands." }
        if settings.assistantComputerAuto {
            return "Auto: the assistant creates files, runs commands and uses your tabs without asking. It still stops at pages that try to instruct it."
        }
        return "Computer mode: the assistant can create files and run commands. You approve each one."
    }

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Icon(.laptop, size: 13)
                .foregroundStyle(Theme.text)
            Text(text)
                .font(.ui(TypeScale.footnote))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(3)
            Spacer(minLength: 0)
            if !local {
                HStack(spacing: 6) {
                    Text("Auto")
                        .font(.ui(TypeScale.footnote, .medium))
                        .foregroundStyle(Theme.text)
                    SquareSwitch(isOn: $settings.assistantComputerAuto, label: "Auto mode")
                }
                .help("Auto mode: no approval popups in Computer mode. Also in Settings → Assistant access.")
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Shown while the person has let the assistant take control for this task. Stop ends the turn;
/// Take back control keeps it running but makes each later read and action ask again.
struct PanelControlBanner: View {
    @ObservedObject var panel: AssistantSession

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Icon(.hand, size: 13)
                .foregroundStyle(Theme.text)
            Text("The assistant is using your tabs for this task without asking.")
                .font(.ui(TypeScale.footnote))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button("Take back control") { panel.revokeTaskControl() }
                .buttonStyle(SettingsButtonStyle())
                .help("Later reads and actions in this reply ask you first again")
        }
        .accessibilityElement(children: .contain)
    }
}
