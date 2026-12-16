import SwiftUI

/// Settings ▸ Search: the address bar's search engine and its site search keywords.
struct SearchSettings: View {
    @ObservedObject var settings: BrowserSettings

    var body: some View {
        SettingsCard(title: "Search engine",
                     footer: "Text typed in the address bar that isn’t a web address is searched with this engine. Tor windows have their own, in Settings ▸ Tor.") {
            SettingsRow(title: "Search engine") {
                SegmentedChoice(options: SearchEngine.allCases, label: \.label, selection: $settings.searchEngine)
            }
        }
        SiteSearchSettings(settings: settings)
    }
}
