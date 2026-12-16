import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Settings ▸ Autofill ▸ Passwords: the profile's saved logins, kept in an encrypted file whose
/// key is in the macOS keychain (`SafeStorage`).
/// Showing, copying, editing and exporting a password asks for Touch ID or the Mac's password.
struct PasswordSettings: View {
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings

    var body: some View {
        if store.passwordWindow == .normal, let passwords = store.passwordStore {
            SavedPasswordsCards(store: store, settings: settings, passwords: passwords)
        } else {
            SettingsCard(title: "Passwords",
                         footer: store.passwordWindow == .tor
                            ? "Tor windows never save or fill passwords, so a login can’t tie this window to you."
                            : "Private windows never save passwords. They fill a saved one only when you choose it from a field’s right-click menu or with ⌥⌘P.") {
                EmptyRow(text: "Manage saved passwords from a regular window")
            }
        }
    }
}

private struct SavedPasswordsCards: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var passwords: PasswordStore
    @ObservedObject private var unlock = PasswordUnlock.shared
    @State private var query = ""
    /// Passwords shown in the list, read after an unlock. Dropped when the unlock ends.
    @State private var shown: [UUID: String] = [:]
    @State private var editing: SavedLogin?
    @State private var draftUsername = ""
    @State private var draftPassword = ""

    static let footer = "Click a username or password field to fill a saved login, or use the field’s right-click menu or ⌥⌘P. Showing, copying, editing or exporting a password asks for Touch ID or your Mac’s password. To bring passwords over from Apple’s Passwords app, choose File ▸ Export All Passwords there, then import that CSV file here."

    private var filtered: [SavedLogin] {
        let sorted = passwords.logins.sorted {
            $0.displayHost == $1.displayHost ? $0.username < $1.username : $0.displayHost < $1.displayHost
        }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return sorted }
        return sorted.filter { $0.displayHost.lowercased().contains(q) || $0.username.lowercased().contains(q) }
    }

    var body: some View {
        SettingsCard(title: "Passwords", footer: Self.footer) {
            ToggleRow(title: "Offer to save passwords", isOn: $settings.offerToSavePasswords,
                      detail: "After you sign in, ask whether to save the password. Saved encrypted on this Mac, with the key in the macOS keychain, for this profile only.")
            RowDivider()
            HStack(spacing: 10) {
                SettingsField(placeholder: "Search passwords", text: $query, icon: .search)
                Button("Import…") { importCSV() }.buttonStyle(SettingsButtonStyle())
                    .disabled(passwords.lock != nil)
                Button("Export…") { exportCSV() }.buttonStyle(SettingsButtonStyle())
                    .disabled(passwords.logins.isEmpty)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            if let error = passwords.lastError {
                Text(error).font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.danger)
                    .padding(.horizontal, 16).padding(.bottom, 10)
            }
            if let lock = passwords.lock {
                HStack(spacing: 8) {
                    Spacer()
                    if lock == .missingKey {
                        Button("Set Aside and Start Over…") { startOver() }.buttonStyle(SettingsButtonStyle())
                    }
                    Button("Try Again") { PasswordStore.retryLocked() }.buttonStyle(SettingsButtonStyle(kind: .primary))
                }
                .padding(.horizontal, 16).padding(.bottom, 12)
            }
            RowDivider()
            if filtered.isEmpty {
                EmptyRow(text: passwords.logins.isEmpty ? "No saved passwords" : "No passwords match")
            }
            ForEach(filtered) { login in
                if editing?.id == login.id {
                    editor(login)
                } else {
                    row(login)
                }
                if login.id != filtered.last?.id { RowDivider() }
            }
        }
        .onChange(of: unlock.unlockedUntil) { _, until in if until == nil { lockAll() } }
        .onDisappear { lockAll() }
        SettingsCard(title: "Never saved",
                     footer: "Sites where you chose “Never for This Site”. Remove one to be asked again.") {
            if settings.passwordNeverSave.isEmpty {
                EmptyRow(text: "No sites")
            }
            ForEach(settings.passwordNeverSave, id: \.self) { origin in
                SettingsRow(title: LoginOrigin(origin)?.displayHost ?? origin, detail: origin) {
                    Button("Remove") { settings.allowSavingPasswords(on: origin) }.buttonStyle(SettingsButtonStyle())
                }
                if origin != settings.passwordNeverSave.last { RowDivider() }
            }
        }
    }

    private func row(_ login: SavedLogin) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(login.displayHost).font(theme.ui(TypeScale.callout)).foregroundStyle(theme.text).lineLimit(1)
                Text(login.username.isEmpty ? "(no username)" : login.username)
                    .font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textTertiary).lineLimit(1)
            }
            .frame(minWidth: 160, alignment: .leading)
            Spacer(minLength: 8)
            Text(shown[login.id] ?? "••••••••")
                .font(theme.dataMono(TypeScale.footnote))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 180, alignment: .trailing)
                .textSelection(.enabled)
            HStack(spacing: 2) {
                ChromeButton(symbol: shown[login.id] == nil ? .eye : .eyeOff,
                             help: shown[login.id] == nil ? "Show password" : "Hide password", size: 26) { toggleReveal(login) }
                ChromeButton(symbol: .copy, help: "Copy password", size: 26) { copy(login) }
                ChromeButton(symbol: .pencil, help: "Edit", size: 26) { edit(login) }
                ChromeButton(symbol: .trash, help: "Delete", size: 26) { delete(login) }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func editor(_ login: SavedLogin) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(login.displayHost).font(theme.ui(TypeScale.callout, .semibold)).foregroundStyle(theme.text)
            HStack(spacing: 10) {
                SettingsField(placeholder: "Username", text: $draftUsername)
                SettingsField(placeholder: "Password", text: $draftPassword, mono: true)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { editing = nil; draftPassword = "" }.buttonStyle(SettingsButtonStyle())
                Button("Save") { saveEdit(login) }
                    .buttonStyle(SettingsButtonStyle(kind: .primary))
                    .disabled(draftPassword.isEmpty)
            }
        }
        .padding(16)
    }

    // MARK: Actions behind Touch ID

    private func toggleReveal(_ login: SavedLogin) {
        if shown[login.id] != nil { shown[login.id] = nil; return }
        unlock.unlock(reason: "show a saved password") { ok in
            guard ok, let password = passwords.password(for: login) else { return }
            shown[login.id] = password
        }
    }

    private func copy(_ login: SavedLogin) {
        unlock.unlock(reason: "copy a saved password") { ok in
            guard ok, let password = passwords.password(for: login) else { return }
            SensitiveClipboard.copy(password, clearAfter: PasswordAssist.clipboardClearDelay)
            store.post(Notice(text: "Password copied. The clipboard clears in \(Int(PasswordAssist.clipboardClearDelay)) s.",
                              symbol: .copy, kind: .success))
        }
    }

    private func edit(_ login: SavedLogin) {
        unlock.unlock(reason: "edit a saved password") { ok in
            guard ok, let password = passwords.password(for: login) else { return }
            draftUsername = login.username
            draftPassword = password
            editing = login
        }
    }

    private func saveEdit(_ login: SavedLogin) {
        let name = draftUsername.trimmingCharacters(in: .whitespaces)
        guard !draftPassword.isEmpty, unlock.isUnlocked() else { editing = nil; return }
        if passwords.update(login, username: name, password: draftPassword) {
            if shown[login.id] != nil { shown[login.id] = draftPassword }
        }
        editing = nil
        draftPassword = ""
    }

    private func delete(_ login: SavedLogin) {
        let alert = NSAlert()
        alert.messageText = "Delete the saved password for \(login.displayHost)?"
        alert.informativeText = login.username.isEmpty ? "This can’t be undone." : "Username: \(login.username). This can’t be undone."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            passwords.delete(login)
            shown[login.id] = nil
        }
        if let window = store.window { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
    }

    /// The key is gone: keep the old encrypted files under new names and save new passwords with a new key.
    private func startOver() {
        let alert = NSAlert()
        alert.messageText = "Set aside the saved passwords and start over?"
        alert.informativeText = "Their key is missing from the keychain, so they can’t be opened. The encrypted files are kept in the app’s folder under new names (nothing is deleted), and new passwords are saved with a new key. If the keychain item comes back, choose Try Again instead."
        alert.addButton(withTitle: "Set Aside")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            let moved = passwords.startOver()
            _ = passwords.takeNotice()
            store.post(Notice(text: moved.isEmpty ? "Nothing to set aside." : "Set aside \(moved.count) encrypted file\(moved.count == 1 ? "" : "s"). New passwords use a new key.",
                              symbol: .keyRound, kind: .success))
        }
        if let window = store.window { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
    }

    private func lockAll() {
        shown = [:]
        editing = nil
        draftPassword = ""
    }

    // MARK: Import and export

    private func importCSV() {
        let panel = NSOpenPanel()
        panel.title = "Import Passwords"
        panel.message = "Choose a passwords CSV file exported from Chrome, Safari or Apple’s Passwords app, Firefox, Bitwarden or 1Password."
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.allowsMultipleSelection = false
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            guard let data = try? Data(contentsOf: url),
                  let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                store.post(Notice(text: "That file couldn’t be read.", symbol: .key, kind: .error)); return
            }
            switch PasswordCSV.parse(text) {
            case .failure(let error):
                store.post(Notice(text: error.message, symbol: .key, kind: .error))
            case .success(let rows):
                let summary = passwords.importRows(rows)
                store.post(Notice(text: summary.message, symbol: .keyRound, kind: .success))
            }
        }
        if let window = store.window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    private func exportCSV() {
        unlock.unlock(reason: "export your saved passwords") { ok in
            guard ok else { return }
            let alert = NSAlert()
            alert.messageText = "Export passwords?"
            alert.informativeText = "The file is not encrypted. Anyone who can open it can read every password in it. Keep it somewhere safe, and delete it once you have imported it elsewhere."
            alert.addButton(withTitle: "Export…")
            alert.addButton(withTitle: "Cancel")
            alert.alertStyle = .warning
            let confirmed: (NSApplication.ModalResponse) -> Void = { response in
                guard response == .alertFirstButtonReturn else { return }
                DispatchQueue.main.async { saveExport() }
            }
            if let window = store.window { alert.beginSheetModal(for: window, completionHandler: confirmed) } else { confirmed(alert.runModal()) }
        }
    }

    private func saveExport() {
        let panel = NSSavePanel()
        panel.title = "Export Passwords"
        panel.nameFieldStringValue = "Passwords.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url, unlock.isUnlocked() else { return }
            let text = PasswordCSV.export(passwords.exportRows())
            do {
                try Data(text.utf8).write(to: url, options: [.atomic])
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                store.post(Notice(text: "Exported \(passwords.logins.count) passwords. The file isn’t encrypted.",
                                  symbol: .keyRound, kind: .success))
            } catch {
                store.post(Notice(text: "The file couldn’t be saved: \(error.localizedDescription)", symbol: .key, kind: .error))
            }
        }
        if let window = store.window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }
}
