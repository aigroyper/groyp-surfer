import SwiftUI

/// One choice in the "Sleep inactive tabs" control.
struct SleepChoice: Identifiable, Hashable {
    let minutes: Int
    var id: Int { minutes }
    var label: String {
        switch minutes {
        case 0: "Never"
        case let m where m < 60: "\(m) min"
        case 60: "1 hour"
        default: "\(minutes / 60) hours"
        }
    }
    static let all = BrowserSettings.sleepChoices.map(SleepChoice.init)
}

/// Settings ▸ Performance: Chrome's Memory Saver (tab sleeping), keep-awake sites, memory warnings.
struct PerformanceSettings: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @State private var newSite = ""

    var body: some View {
        SettingsCard(title: "Memory Saver",
                     footer: "A tab you haven’t looked at for this long is unloaded to free memory. Its address, back and forward pages, and scroll position are kept, and it loads again when you click it. Tabs playing sound, using the camera, microphone or screen sharing, or holding a form you’ve started filling in never sleep. When macOS runs critically low on memory, the background tab you used longest ago sleeps, one at a time, but never one you used in the last 10 minutes.") {
            SettingsRow(title: "Sleep inactive tabs after") {
                SegmentedChoice(options: SleepChoice.all, label: \.label,
                                selection: Binding(get: { SleepChoice(minutes: settings.sleepTabsAfterMinutes) },
                                                   set: { settings.sleepTabsAfterMinutes = $0.minutes }))
            }
            RowDivider()
            SettingsRow(title: "Sleeping now", detail: "Tabs in every window whose pages are unloaded.") {
                HStack(spacing: 12) {
                    Text("\(sleepingCount)")
                        .font(theme.dataMono(TypeScale.footnote))
                        .foregroundStyle(theme.textSecondary)
                    Button("Sleep Background Tabs Now") {
                        for window in store.app?.stores ?? [store] { window.sleepIdleTabs(force: true) }
                    }
                    .buttonStyle(SettingsButtonStyle())
                }
            }
            RowDivider()
            ToggleRow(title: "Memory alerts", isOn: $settings.memoryWarnings,
                      detail: "Warns you when a tab uses a lot of memory, or when memory runs low, and offers to sleep the heaviest background tabs.")
            RowDivider()
            ToggleRow(title: "Show sleeping tabs", isOn: $settings.sleepingTabRing,
                      detail: "Sleeping tabs show a dashed ring around their icon.")
            RowDivider()
            SettingsRow(title: "Task Manager", detail: "Every tab’s memory and state. Sleep a tab from there.") {
                Button("Open Task Manager") { store.showTaskManager() }
                    .buttonStyle(SettingsButtonStyle())
            }
        }
        SettingsCard(title: "Local model",
                     footer: "A local model (Ollama) holds several GB of memory while it's loaded. With this on, Groyp Surfer unloads it as soon as each reply finishes, so the next reply takes a few extra seconds to start. With it off, Ollama keeps it loaded for 5 minutes.") {
            ToggleRow(title: "Unload the local model after each reply", isOn: $settings.assistantLocalUnload)
        }
        SettingsCard(title: "Always keep these sites active",
                     footer: "Tabs on these sites, and on their subdomains, never sleep.") {
            ForEach(settings.keepAwakeSites, id: \.self) { site in
                SettingsRow(title: site) {
                    Button("Remove") { settings.keepAwakeSites.removeAll { $0 == site } }
                        .buttonStyle(SettingsButtonStyle())
                }
                RowDivider()
            }
            HStack(spacing: 10) {
                TextField("example.com", text: $newSite)
                    .textFieldStyle(.plain)
                    .font(theme.dataMono(TypeScale.footnote))
                    .foregroundStyle(theme.text)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .overlay(theme.controlShape.strokeBorder(theme.stroke))
                    .onSubmit(add)
                Button("Add") { add() }
                    .buttonStyle(SettingsButtonStyle())
                    .disabled(Self.siteKey(newSite) == nil)
                if let current = currentSite, !settings.keepAwakeSites.contains(current) {
                    Button("Add \(current)") { settings.keepAwakeSites.append(current) }
                        .buttonStyle(SettingsButtonStyle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private var sleepingCount: Int {
        (store.app?.stores ?? [store]).reduce(0) { $0 + $1.tabs.filter(\.isAsleep).count }
    }

    private var currentSite: String? {
        guard let tab = store.app?.stores.lazy.compactMap(\.selectedTab).first(where: { $0.internalPage == nil && !$0.isStartPage })
                ?? store.tabs.first(where: { $0.internalPage == nil && !$0.isStartPage }) else { return nil }
        return SiteHost.key(for: tab.url ?? tab.displayURL)
    }

    private func add() {
        guard let key = Self.siteKey(newSite) else { return }
        if !settings.keepAwakeSites.contains(key) { settings.keepAwakeSites.append(key) }
        newSite = ""
    }

    /// "https://www.Example.com/x" → "example.com". Nil for text that is not a host.
    static func siteKey(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        let url = URL(string: text.contains("://") ? text : "https://\(text)")
        guard let host = url?.host(), host.contains(".") || host == "localhost" else { return nil }
        return SiteHost.stripWWW(host.lowercased())
    }
}
