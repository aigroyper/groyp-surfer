import SwiftUI

// MARK: - Building blocks (Groyp Surfer style: theme corners, hairline strokes, quiet headers)

/// A titled group of rows: a quiet header above a hairline card on the page's black.
struct SettingsCard<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsSectionHeader(title: title)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.cardShape.fill(theme.surface))
                .clipShape(theme.cardShape)
                .overlay(theme.cardShape.strokeBorder(theme.stroke))
            if let footer {
                Text(footer)
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The quiet label over a group of settings: body text in the secondary color, no caps or tracking.
struct SettingsSectionHeader: View {
    @Environment(\.theme) private var theme
    let title: String

    var body: some View {
        Text(title)
            .font(theme.ui(TypeScale.body, .medium))
            .foregroundStyle(theme.textSecondary)
            .padding(.leading, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

struct SettingsRow<Accessory: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    var detail: String? = nil
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(theme.ui(TypeScale.callout)).foregroundStyle(theme.text)
                if let detail {
                    Text(detail).font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            accessory
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

struct ToggleRow: View {
    let title: String
    @Binding var isOn: Bool
    /// A line under the title saying what the switch does.
    var detail: String? = nil

    var body: some View {
        SettingsRow(title: title, detail: detail) { SquareSwitch(isOn: $isOn, label: title) }
            .contentShape(Rectangle())
            .onTapGesture { isOn.toggle() }
            // One element for VoiceOver: the row's title is the switch's name.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityHint(detail ?? "")
            .accessibilityValue(isOn ? "On" : "Off")
            .accessibilityAddTraits(.isToggle)
            .accessibilityAction { isOn.toggle() }
    }
}

struct RowDivider: View {
    @Environment(\.theme) private var theme
    var body: some View { Rectangle().fill(theme.stroke).frame(height: 1) }
}

struct EmptyRow: View {
    @Environment(\.theme) private var theme
    let text: String
    var body: some View {
        Text(text)
            .font(theme.ui(TypeScale.footnote))
            .foregroundStyle(theme.textTertiary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 18)
    }
}

/// On/off switch (square in the default theme): hollow when off, glowing ink when on.
struct SquareSwitch: View {
    @Environment(\.theme) private var theme
    @Binding var isOn: Bool
    /// What the switch controls. VoiceOver reads it; a switch inside a `ToggleRow` takes the row's title.
    var label: String = ""

    var body: some View {
        Button { isOn.toggle() } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                RoundedRectangle(cornerRadius: min(theme.radius.control * 1.5, 10), style: .continuous)
                    .fill(isOn ? AnyShapeStyle(theme.glowDiagonal) : AnyShapeStyle(theme.surfaceRaised))
                    .overlay(RoundedRectangle(cornerRadius: min(theme.radius.control * 1.5, 10), style: .continuous)
                        .strokeBorder(isOn ? Color.clear : theme.strokeStrong))
                RoundedRectangle(cornerRadius: max(min(theme.radius.control * 1.5, 10) - 3, 0), style: .continuous)
                    .fill(isOn ? theme.window : theme.textSecondary)
                    .frame(width: 14, height: 14)
                    .padding(3)
            }
            .frame(width: 38, height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.14), value: isOn)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

struct SegmentedChoice<Option: Identifiable & Hashable>: View {
    @Environment(\.theme) private var theme
    let options: [Option]
    let label: KeyPath<Option, String>
    @Binding var selection: Option

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                let selected = option == selection
                Button { selection = option } label: {
                    Text(option[keyPath: label])
                        .font(theme.ui(TypeScale.footnote, .semibold))
                        .labelCase(tracking: 0.6)
                        .foregroundStyle(selected ? theme.window : theme.textSecondary)
                        .padding(.horizontal, 14)
                        .frame(height: 28)
                        .background(theme.controlShape.fill(selected ? AnyShapeStyle(theme.glowDiagonal) : AnyShapeStyle(Color.clear)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .overlay(theme.controlShape.strokeBorder(theme.strokeStrong))
        .animation(.easeOut(duration: 0.12), value: selection)
    }
}

struct SettingsField: View {
    @Environment(\.theme) private var theme
    let placeholder: String
    @Binding var text: String
    var secure = false
    var mono = false
    var icon: Lucide? = nil
    /// Takes the keyboard when it appears, e.g. the first field of a dialog.
    var autofocus = false
    var onSubmit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            if let icon {
                Icon(icon, size: 13).foregroundStyle(theme.textTertiary)
            }
            Group {
                if secure {
                    SecureField("", text: $text, prompt: Text(placeholder).foregroundStyle(theme.textTertiary))
                } else {
                    TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(theme.textTertiary))
                }
            }
            .textFieldStyle(.plain)
            .font(mono ? theme.dataMono(TypeScale.footnote) : theme.ui(TypeScale.body))
            .accessibilityLabel(placeholder)
            .foregroundStyle(theme.text)
            .focused($focused)
            .onSubmit(onSubmit)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(theme.controlShape.fill(theme.window))
        .overlay(theme.controlShape.strokeBorder(focused ? AnyShapeStyle(theme.glow) : AnyShapeStyle(theme.strokeStrong),
                                          lineWidth: focused ? 1.3 : 1))
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .onAppear { if autofocus { DispatchQueue.main.async { focused = true } } }
        .animation(.easeOut(duration: 0.14), value: focused)
    }
}

struct FieldLabel<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    @ViewBuilder var content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(theme.ui(TypeScale.footnote, .medium)).foregroundStyle(theme.textSecondary)
            content
        }
    }
}

struct ModalCard<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(theme.display(19)).foregroundStyle(theme.text)
            content
        }
        .padding(22)
        .frame(width: 440, alignment: .leading)
        .background(theme.surface)
        .overlay(alignment: .top) { Rectangle().fill(theme.glow).frame(height: 1.5) }
        .clipShape(theme.panelShape)
        .overlay(theme.panelShape.strokeBorder(theme.strokeStrong))
        .themeShadow()
    }
}

/// Compact square button: `.primary` glows, `.danger` is red, default is a hairline outline.
struct SettingsButtonStyle: ButtonStyle {
    enum Kind { case secondary, primary, danger }
    var kind: Kind = .secondary

    func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, kind: kind)
    }

    private struct StyledButton: View {
        @Environment(\.theme) private var theme
        let configuration: Configuration
        let kind: Kind
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .labelStyle(.titleAndIcon)
                .font(theme.ui(TypeScale.footnote, .semibold))
                .labelCase(tracking: 0.6)
                .foregroundStyle(foreground)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(theme.controlShape.fill(background))
                .overlay(theme.controlShape.strokeBorder(kind == .secondary ? theme.strokeStrong : .clear))
                .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }

        private var foreground: Color {
            switch kind {
            case .primary: theme.window
            case .danger: .white
            case .secondary: hovering && isEnabled ? theme.text : theme.textSecondary
            }
        }

        private var background: AnyShapeStyle {
            switch kind {
            case .primary: AnyShapeStyle(theme.glowDiagonal)
            case .danger: AnyShapeStyle(theme.danger)
            case .secondary: AnyShapeStyle(hovering && isEnabled ? theme.surfaceRaised : theme.surface)
            }
        }
    }
}
