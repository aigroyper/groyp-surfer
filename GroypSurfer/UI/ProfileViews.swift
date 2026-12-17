import SwiftUI

// MARK: - Avatar

/// A colored circle with the profile's initials. Private windows get the eye glyph.
struct ProfileAvatar: View {
    @Environment(\.theme) private var theme
    let info: ProfileInfo?
    var isPrivate = false
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            Circle().fill(isPrivate ? theme.surfaceRaised : (info?.color.color ?? theme.surfaceRaised))
            if isPrivate {
                Icon(.eyeOff, size: size * 0.55)
                    .foregroundStyle(theme.warning)
            } else {
                Text(info?.initials ?? "?")
                    .font(theme.ui(size * 0.42, .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - ⋮ menu section

/// The first row of the ⋮ menu: who this window belongs to. Opens the profile manager.
struct ProfileMenuHeader: View {
    @Environment(\.theme) private var theme
    @ObservedObject var profiles: ProfileStore
    @ObservedObject var store: TabStore
    let close: () -> Void

    var body: some View {
        let current = profiles.info(for: store.ownerProfile)
        Button {
            close()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { store.showProfiles() }
        } label: {
            HStack(spacing: 10) {
                ProfileAvatar(info: current, isPrivate: store.profile.isPrivate, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(current?.name ?? store.profile.label)
                        .font(theme.ui(TypeScale.callout, .medium))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                    Text(store.profile.isTor ? "Private window with Tor" : store.profile.isPrivate ? "Private window" : "Local profile")
                        .font(theme.ui(TypeScale.caption))
                        .foregroundStyle(theme.textTertiary)
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, MenuRowLabel.inset - 2)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
        .accessibilityLabel("Profile: \(current?.name ?? store.profile.label)")
    }
}

/// ⋮ ▸ Profiles: switch to another profile's window, add one, or manage them.
struct ProfilesMenuList: View {
    @Environment(\.theme) private var theme
    @ObservedObject var app: AppModel
    @ObservedObject var profiles: ProfileStore
    @ObservedObject var store: TabStore
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(profiles.profiles) { info in
                let isCurrent = info.id == store.ownerProfile && !store.profile.isPrivate
                row(info.name, avatar: info, symbol: nil, checked: isCurrent) {
                    if !isCurrent { app.switchTo(info.id) }
                }
            }
            MenuDivider()
            row("Add Profile…", avatar: nil, symbol: .plus) {
                profiles.composeRequested = true
                store.showProfiles()
            }
            row("Manage Profiles", avatar: nil, symbol: .users) { store.showProfiles() }
        }
    }

    private func row(_ title: String, avatar: ProfileInfo?, symbol: Lucide?, checked: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button {
            close()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: action)
        } label: {
            HStack(spacing: 10) {
                if let avatar {
                    ProfileAvatar(info: avatar, size: 18)
                } else if let symbol {
                    Icon(symbol, size: 15)
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 18)
                }
                Text(title)
                    .font(theme.ui(TypeScale.callout))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                Spacer(minLength: 12)
                if checked {
                    Icon(.check, size: 14).foregroundStyle(theme.accentInk)
                }
            }
            .padding(.horizontal, MenuRowLabel.inset)
            .frame(height: MenuRowLabel.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
    }
}

// MARK: - groyp://profiles

/// Create, rename, recolor, open and delete local profiles. Nothing here signs in anywhere:
/// a profile is a name, a color and its own data on this Mac.
struct ProfilesPage: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var app: AppModel
    @ObservedObject var profiles: ProfileStore
    @State private var composing = false
    @State private var newName = ""
    @State private var newColor: ProfileColor = .green
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Text("Profiles")
                    .font(theme.display(28))
                    .labelCase(tracking: 1.2)
                    .foregroundStyle(theme.text)
                Spacer(minLength: 12)
                Button { startComposing() } label: {
                    Label("Add Profile", icon: .plus)
                        .font(theme.ui(TypeScale.body, .medium))
                }
                .buttonStyle(.bordered)
                .disabled(composing)
                ChromeButton(symbol: .x, help: "Close") { store.closeInternalPage() }
            }
            .frame(maxWidth: 860)
            .padding(.horizontal, 32)
            .padding(.top, 28)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity)
            Rectangle().fill(theme.stroke).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Each profile keeps its own history, bookmarks, settings, downloads, cookies and site data on this Mac. Profiles have no account or password and don't sync.")
                        .font(theme.ui(TypeScale.callout))
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if composing { composer }
                    VStack(spacing: 0) {
                        ForEach(profiles.profiles) { info in
                            ProfileRow(info: info, app: app, store: store,
                                       isCurrent: info.id == store.ownerProfile,
                                       canDelete: profiles.profiles.count > 1)
                            if info.id != profiles.profiles.last?.id {
                                Rectangle().fill(theme.stroke).frame(height: 1)
                            }
                        }
                    }
                    .background(theme.card)
                    .clipShape(theme.cardShape)
                    .overlay(theme.cardShape.strokeBorder(theme.cardStroke))
                    ToggleRow(title: "Show profile chooser on startup", isOn: $profiles.showsChooserOnStartup,
                              detail: "When you have more than one profile, Groyp Surfer asks who is using it each time it opens.")
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                        .background(theme.card)
                        .clipShape(theme.cardShape)
                        .overlay(theme.cardShape.strokeBorder(theme.cardStroke))
                }
                .frame(maxWidth: 860, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
        }
        .background(theme.window)
        .onAppear(perform: takeComposeRequest)
        .onChange(of: profiles.composeRequested) { _, _ in takeComposeRequest() }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New profile").spaceLabel()
                .foregroundStyle(theme.textTertiary)
            HStack(spacing: 12) {
                ProfileAvatar(info: ProfileInfo(id: .personal, name: newName.isEmpty ? profiles.nextDefaultName() : newName,
                                                color: newColor, created: Date()), size: 32)
                TextField(profiles.nextDefaultName(), text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .focused($nameFocused)
                    .onSubmit(create)
                    .frame(maxWidth: 320)
            }
            ColorPicker(selection: $newColor)
            HStack(spacing: 8) {
                Button("Create and Open Window", action: create)
                    .keyboardShortcut(.defaultAction)
                Button("Cancel") { composing = false }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .background(theme.card)
        .clipShape(theme.cardShape)
        .overlay(theme.cardShape.strokeBorder(theme.cardStroke))
    }

    private func takeComposeRequest() {
        guard profiles.composeRequested else { return }
        profiles.composeRequested = false
        startComposing()
    }

    private func startComposing() {
        newName = ""
        let used = Set(profiles.profiles.map(\.color))
        newColor = ProfileColor.allCases.first { !used.contains($0) && $0 != .gray } ?? .green
        composing = true
        DispatchQueue.main.async { nameFocused = true }
    }

    private func create() {
        app.createProfile(name: newName, color: newColor)
        composing = false
    }
}

private struct ColorPicker: View {
    @Environment(\.theme) private var theme
    @Binding var selection: ProfileColor

    var body: some View {
        HStack(spacing: 8) {
            ForEach(ProfileColor.allCases) { color in
                Button { selection = color } label: {
                    Circle().fill(color.color)
                        .frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(theme.text, lineWidth: selection == color ? 2 : 0).padding(-3))
                }
                .buttonStyle(.plain)
                .help(color.name)
                .accessibilityLabel(color.name)
                .accessibilityAddTraits(selection == color ? .isSelected : [])
            }
        }
        .padding(.leading, 3)
    }
}

private struct ProfileRow: View {
    @Environment(\.theme) private var theme
    let info: ProfileInfo
    @ObservedObject var app: AppModel
    let store: TabStore
    let isCurrent: Bool
    let canDelete: Bool
    @State private var editing = false
    @State private var name = ""
    @State private var hovering = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        HStack(spacing: 14) {
            ProfileAvatar(info: info, size: 32)
            VStack(alignment: .leading, spacing: 4) {
                if editing {
                    TextField("Name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .focused($nameFocused)
                        .frame(maxWidth: 280)
                        .onSubmit(commit)
                        .onExitCommand { editing = false }
                } else {
                    HStack(spacing: 8) {
                        Text(info.name)
                            .font(theme.ui(TypeScale.callout, .medium))
                            .foregroundStyle(theme.text)
                        if isCurrent {
                            Text("This window").spaceLabel(10)
                                .foregroundStyle(theme.textTertiary)
                        }
                    }
                }
                Text(detail)
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textTertiary)
                if editing {
                    ColorPicker(selection: Binding(get: { info.color },
                                                   set: { app.recolorProfile(info.id, to: $0) }))
                        .padding(.top, 4)
                }
            }
            Spacer(minLength: 8)
            if editing {
                Button("Done", action: commit)
            } else {
                Button("Open") { app.switchTo(info.id) }
                ChromeButton(symbol: .pencil, help: "Rename or change color", size: 26) {
                    name = info.name
                    editing = true
                    DispatchQueue.main.async { nameFocused = true }
                }
                ChromeButton(symbol: .trash, help: canDelete ? "Delete profile" : "The last profile can't be deleted",
                             isEnabled: canDelete, size: 26) { confirmDelete() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(theme.controlShape.fill(hovering ? theme.surfaceHover : .clear))
        .onHover { hovering = $0 }
    }

    private var detail: String {
        let windows = app.windowCount(of: info.id)
        return switch windows {
        case 0: "No open windows"
        case 1: "1 open window"
        default: "\(windows) open windows"
        }
    }

    private func commit() {
        app.renameProfile(info.id, to: name)
        editing = false
    }

    private func confirmDelete() {
        let windows = app.windowCount(of: info.id)
        let closing = windows == 0 ? "" : " Its \(windows == 1 ? "window" : "\(windows) windows") will close."
        store.prompter.confirm(
            title: "Delete “\(info.name)”?",
            message: "This erases the profile's history, bookmarks, settings, downloads list, cookies and site data from this Mac. It can't be undone.\(closing)",
            confirmTitle: "Delete", cancelTitle: "Cancel", style: .critical
        ) { ok in
            if ok { app.deleteProfile(info.id) }
        }
    }
}

extension TabStore {
    /// groyp://profiles in its own tab.
    func showProfiles() {
        open(.profiles)
    }
}
