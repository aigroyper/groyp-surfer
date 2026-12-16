import AppKit
import WebKit

/// What a profile erases when the app quits: Settings ▸ Privacy ▸ Clear when quitting, and the
/// sites Forget me still has to clear. The app waits for WebKit, at most `timeout`.
@MainActor
enum QuitCleanup {
    static let timeout: TimeInterval = 3

    static func hasWork(_ stores: [TabStore]) -> Bool {
        ForgetMe.hasWorkAtQuit(stores: stores)
            || stores.contains { $0.profile.persistsSession && !$0.settings.clearOnQuit.isEmpty }
    }

    /// Runs every profile's cleanup. `completion` runs once, when all are done or the time is up.
    static func run(_ stores: [TabStore], completion: @escaping () -> Void) {
        var finished = false
        let finish = {
            guard !finished else { return }
            finished = true
            completion()
        }
        let group = DispatchGroup()
        group.enter()
        ForgetMe.forgetAtQuit(stores: stores) { group.leave() }
        var seen = Set<ObjectIdentifier>()
        for store in stores where store.profile.persistsSession && !store.settings.clearOnQuit.isEmpty {
            guard seen.insert(ObjectIdentifier(store.settings)).inserted else { continue }
            group.enter()
            ClearOnQuit.clear(store.settings.clearOnQuit, history: store.history, downloads: store.downloads,
                              sites: store.siteSettings, dataStore: store.dataStore) { group.leave() }
        }
        group.notify(queue: .main) { MainActor.assumeIsolated { finish() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { MainActor.assumeIsolated { finish() } }
    }
}
