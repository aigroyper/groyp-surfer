import SwiftUI

/// Settings ▸ Autofill: saved addresses, passwords, and site search keywords.
struct AutofillSettings: View {
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @State private var draft: AutofillAddress?

    var body: some View {
        SettingsCard(title: "Addresses and more",
                     footer: "Fill a form with ⌥⌘A, from Edit ▸ AutoFill Address, or by right-clicking a form field. Only empty fields are filled, and card numbers and passwords are never touched. Saved in this profile on this Mac and never sent anywhere.") {
            if settings.autofillAddresses.isEmpty && draft == nil {
                EmptyRow(text: "No saved addresses")
                RowDivider()
            }
            ForEach(settings.autofillAddresses) { address in
                if draft?.id == address.id {
                    editor
                } else {
                    SettingsRow(title: address.fullName.isEmpty ? address.summary : address.fullName,
                                detail: address.fullName.isEmpty ? nil : address.summary) {
                        HStack(spacing: 6) {
                            Button("Edit") { draft = address }.buttonStyle(SettingsButtonStyle())
                            Button("Remove") { settings.autofillAddresses.removeAll { $0.id == address.id } }
                                .buttonStyle(SettingsButtonStyle())
                        }
                    }
                }
                RowDivider()
            }
            if let draft, !settings.autofillAddresses.contains(where: { $0.id == draft.id }) {
                editor
                RowDivider()
            }
            if draft == nil {
                HStack {
                    Button("Add Address") { draft = AutofillAddress() }
                        .buttonStyle(SettingsButtonStyle(kind: .primary))
                    Spacer()
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
        }
        SettingsCard(title: "Passwords",
                     footer: "Parallax doesn’t store passwords. Copy a username or password in Apple’s Passwords app and press ⌥⌘P to fill it. After a username, the password field is selected for the next fill, and a filled password is cleared from the clipboard.") {
            SettingsRow(title: "Passwords app", detail: "Opens Passwords searched to the current site.") {
                Button("Open Passwords") { store.openPasswords() }.buttonStyle(SettingsButtonStyle())
            }
        }
        SiteSearchSettings(settings: settings)
    }

    @ViewBuilder private var editor: some View {
        if let binding = Binding($draft) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    SettingsField(placeholder: "First name", text: binding.givenName)
                    SettingsField(placeholder: "Last name", text: binding.familyName)
                }
                SettingsField(placeholder: "Organization", text: binding.organization)
                HStack(spacing: 10) {
                    SettingsField(placeholder: "Email", text: binding.email)
                    SettingsField(placeholder: "Phone", text: binding.phone)
                }
                SettingsField(placeholder: "Street address", text: binding.street1)
                SettingsField(placeholder: "Apt, suite, unit (optional)", text: binding.street2)
                HStack(spacing: 10) {
                    SettingsField(placeholder: "City", text: binding.city)
                    SettingsField(placeholder: "State", text: binding.region)
                    SettingsField(placeholder: "ZIP", text: binding.postalCode)
                }
                SettingsField(placeholder: "Country", text: binding.country)
                HStack(spacing: 8) {
                    Spacer()
                    Button("Cancel") { draft = nil }.buttonStyle(SettingsButtonStyle())
                    Button("Save") { save() }
                        .buttonStyle(SettingsButtonStyle(kind: .primary))
                        .disabled(binding.wrappedValue.isEmpty)
                }
            }
            .padding(16)
        }
    }

    private func save() {
        guard let draft, !draft.isEmpty else { return }
        if let index = settings.autofillAddresses.firstIndex(where: { $0.id == draft.id }) {
            settings.autofillAddresses[index] = draft
        } else {
            settings.autofillAddresses.append(draft)
        }
        self.draft = nil
    }
}

/// Address-bar keywords such as `yt cats` (Chrome's Site search).
struct SiteSearchSettings: View {
    @Environment(\.theme) private var theme
    @ObservedObject var settings: BrowserSettings
    @State private var keyword = ""
    @State private var name = ""
    @State private var template = ""
    @State private var invalid = false

    var body: some View {
        SettingsCard(title: "Site search",
                     footer: "Type a keyword and a space in the address bar, then your search: “yt cats” searches YouTube. The address must contain %s where the search goes.") {
            ForEach(settings.siteSearches) { search in
                SettingsRow(title: search.name, detail: search.template) {
                    HStack(spacing: 10) {
                        Text(search.keyword)
                            .font(theme.dataMono(TypeScale.footnote))
                            .foregroundStyle(theme.text)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .overlay(theme.controlShape.strokeBorder(theme.strokeStrong))
                        Button("Remove") { settings.siteSearches.removeAll { $0.keyword == search.keyword } }
                            .buttonStyle(SettingsButtonStyle())
                    }
                }
                RowDivider()
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    SettingsField(placeholder: "Keyword", text: $keyword, mono: true).frame(width: 110)
                    SettingsField(placeholder: "Name", text: $name).frame(width: 150)
                    SettingsField(placeholder: "https://example.com/search?q=%s", text: $template, mono: true) { add() }
                    Button("Add") { add() }.buttonStyle(SettingsButtonStyle())
                }
                if invalid {
                    Text("Use a keyword without spaces and an https address with %s.")
                        .font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.danger)
                }
                if settings.siteSearches != SiteSearch.defaults {
                    Button("Restore Defaults") { settings.siteSearches = SiteSearch.defaults }
                        .buttonStyle(SettingsButtonStyle())
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
    }

    private func add() {
        guard let entry = SiteSearch.make(keyword: keyword, name: name, template: template) else { invalid = true; return }
        invalid = false
        settings.siteSearches.removeAll { $0.keyword == entry.keyword }
        settings.siteSearches.append(entry)
        keyword = ""; name = ""; template = ""
    }
}
