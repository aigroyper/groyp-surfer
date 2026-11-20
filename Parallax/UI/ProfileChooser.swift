import SwiftUI
import AppKit

/// Chrome's profile picker: shown in the launch window when there is more than one profile and
/// "Show on startup" is on. Picking a profile turns this window into that profile's browser
/// window and reopens only that profile's tabs from last time.
struct ProfileChooser: View {
    @Environment(\.theme) private var theme
    @ObservedObject var profiles: ProfileStore
    /// Called with the picked profile, or `.private` for a private window.
    let pick: (BrowserProfile) -> Void
    @State private var composing = false
    @State private var newName = ""
    @State private var newColor: ProfileColor = .green
    @FocusState private var nameFocused: Bool

    private let columns = [GridItem(.adaptive(minimum: 148, maximum: 148), spacing: 16)]

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 36)
            VStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                Text("Who's using Parallax?")
                    .font(theme.display(26))
                    .foregroundStyle(theme.text)
                Text("Each profile keeps its own history, bookmarks, settings, cookies and site data.")
                    .font(theme.ui(TypeScale.callout))
                    .foregroundStyle(theme.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 32)
            Spacer(minLength: 28)
            if composing {
                composer
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(profiles.profiles) { info in
                            ProfileChooserCard(title: info.name, help: "Open \(info.name)") {
                                ProfileAvatar(info: info, size: 64)
                            } action: { pick(info.id) }
                        }
                        ProfileChooserCard(title: "Add", help: "Add a profile", dashed: true) {
                            ZStack {
                                Circle().fill(theme.surfaceRaised)
                                Icon(.plus, size: 26).foregroundStyle(theme.textSecondary)
                            }
                            .frame(width: 64, height: 64)
                        } action: { startComposing() }
                    }
                    .frame(maxWidth: 4 * 148 + 3 * 16)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                }
                .frame(maxHeight: 420)
            }
            Spacer(minLength: 28)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.window)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button { pick(.private) } label: {
                Label("Open Private Window", icon: .eyeOff)
                    .font(theme.ui(TypeScale.body))
            }
            .buttonStyle(.bordered)
            .help("A window that keeps no history and forgets its cookies when it closes")
            Spacer(minLength: 12)
            Toggle("Show on startup", isOn: $profiles.showsChooserOnStartup)
                .toggleStyle(.checkbox)
                .font(theme.ui(TypeScale.body))
                .foregroundStyle(theme.textSecondary)
                .help("Turn off to open the first profile right away. You can turn it back on in Manage Profiles.")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .overlay(alignment: .top) { Rectangle().fill(theme.stroke).frame(height: 1) }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New profile").spaceLabel()
                .foregroundStyle(theme.textTertiary)
            HStack(spacing: 12) {
                ProfileAvatar(info: ProfileInfo(id: .personal, name: newName.isEmpty ? profiles.nextDefaultName() : newName,
                                                color: newColor, created: Date()), size: 40)
                TextField(profiles.nextDefaultName(), text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .focused($nameFocused)
                    .onSubmit(create)
            }
            HStack(spacing: 8) {
                ForEach(ProfileColor.allCases) { color in
                    Button { newColor = color } label: {
                        Circle().fill(color.color)
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(theme.text, lineWidth: newColor == color ? 2 : 0).padding(-3))
                    }
                    .buttonStyle(.plain)
                    .help(color.name)
                    .accessibilityLabel(color.name)
                    .accessibilityAddTraits(newColor == color ? .isSelected : [])
                }
            }
            .padding(.leading, 3)
            HStack(spacing: 8) {
                Button("Create and Open", action: create)
                    .keyboardShortcut(.defaultAction)
                Button("Cancel") { composing = false }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.top, 2)
        }
        .padding(18)
        .frame(width: 380)
        .background(theme.card)
        .clipShape(theme.cardShape)
        .overlay(theme.cardShape.strokeBorder(theme.cardStroke))
    }

    private func startComposing() {
        newName = ""
        let used = Set(profiles.profiles.map(\.color))
        newColor = ProfileColor.allCases.first { !used.contains($0) && $0 != .gray } ?? .green
        composing = true
        DispatchQueue.main.async { nameFocused = true }
    }

    private func create() {
        let info = profiles.create(name: newName, color: newColor)
        composing = false
        pick(info.id)
    }
}

/// One tile in the chooser: an avatar over a name. Hover lifts it with the theme's accent.
private struct ProfileChooserCard<Avatar: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    let help: String
    var dashed = false
    @ViewBuilder let avatar: () -> Avatar
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 12) {
                avatar()
                Text(title)
                    .font(theme.ui(TypeScale.callout, .medium))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: 148, height: 156)
            .background(theme.cardShape.fill(hovering ? theme.surfaceHover : theme.card))
            .overlay(
                theme.cardShape.strokeBorder(hovering ? theme.accentInk : theme.cardStroke,
                                             style: StrokeStyle(lineWidth: hovering ? 1.5 : 1, dash: dashed && !hovering ? [4, 3] : []))
            )
            .contentShape(theme.cardShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Gives the launch window a compact, centered size while it shows the chooser. The browser
/// window that replaces it sizes itself again when it attaches (see `WindowSizing.place`).
struct ChooserWindowSizing: NSViewRepresentable {
    static let size = NSSize(width: 860, height: 620)

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        guard !context.coordinator.done else { return }
        let theme = context.environment.theme
        DispatchQueue.main.async {
            guard let window = view.window, !context.coordinator.done else { return }
            context.coordinator.done = true
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            window.tabbingMode = .disallowed
            window.title = "Choose a Profile"
            window.backgroundColor = theme.nsColor(.window)
            if let screen = window.screen ?? NSScreen.main {
                let visible = screen.visibleFrame
                let frame = NSRect(x: (visible.midX - Self.size.width / 2).rounded(),
                                   y: (visible.midY - Self.size.height / 2).rounded(),
                                   width: Self.size.width, height: Self.size.height)
                window.setFrame(frame, display: true)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var done = false }
}
