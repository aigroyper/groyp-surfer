import WebKit

/// Removes cookies and website data for one site from a profile’s data store.
/// Groyp Surfer stores no passwords, so there is nothing else to clear; logins stay in the Passwords app.
enum SiteDataWiper {
    @MainActor
    static func wipe(host: String, store: WKWebsiteDataStore, completion: @escaping (Bool) -> Void) {
        let key = SiteHost.stripWWW(host)
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let box = ResultBox()
        let group = DispatchGroup()

        group.enter()
        store.fetchDataRecords(ofTypes: types) { records in
            let matches = records.filter { SiteDataMatch.sameSite($0.displayName, host: key) }
            guard !matches.isEmpty else { group.leave(); return }
            box.mark()
            store.removeData(ofTypes: types, for: matches) { group.leave() }
        }

        group.enter()
        store.httpCookieStore.getAllCookies { cookies in
            let doomed = cookies.filter { SiteDataMatch.sameSite($0.domain, host: key) }
            guard !doomed.isEmpty else { group.leave(); return }
            box.mark()
            let cookiesGroup = DispatchGroup()
            for cookie in doomed {
                cookiesGroup.enter()
                store.httpCookieStore.delete(cookie) { cookiesGroup.leave() }
            }
            cookiesGroup.notify(queue: .main) { group.leave() }
        }

        group.notify(queue: .main) { completion(box.removed) }
    }

    /// Number of cookies stored for one site in a profile’s data store.
    @MainActor
    static func cookieCount(host: String, store: WKWebsiteDataStore, completion: @escaping (Int) -> Void) {
        let key = SiteHost.stripWWW(host)
        store.httpCookieStore.getAllCookies { cookies in
            completion(cookies.filter { SiteDataMatch.sameSite($0.domain, host: key) }.count)
        }
    }
}

private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var removed: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func mark() { lock.lock(); flag = true; lock.unlock() }
}
