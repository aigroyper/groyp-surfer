import SwiftUI

// MARK: - Avatar

/// A colored circle with the profile's initials. Private windows get the eye glyph.
struct ProfileAvatar: View {
    let info: ProfileInfo?
    var isPrivate = false
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            Circle().fill(isPrivate ? Theme.surfaceRaised : (info?.color.color ?? Theme.surfaceRaised))
            if isPrivate {
                Image(systemName: "eye.slash")
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(Theme.warning)
            } else {
                Text(info?.initials ?? "?")
                    .font(.ui(size * 0.42, .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The profile name at the right end of the tab strip. Shown once there is more than one
/// profile, and always in a private window.
struct ProfileBadge: View {
    @ObservedObject var profiles: ProfileStore
    let profile: BrowserProfile
    let owner: BrowserProfile

    var body: some View {
        if profile.isPrivate {
            Text("PRIVATE")
                .spaceLabel(10, tracking: 2.4)
                .foregroundStyle(Theme.warning)
        } else if profiles.profiles.count > 1, let info = profiles.info(for: profile) {
            HStack(spacing: 6) {
                Circle().fill(info.color.color).frame(width: 7, height: 7)
                Text(info.name.uppercased())
                    .spaceLabel(10, tracking: 2.4)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            .help("Profile: \(info.name)")
        }
    }
}

// MARK: - ⋮ menu section

/// The profile row at the top of the ⋮ menu, as in Chrome: who this window belongs to, the
/// other profiles to switch to, and ways to add or manage profiles.
struct ProfileMenuSection: View {
    @ObservedObject var app: AppModel
    @ObservedObject var profiles: ProfileStore
    @ObservedObject var store: TabStore
    let close: () -> Void
    @State private var expanded = false

    private var current: ProfileInfo? { profiles.info(for: store.ownerProfile) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.12)) { expanded.toggle() } } label: {
                HStack(spacing: 10) {
                    ProfileAvatar(info: current, isPrivate: store.profile.isPrivate, size: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(current?.name ?? store.profile.label)
                            .font(.ui(TypeScale.body, .medium))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Text(store.profile.isPrivate ? "Private window" : "Local profile")
                            .font(.ui(TypeScale.caption))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 14)
                .frame(height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(MenuRowStyle())
            .accessibilityLabel("Profile: \(current?.name ?? store.profile.label)")

            if expanded {
                ForEach(profiles.profiles.filter { $0.id != store.ownerProfile || store.profile.isPrivate }) { info in
                    row(info.name, avatar: info, symbol: nil) { app.switchTo(info.id) }
                }
                row("Add Profile…", avatar: nil, symbol: "plus") {
                    profiles.composeRequested = true
                    store.showProfiles()
                }
                row("Manage Profiles", avatar: nil, symbol: "person.2") { store.showProfiles() }
            }
        }
    }

    private func row(_ title: String, avatar: ProfileInfo?, symbol: String?, action: @escaping () -> Void) -> some View {
        Button {
            close()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: action)
        } label: {
            HStack(spacing: 10) {
                if let avatar {
                    ProfileAvatar(info: avatar, size: 18)
                } else if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 18)
                }
                Text(title)
                    .font(.ui(TypeScale.body))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
            }
            .padding(.leading, 28)
            .padding(.trailing, 14)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
    }
}

// MARK: - parallax://profiles

/// Create, rename, recolor, open and delete local profiles. Nothing here signs in anywhere:
/// a profile is a name, a color and its own data on this Mac.
struct ProfilesPage: View {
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
                    .font(.display(28))
                    .textCase(.uppercase)
                    .tracking(1.2)
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 12)
                Button { startComposing() } label: {
                    Label("Add Profile", systemImage: "plus")
                        .font(.ui(TypeScale.body, .medium))
                }
                .buttonStyle(.bordered)
                .disabled(composing)
                ChromeButton(symbol: "xmark", help: "Close") { store.closeInternalPage() }
            }
            .frame(maxWidth: 860)
            .padding(.horizontal, 32)
            .padding(.top, 28)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity)
            Rectangle().fill(Theme.stroke).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Each profile keeps its own history, bookmarks, settings, downloads, cookies and site data on this Mac. Profiles have no account or password and don't sync.")
                        .font(.ui(TypeScale.callout))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if composing { composer }
                    VStack(spacing: 0) {
                        ForEach(profiles.profiles) { info in
                            ProfileRow(info: info, app: app, store: store,
                                       isCurrent: info.id == store.ownerProfile,
                                       canDelete: profiles.profiles.count > 1)
                            if info.id != profiles.profiles.last?.id {
                                Rectangle().fill(Theme.stroke).frame(height: 1)
                            }
                        }
                    }
                    .overlay(Rectangle().strokeBorder(Theme.cardStroke))
                    .background(Theme.card)
                }
                .frame(maxWidth: 860, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Theme.window)
        .onAppear(perform: takeComposeRequest)
        .onChange(of: profiles.composeRequested) { _, _ in takeComposeRequest() }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New profile").spaceLabel()
                .foregroundStyle(Theme.textTertiary)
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
        .overlay(Rectangle().strokeBorder(Theme.cardStroke))
        .background(Theme.card)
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
    @Binding var selection: ProfileColor

    var body: some View {
        HStack(spacing: 8) {
            ForEach(ProfileColor.allCases) { color in
                Button { selection = color } label: {
                    Circle().fill(color.color)
                        .frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(Theme.text, lineWidth: selection == color ? 2 : 0).padding(-3))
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
                            .font(.ui(TypeScale.callout, .medium))
                            .foregroundStyle(Theme.text)
                        if isCurrent {
                            Text("This window").spaceLabel(10)
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                }
                Text(detail)
                    .font(.ui(TypeScale.footnote))
                    .foregroundStyle(Theme.textTertiary)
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
                ChromeButton(symbol: "pencil", help: "Rename or change color", size: 26) {
                    name = info.name
                    editing = true
                    DispatchQueue.main.async { nameFocused = true }
                }
                ChromeButton(symbol: "trash", help: canDelete ? "Delete profile" : "The last profile can't be deleted",
                             isEnabled: canDelete, size: 26) { confirmDelete() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Rectangle().fill(hovering ? Theme.surfaceHover : .clear))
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
    /// parallax://profiles in its own tab.
    func showProfiles() {
        open(.profiles)
    }
}
