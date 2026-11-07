import SwiftUI
import UniformTypeIdentifiers

enum SettingsTab: String {
    case general, newTab, passwords
    static let storageKey = "settings.selectedTab"
    /// Lets other views open Settings on a specific tab.
    static func select(_ tab: SettingsTab) { UserDefaults.standard.set(tab.rawValue, forKey: storageKey) }
}

/// Parallax ▸ Settings… (⌘,)
struct SettingsView: View {
    @ObservedObject var store: TabStore
    @AppStorage(SettingsTab.storageKey) private var selection = SettingsTab.general.rawValue

    var body: some View {
        TabView(selection: $selection) {
            GeneralSettings(settings: store.settings)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general.rawValue)
            NewTabSettings(settings: store.settings)
                .tabItem { Label("New Tab", systemImage: "square.grid.2x2") }
                .tag(SettingsTab.newTab.rawValue)
            PasswordSettings(settings: store.settings, passwords: store.passwords)
                .tabItem { Label("Passwords", systemImage: "key") }
                .tag(SettingsTab.passwords.rawValue)
        }
        .frame(width: 680)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @ObservedObject var settings: BrowserSettings

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $settings.appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Changes Parallax’s tabs, toolbar and new-tab page. Websites choose their own colors.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Reopen tabs from last time on launch", isOn: $settings.restoreTabsOnLaunch)
            } footer: {
                Text("Only tab addresses are kept, never page contents or form data. Takes effect on next launch.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 260)
    }
}

// MARK: - New Tab

private struct NewTabSettings: View {
    @ObservedObject var settings: BrowserSettings
    @State private var newTitle = ""
    @State private var newAddress = ""
    @State private var addFailed = false

    private var atLimit: Bool { settings.startShortcuts.count >= StartShortcut.maxCount }

    var body: some View {
        Form {
            Section {
                Toggle("Show “Ask Grok” prompt", isOn: $settings.showGrokPrompt)
            } footer: {
                Text("A text box on the new-tab page that opens your question on grok.com.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section {
                if settings.startShortcuts.isEmpty {
                    Text("No shortcuts. Add one below.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 6)
                }
                ForEach(Array(settings.startShortcuts.enumerated()), id: \.element.id) { index, s in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title)
                            Text(s.url.absoluteString).font(.system(.callout, design: .monospaced))
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button { settings.moveShortcut(id: s.id, by: -1) } label: { Image(systemName: "chevron.up") }
                            .buttonStyle(.borderless).disabled(index == 0).help("Move left")
                        Button { settings.moveShortcut(id: s.id, by: 1) } label: { Image(systemName: "chevron.down") }
                            .buttonStyle(.borderless).disabled(index == settings.startShortcuts.count - 1).help("Move right")
                        Button { settings.removeShortcut(id: s.id) } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                        }
                        .buttonStyle(.borderless).help("Remove \(s.title)")
                    }
                }
            } header: {
                Text("Shortcuts (\(settings.startShortcuts.count) of \(StartShortcut.maxCount))")
            }

            Section {
                HStack {
                    TextField("Name", text: $newTitle, prompt: Text("Name (optional)"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 160)
                    TextField("Address", text: $newAddress, prompt: Text("example.com"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(atLimit || newAddress.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if addFailed {
                    Text("Enter a web address like example.com or https://example.com.")
                        .font(.footnote).foregroundStyle(.red)
                } else if atLimit {
                    Text("You’ve reached the limit of \(StartShortcut.maxCount) shortcuts.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Restore Default Shortcuts") { settings.restoreDefaultShortcuts() }
                        .disabled(settings.startShortcuts == StartShortcut.defaults)
                }
            } header: {
                Text("Add a Shortcut")
            }
        }
        .formStyle(.grouped)
        .frame(height: 520)
        .onChange(of: newAddress) { addFailed = false }
    }

    private func add() {
        guard !atLimit else { return }
        if settings.addShortcut(title: newTitle, address: newAddress) {
            newTitle = ""; newAddress = ""; addFailed = false
        } else {
            addFailed = true
        }
    }
}

// MARK: - Passwords

private struct PasswordSettings: View {
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var passwords: PasswordStore

    @State private var search = ""
    @State private var revealed: Set<UUID> = []
    @State private var editing: LoginEditor.Mode?
    @State private var importing = false
    @State private var alert: SettingsAlert?
    @State private var confirmDelete: SavedLogin?

    private var filtered: [SavedLogin] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let all = passwords.allLogins
        guard !q.isEmpty else { return all }
        return all.filter { $0.site.lowercased().contains(q) || $0.username.lowercased().contains(q) }
    }

    var body: some View {
        Form {
            if let err = passwords.loadError {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Button("Try Again") { passwords.retryLoad() }
                }
            }

            Section {
                Toggle("Offer to save passwords", isOn: $settings.offerToSavePasswords)
                Toggle("Suggest saved logins when you click a login field", isOn: $settings.suggestSavedLogins)
                Toggle("Require Touch ID or your Mac password to fill", isOn: $settings.requireAuthToFill)
            } footer: {
                Text("Passwords are encrypted (AES-256) on this Mac. The key is in your login keychain. Nothing is synced or sent anywhere. Parallax only saves and fills on HTTPS pages (and localhost). Revealing or copying a password always asks for Touch ID or your password.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    TextField("Search sites and usernames", text: $search)
                        .textFieldStyle(.roundedBorder)
                    Button { editing = .add } label: { Label("Add", systemImage: "plus") }
                    Button { importing = true } label: { Label("Import…", systemImage: "square.and.arrow.down") }
                        .help("Import a CSV exported from Apple Passwords, Chrome, Firefox, Edge or Bitwarden")
                }
                if filtered.isEmpty {
                    Text(passwords.allLogins.isEmpty ? "No saved passwords yet. Sign in to a site and choose Save, or import a CSV."
                                                     : "No matches.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 8)
                } else {
                    ForEach(filtered) { login in row(login) }
                }
            } header: {
                Text("Saved Passwords (\(passwords.allLogins.count))")
            }

            if !passwords.contents.neverSave.isEmpty {
                Section("Never Saved") {
                    ForEach(passwords.contents.neverSave, id: \.self) { site in
                        HStack {
                            Text(site).font(.system(.body, design: .monospaced))
                            Spacer()
                            Button("Remove") { passwords.removeNeverSave(site: site) }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: 560)
        .onAppear { passwords.ensureLoaded() }
        .onDisappear { revealed.removeAll() }
        .sheet(item: $editing) { mode in
            LoginEditor(mode: mode, passwords: passwords) { editing = nil }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            handleImport(result)
        }
        .alert(item: $alert) { a in Alert(title: Text(a.title), message: Text(a.message)) }
        .confirmationDialog("Delete this password?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            presenting: confirmDelete) { login in
            Button("Delete", role: .destructive) { passwords.delete([login.id]) }
        } message: { login in
            Text("\(login.username.isEmpty ? "(no username)" : login.username) on \(login.site)")
        }
    }

    private func row(_ login: SavedLogin) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(login.site).font(.system(.body, design: .monospaced))
                Text(login.username.isEmpty ? "(no username)" : login.username)
                    .foregroundStyle(.secondary).font(.callout)
            }
            .frame(minWidth: 200, alignment: .leading)
            Spacer()
            Text(revealed.contains(login.id) ? login.password : "••••••••")
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(1)
                .frame(maxWidth: 180, alignment: .trailing)
            Button {
                if revealed.contains(login.id) { revealed.remove(login.id) }
                else { OwnerAuth.authenticate(reason: "show the password for \(login.site)") { if $0 { revealed.insert(login.id) } } }
            } label: { Image(systemName: revealed.contains(login.id) ? "eye.slash" : "eye") }
                .buttonStyle(.borderless).help(revealed.contains(login.id) ? "Hide" : "Show password")
            Menu {
                Button("Copy Username") { SensitiveClipboard.copy(login.username, clearAfter: nil) }
                Button("Copy Password") {
                    OwnerAuth.authenticate(reason: "copy the password for \(login.site)") {
                        if $0 { SensitiveClipboard.copy(login.password, clearAfter: PasswordAssist.clipboardClearDelay) }
                    }
                }
                Divider()
                Button("Edit…") {
                    OwnerAuth.authenticate(reason: "edit the password for \(login.site)") { if $0 { editing = .edit(login) } }
                }
                Button("Delete…", role: .destructive) { confirmDelete = login }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
    }

    private func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let e):
            alert = SettingsAlert(title: "Import failed", message: e.localizedDescription)
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let text = try String(contentsOf: url, encoding: .utf8)
                let r = try passwords.importCSV(text)
                alert = SettingsAlert(
                    title: "Imported passwords",
                    message: "\(r.added) added, \(r.updated) updated, \(r.unchanged) already saved, \(r.skipped) skipped (no password, or not an HTTPS site).\n\nThe CSV file isn’t encrypted. Delete it (and empty the Trash) now that it’s imported.")
            } catch {
                alert = SettingsAlert(title: "Import failed", message: error.localizedDescription)
            }
        }
    }
}

private struct SettingsAlert: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

// MARK: - Add / edit sheet

private struct LoginEditor: View {
    enum Mode: Identifiable {
        case add, edit(SavedLogin)
        var id: String { if case .edit(let l) = self { return l.id.uuidString } else { return "add" } }
    }

    let mode: Mode
    @ObservedObject var passwords: PasswordStore
    let done: () -> Void

    @State private var site = ""
    @State private var username = ""
    @State private var password = ""
    @State private var showPassword = false

    private var existing: SavedLogin? { if case .edit(let l) = mode { return l } else { return nil } }
    private var siteKey: String? {
        if let existing { return existing.site }
        let raw = site.trimmingCharacters(in: .whitespaces)
        return LoginSite.key(for: URL(string: raw.contains("://") ? raw : "https://\(raw)"))
    }
    private var canSave: Bool { siteKey != nil && !password.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existing == nil ? "Add Password" : "Edit Password").font(.headline)
            Form {
                if let existing {
                    LabeledContent("Website", value: existing.site)
                } else {
                    TextField("Website", text: $site, prompt: Text("example.com"))
                    if !site.isEmpty && siteKey == nil {
                        Text("Enter an HTTPS website (or localhost).").font(.footnote).foregroundStyle(.red)
                    }
                }
                TextField("Username", text: $username)
                HStack {
                    if showPassword { TextField("Password", text: $password) }
                    else { SecureField("Password", text: $password) }
                    Button { showPassword.toggle() } label: { Image(systemName: showPassword ? "eye.slash" : "eye") }
                        .buttonStyle(.borderless)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button("Save") {
                    if let existing { passwords.update(existing, username: username, password: password) }
                    else if let key = siteKey { passwords.save(site: key, username: username, password: password) }
                    done()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            if let existing { username = existing.username; password = existing.password }
        }
    }
}
