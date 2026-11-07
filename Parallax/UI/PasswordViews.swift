import SwiftUI

// MARK: - Save / update prompt

/// Chrome-style "Save password?" card, top-right of the page.
struct SavePromptView: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    let prompt: SavePrompt
    @State private var username = ""
    @State private var reveal = false

    private var isUpdate: Bool { prompt.updating != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "key.fill").foregroundStyle(Theme.glowDiagonal)
                Text(isUpdate ? "Update password?" : "Save password?")
                    .font(.display(14)).textCase(.uppercase).tracking(0.6)
                    .foregroundStyle(Theme.text)
                Spacer()
                ChromeButton(symbol: "xmark", help: "Not now", size: 22) { tab.savePrompt = nil }
            }
            Text(prompt.candidate.site)
                .font(.dataMono(11.5)).foregroundStyle(Theme.textSecondary)

            VStack(spacing: 6) {
                row(label: "Username") {
                    TextField("No username", text: $username)
                        .textFieldStyle(.plain)
                        .font(.ui(12.5))
                        .foregroundStyle(Theme.text)
                        .disabled(isUpdate)
                }
                row(label: "Password") {
                    HStack {
                        Text(reveal ? prompt.candidate.password : String(repeating: "•", count: min(prompt.candidate.password.count, 16)))
                            .font(.dataMono(12)).foregroundStyle(Theme.text)
                            .lineLimit(1).truncationMode(.tail)
                            .textSelection(.disabled)
                        Spacer()
                        Button { reveal.toggle() } label: {
                            Image(systemName: reveal ? "eye.slash" : "eye")
                                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .help(reveal ? "Hide password" : "Show password")
                    }
                }
            }

            HStack(spacing: 8) {
                if isUpdate {
                    Button("Not now") { tab.savePrompt = nil }
                        .buttonStyle(PillButtonStyle(prominent: false))
                } else {
                    Button("Never") { store.neverSavePrompt(on: tab) }
                        .buttonStyle(PillButtonStyle(prominent: false))
                        .help("Never offer to save passwords for \(prompt.candidate.site)")
                }
                Spacer()
                Button(isUpdate ? "Update" : "Save") { store.acceptSavePrompt(on: tab, username: username) }
                    .buttonStyle(PillButtonStyle(prominent: true))
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(Rectangle().fill(Theme.surfaceRaised))
        .overlay(Rectangle().strokeBorder(Theme.strokeStrong))
        .shadow(color: .black.opacity(0.45), radius: 18, y: 6)
        .onAppear { username = prompt.candidate.username }
        .onChange(of: prompt.id) { _, _ in username = prompt.candidate.username; reveal = false }
    }

    private func row<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.ui(11)).foregroundStyle(Theme.textTertiary).frame(width: 64, alignment: .leading)
            content()
        }
        .padding(.horizontal, 10).frame(height: 30)
        .background(Rectangle().fill(Theme.surface))
        .overlay(Rectangle().strokeBorder(Theme.stroke))
    }
}

// MARK: - Autofill dropdown

/// Native list of saved logins under the focused field. The page never sees it.
struct AutofillDropdown: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    let menu: AutofillMenu
    @Environment(\.openSettings) private var openSettings
    @State private var hovered: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(menu.logins.prefix(6)) { login in
                Button { store.passwordBridge.fill(login, into: tab) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "key.fill").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(login.username.isEmpty ? "(no username)" : login.username)
                                .font(.ui(12.5, .medium)).foregroundStyle(Theme.text).lineLimit(1)
                            Text("••••••••  ·  \(login.site)")
                                .font(.dataMono(10.5)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(hovered == login.id ? Theme.surfaceHover : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? login.id : (hovered == login.id ? nil : hovered) }
            }
            Rectangle().fill(Theme.stroke).frame(height: 1)
            Button {
                tab.autofill = nil
                SettingsTab.select(.passwords)
                openSettings()
            } label: {
                Text("Manage Passwords…").font(.ui(11.5)).foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: max(240, min(menu.fieldRect.width, 380)))
        .background(Rectangle().fill(Theme.surfaceRaised))
        .overlay(Rectangle().strokeBorder(Theme.strokeStrong))
        .shadow(color: .black.opacity(0.4), radius: 14, y: 5)
        .environment(\.colorScheme, .dark)
    }
}

/// Places the dropdown just under the field, flipping above it near the bottom edge.
struct AutofillLayer: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab

    var body: some View {
        GeometryReader { geo in
            if let menu = tab.autofill {
                let rowHeight: CGFloat = 44
                let height = CGFloat(min(menu.logins.count, 6)) * rowHeight + 32
                let r = menu.fieldRect
                let below = r.maxY + 4 + height <= geo.size.height
                let y = below ? r.maxY + 4 : max(0, r.minY - 4 - height)
                let width = max(240, min(r.width, 380))
                let x = min(max(0, r.minX), max(0, geo.size.width - width))
                AutofillDropdown(store: store, tab: tab, menu: menu)
                    .offset(x: x, y: y)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.1), value: tab.autofill)
    }
}

// MARK: - Key button

/// Toolbar key: saved logins for this site, Apple Passwords helpers, and Settings.
struct PasswordsButton: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @ObservedObject var passwords: PasswordStore
    @Environment(\.openSettings) private var openSettings
    @State private var hovering = false

    var body: some View {
        // Only pages with a login form touch the vault (so browsing never unlocks the keychain).
        let saved = tab.hasLoginForm ? store.savedLoginsForSelectedSite : []
        Menu {
            if !saved.isEmpty {
                Section("Fill Saved Login") {
                    ForEach(saved) { login in
                        Button(login.username.isEmpty ? "(no username)" : login.username) { store.fillSaved(login) }
                    }
                }
            }
            Section("Apple Passwords") {
                Button("Open Passwords for This Site  ⌥⇧⌘P") { store.openPasswords() }
                Button("Fill Field from Clipboard  ⌥⌘P") { store.fillFromClipboard() }
            }
            Divider()
            Button("Manage Saved Passwords…") {
                SettingsTab.select(.passwords)
                openSettings()
            }
        } label: {
            Image(systemName: (tab.hasLoginForm || !saved.isEmpty) ? "key.fill" : "key")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(hovering ? Theme.text : Theme.textSecondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 28, height: 28)
        .background(Rectangle().fill(hovering ? Theme.surfaceRaised : .clear))
        .overlay(alignment: .topTrailing) {
            if !saved.isEmpty || tab.hasLoginForm {
                Rectangle().fill(saved.isEmpty ? Theme.glowCyan : Theme.success).frame(width: 5, height: 5)
                    .shadow(color: saved.isEmpty ? Theme.glowCyan : Theme.success, radius: 3)
                    .offset(x: -4, y: 4)
                    .allowsHitTesting(false)
            }
        }
        .onHover { hovering = $0 }
        .help(saved.isEmpty ? "Passwords" : "Passwords: \(saved.count) saved for this site")
    }
}
