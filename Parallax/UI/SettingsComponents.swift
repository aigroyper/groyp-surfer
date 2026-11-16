import SwiftUI

// MARK: - Building blocks (Parallax style: theme corners, hairline strokes, small caps labels)

struct SettingsCard<Content: View>: View {
    let title: String
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.ui(TypeScale.footnote, .semibold))
                .labelCase(tracking: 1.2)
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(Theme.textTertiary)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.cardShape.fill(Theme.surface))
                .clipShape(Theme.cardShape)
                .overlay(Theme.cardShape.strokeBorder(Theme.stroke))
            if let footer {
                Text(footer)
                    .font(.ui(TypeScale.footnote))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsRow<Accessory: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.ui(TypeScale.callout)).foregroundStyle(Theme.text)
                if let detail {
                    Text(detail).font(.ui(TypeScale.footnote)).foregroundStyle(Theme.textTertiary)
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
    var body: some View { Rectangle().fill(Theme.stroke).frame(height: 1) }
}

struct EmptyRow: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.ui(TypeScale.footnote))
            .foregroundStyle(Theme.textTertiary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 18)
    }
}

/// On/off switch (square in the default theme): hollow when off, glowing ink when on.
struct SquareSwitch: View {
    @Binding var isOn: Bool
    /// What the switch controls. VoiceOver reads it; a switch inside a `ToggleRow` takes the row's title.
    var label: String = ""

    var body: some View {
        Button { isOn.toggle() } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                RoundedRectangle(cornerRadius: min(Theme.Radius.control * 1.5, 10), style: .continuous)
                    .fill(isOn ? AnyShapeStyle(Theme.glowDiagonal) : AnyShapeStyle(Theme.surfaceRaised))
                    .overlay(RoundedRectangle(cornerRadius: min(Theme.Radius.control * 1.5, 10), style: .continuous)
                        .strokeBorder(isOn ? Color.clear : Theme.strokeStrong))
                RoundedRectangle(cornerRadius: max(min(Theme.Radius.control * 1.5, 10) - 3, 0), style: .continuous)
                    .fill(isOn ? Theme.window : Theme.textSecondary)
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
    let options: [Option]
    let label: KeyPath<Option, String>
    @Binding var selection: Option

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                let selected = option == selection
                Button { selection = option } label: {
                    Text(option[keyPath: label])
                        .font(.ui(TypeScale.footnote, .semibold))
                        .labelCase(tracking: 0.6)
                        .foregroundStyle(selected ? Theme.window : Theme.textSecondary)
                        .padding(.horizontal, 14)
                        .frame(height: 28)
                        .background(Theme.controlShape.fill(selected ? AnyShapeStyle(Theme.glowDiagonal) : AnyShapeStyle(Color.clear)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .overlay(Theme.controlShape.strokeBorder(Theme.strokeStrong))
        .animation(.easeOut(duration: 0.12), value: selection)
    }
}

struct SettingsField: View {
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
                Icon(icon, size: 13).foregroundStyle(Theme.textTertiary)
            }
            Group {
                if secure {
                    SecureField("", text: $text, prompt: Text(placeholder).foregroundStyle(Theme.textTertiary))
                } else {
                    TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Theme.textTertiary))
                }
            }
            .textFieldStyle(.plain)
            .font(mono ? .dataMono(TypeScale.footnote) : .ui(TypeScale.body))
            .accessibilityLabel(placeholder)
            .foregroundStyle(Theme.text)
            .focused($focused)
            .onSubmit(onSubmit)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(Theme.controlShape.fill(Theme.window))
        .overlay(Theme.controlShape.strokeBorder(focused ? AnyShapeStyle(Theme.glow) : AnyShapeStyle(Theme.strokeStrong),
                                          lineWidth: focused ? 1.3 : 1))
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .onAppear { if autofocus { DispatchQueue.main.async { focused = true } } }
        .animation(.easeOut(duration: 0.14), value: focused)
    }
}

struct FieldLabel<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.ui(TypeScale.caption, .semibold)).labelCase(tracking: 1.0).foregroundStyle(Theme.textTertiary)
            content
        }
    }
}

struct ModalCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.display(17)).labelCase(tracking: 1).foregroundStyle(Theme.text)
            content
        }
        .padding(22)
        .frame(width: 440, alignment: .leading)
        .background(Theme.surface)
        .overlay(alignment: .top) { Rectangle().fill(Theme.glow).frame(height: 1.5) }
        .clipShape(Theme.panelShape)
        .overlay(Theme.panelShape.strokeBorder(Theme.strokeStrong))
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
        let configuration: Configuration
        let kind: Kind
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .labelStyle(.titleAndIcon)
                .font(.ui(TypeScale.footnote, .semibold))
                .labelCase(tracking: 0.6)
                .foregroundStyle(foreground)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(Theme.controlShape.fill(background))
                .overlay(Theme.controlShape.strokeBorder(kind == .secondary ? Theme.strokeStrong : .clear))
                .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }

        private var foreground: Color {
            switch kind {
            case .primary: Theme.window
            case .danger: .white
            case .secondary: hovering && isEnabled ? Theme.text : Theme.textSecondary
            }
        }

        private var background: AnyShapeStyle {
            switch kind {
            case .primary: AnyShapeStyle(Theme.glowDiagonal)
            case .danger: AnyShapeStyle(Theme.danger)
            case .secondary: AnyShapeStyle(hovering && isEnabled ? Theme.surfaceRaised : Theme.surface)
            }
        }
    }
}
