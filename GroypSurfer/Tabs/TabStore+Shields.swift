import AppKit
import WebKit

/// Shields: the per-profile defaults in Settings ▸ Shields and their per-site exceptions
/// (block scripts, fingerprinting level, forget me), and the toolbar button's count.
extension TabStore {
    // MARK: Scripts

    /// Whether pages on `site` run scripts: the site's own choice, else the profile's Block scripts switch.
    func allowsJavaScript(onSite site: String) -> Bool {
        siteSettings.policy(for: site).allowsJavaScript(blockingByDefault: settings.blockScripts)
    }

    /// Turns scripts on or off for `host` (site panel, Settings ▸ Sites) and reloads its tabs.
    func setJavaScript(_ allowed: Bool, host: String, reload: Bool = true) {
        siteSettings.setJavaScript(allowed, host: host, blockingByDefault: settings.blockScripts)
        if reload { reloadSite(host) }
    }

    // MARK: Fingerprinting

    /// Sets `host`'s own fingerprinting level (nil follows the profile), refreshes the strict
    /// script and reloads the site's tabs so the new level applies.
    func setFingerprinting(_ level: FingerprintingLevel?, host: String, reload: Bool = true) {
        siteSettings.setFingerprinting(level, host: host)
        pageScripts.applySettings()
        if reload { reloadSite(host) }
    }

    // MARK: Forget me

    /// Whether `site` is forgotten when its last tab closes: its own choice, else the profile's.
    /// Private windows keep nothing on disk anyway.
    func forgets(site: String) -> Bool {
        guard profile.persistsSession else { return false }
        return siteSettings.policy(for: site).forget ?? settings.forgetSitesOnClose
    }

    /// A tab closed or left `site`. If the site is to be forgotten, it is marked pending and, after
    /// `ForgetMe.delay`, its data goes unless a tab of this profile shows it again by then.
    func tabLeftSite(_ site: String) {
        guard forgets(site: site) else { return }
        if !settings.forgetPending.contains(site) { settings.forgetPending.append(site) }
        // Held strongly: the window may be closing with this very tab.
        let dataStore = dataStore, settings = settings, profile = profile
        DispatchQueue.main.asyncAfter(deadline: .now() + ForgetMe.delay) { [weak self] in
            MainActor.assumeIsolated {
                let open = ForgetMe.openSites(profile: profile, fallback: self)
                ForgetMe.forget(site: site, dataStore: dataStore, keeping: open) { _ in
                    MainActor.assumeIsolated { settings.forgetPending.removeAll { $0 == site } }
                }
            }
        }
    }
}

/// Forget me: when the last tab of a site closes, the site's cookies and website data are cleared
/// from the profile (Chromium's "Forget me when I close this site"). Sites still pending when the
/// app quits are cleared at quit, and again on the next launch if the quit cut that short.
@MainActor
enum ForgetMe {
    /// The wait after the last tab closes. A tab reopened in that time (⇧⌘T) keeps the site's data,
    /// as in Chromium (15 s). Tests set 0.
    static var delay: TimeInterval = 15
    /// Profiles (by their settings object) whose leftover pending sites were cleared this launch.
    private static var sweptProfiles = Set<ObjectIdentifier>()

    /// Site keys of every open tab of `profile`, in every window. Without an app (tests), `fallback`'s tabs.
    static func openSites(profile: BrowserProfile, fallback: TabStore?) -> [String] {
        var stores = AppModel.current?.stores.filter { $0.profile == profile } ?? []
        if let fallback, !stores.contains(where: { $0 === fallback }) { stores.append(fallback) }
        return stores.flatMap(\.tabs).compactMap { SiteHost.key(for: $0.displayURL) }
    }

    /// Removes the website data and cookies of `site` (and its registrable domain, as WebKit groups
    /// records), except data that belongs to a site in `keeping` (open tabs share it).
    /// `completion` gets whether anything was removed.
    static func forget(site: String, dataStore: WKWebsiteDataStore, keeping open: [String],
                       completion: ((Bool) -> Void)? = nil) {
        let key = SiteHost.stripWWW(site)
        let inUse: (String) -> Bool = { name in open.contains { SiteDataMatch.sameSite(name, host: $0) } }
        if inUse(key) { completion?(false); return }
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        dataStore.fetchDataRecords(ofTypes: types) { records in
            MainActor.assumeIsolated {
                // WebKit names a record by its registrable domain: `mail.google.com` → `google.com`.
                let doomed = records.filter { SiteDataMatch.sameSite($0.displayName, host: key) && !inUse($0.displayName) }
                let names = Set(doomed.map(\.displayName) + [key])
                dataStore.httpCookieStore.getAllCookies { cookies in
                    MainActor.assumeIsolated {
                        let cookiesToGo = cookies.filter { cookie in
                            names.contains { SiteDataMatch.sameSite(cookie.domain, host: $0) } && !inUse(cookie.domain)
                        }
                        let group = DispatchGroup()
                        if !doomed.isEmpty {
                            group.enter()
                            dataStore.removeData(ofTypes: types, for: doomed) { group.leave() }
                        }
                        for cookie in cookiesToGo {
                            group.enter()
                            dataStore.httpCookieStore.delete(cookie) { group.leave() }
                        }
                        group.notify(queue: .main) { completion?(!doomed.isEmpty || !cookiesToGo.isEmpty) }
                    }
                }
            }
        }
    }

    /// At quit: every site of every window that is to be forgotten (open now or still pending)
    /// is cleared. `completion` runs when all are done.
    static func forgetAtQuit(stores: [TabStore], completion: @escaping () -> Void) {
        let group = DispatchGroup()
        var seen = Set<ObjectIdentifier>()
        for store in stores where store.profile.persistsSession {
            // Windows of one profile share settings and data: one pass per profile.
            guard seen.insert(ObjectIdentifier(store.settings)).inserted else { continue }
            let profileStores = stores.filter { $0.settings === store.settings }
            let open = Set(profileStores.flatMap(\.tabs).compactMap { SiteHost.key(for: $0.displayURL) })
            let sites = open.filter { store.forgets(site: $0) }.union(store.settings.forgetPending)
            guard !sites.isEmpty else { continue }
            // Recorded first: if the quit doesn't wait long enough, the next launch finishes the job.
            store.settings.forgetPending = Array(sites).sorted()
            let settings = store.settings
            for site in sites {
                group.enter()
                forget(site: site, dataStore: store.dataStore, keeping: []) { _ in
                    MainActor.assumeIsolated { settings.forgetPending.removeAll { $0 == site } }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main, execute: completion)
    }

    /// Whether quitting has anything to forget, so the app knows to wait for it.
    static func hasWorkAtQuit(stores: [TabStore]) -> Bool {
        stores.contains { store in
            store.profile.persistsSession && (!store.settings.forgetPending.isEmpty
                || store.tabs.contains { SiteHost.key(for: $0.displayURL).map(store.forgets(site:)) ?? false })
        }
    }

    /// First window of a profile this launch: sites left pending by the last quit are cleared.
    static func sweepAtLaunch(_ store: TabStore) {
        guard store.profile.persistsSession, !store.settings.forgetPending.isEmpty,
              sweptProfiles.insert(ObjectIdentifier(store.settings)).inserted else { return }
        let settings = store.settings
        for site in settings.forgetPending {
            forget(site: site, dataStore: store.dataStore, keeping: []) { _ in
                MainActor.assumeIsolated { settings.forgetPending.removeAll { $0 == site } }
            }
        }
    }
}
