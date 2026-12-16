import Foundation

/// Memory Saver for one window. The timer is `sleepIdleTabs`; low memory is `AppModel`, across windows.
extension TabStore {
    /// Background tabs in this window that low memory may put to sleep.
    func memorySaverCandidates() -> [BrowserTab] {
        tabs.filter { !isShowing($0) && mayAutoSleep($0) }
    }

    /// Chrome's "memory saved" chip: a tab that slept says, as it loads again, how much memory its
    /// sleep freed, and offers to keep its site loaded from now on. Not for a site already on that
    /// list, and at most once every few minutes in a window.
    func noteWoke(_ tab: BrowserTab, now: Date = Date()) {
        let bytes = tab.freedBytes
        tab.freedBytes = nil
        guard let site = SiteHost.key(for: tab.url ?? tab.displayURL),
              !settings.keepAwakeSites.contains(where: { site == $0 || site.hasSuffix("." + $0) }) else { return }
        if let last = lastWakeNotice, now.timeIntervalSince(last) < MemorySaver.wakeNoticeInterval { return }
        lastWakeNotice = now
        let freed = bytes.map { "freed \(TabMemory.format($0)) of memory" } ?? "freed memory"
        post(Notice(text: "While this tab was asleep, Groyp Surfer \(freed). It's loading again.",
                    symbol: .moon, kind: .info,
                    actionTitle: "Keep \(site) Active",
                    action: { [weak self] in
                        guard let self, !self.settings.keepAwakeSites.contains(site) else { return }
                        self.settings.keepAwakeSites.append(site)
                    }))
    }
}
