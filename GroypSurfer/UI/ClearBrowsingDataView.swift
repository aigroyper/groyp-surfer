import SwiftUI

/// Chrome's Clear Browsing Data dialog (⇧⌘⌫): a time range and what to remove, for this profile.
struct ClearBrowsingDataSheet: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @State private var range: ClearDataRange = .lastHour
    @State private var choice = ClearDataChoice()
    @State private var working = false

    var body: some View {
        ZStack {
            Theme.scrim
                .contentShape(Rectangle())
                .onTapGesture { close() }
            ModalCard(title: "Clear Browsing Data") {
                FieldLabel("Time range") {
                    Picker("", selection: $range) {
                        ForEach(ClearDataRange.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                }
                VStack(alignment: .leading, spacing: 0) {
                    if store.history != nil {
                        ToggleRow(title: "Browsing history", isOn: $choice.history)
                        RowDivider()
                    }
                    ToggleRow(title: "Download list (files stay on disk)", isOn: $choice.downloads)
                    RowDivider()
                    ToggleRow(title: "Cookies and other site data", isOn: $choice.cookies)
                    RowDivider()
                    ToggleRow(title: "Cached images and files", isOn: $choice.cache)
                }
                .background(theme.cardShape.fill(theme.surface))
                .clipShape(theme.cardShape)
                .overlay(theme.cardShape.strokeBorder(theme.stroke))
                Text(choice.cookies ? "Signs you out of most sites changed in this time. Only the \(store.ownerProfile.label) profile is cleared." : "Only the \(store.ownerProfile.label) profile is cleared.")
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer()
                    Button("Cancel") { close() }.buttonStyle(SettingsButtonStyle())
                    Button(working ? "Clearing…" : "Clear Data") { clear() }
                        .buttonStyle(SettingsButtonStyle(kind: .primary))
                        .keyboardShortcut(.defaultAction)
                        .disabled(working || choice == ClearDataChoice(history: false, downloads: false, cookies: false, cache: false))
                }
            }
            .frame(width: 440)
        }
        .background {
            Button("") { close() }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private func close() { store.isClearDataVisible = false }

    private func clear() {
        working = true
        BrowsingDataClearer.clear(choice, range: range, history: store.history, downloads: store.downloads,
                                  dataStore: store.dataStore) {
            working = false
            store.isClearDataVisible = false
            store.post(Notice(text: "Cleared browsing data (\(range.label.lowercased()))", symbol: .trash, kind: .success))
        }
    }
}
