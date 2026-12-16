import AppKit
import LocalAuthentication

/// Touch ID or the Mac's password before a saved password is shown, copied, edited or exported.
/// One unlock lasts a few minutes, like Chrome's, and ends early when the Mac sleeps or locks.
@MainActor
final class PasswordUnlock: ObservableObject {
    static let shared = PasswordUnlock()
    /// How long one unlock lasts.
    static let duration: TimeInterval = 5 * 60

    /// Asks the person to prove it's them. Replaced in tests.
    var authenticate: (_ reason: String, _ done: @escaping @MainActor (Bool) -> Void) -> Void = PasswordUnlock.deviceOwner

    @Published private(set) var unlockedUntil: Date?
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.screensDidSleepNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lock() }
            })
        }
    }

    func isUnlocked(now: Date = Date()) -> Bool {
        guard let until = unlockedUntil else { return false }
        return now < until
    }

    /// Runs `then(true)` once the person is verified: at once while an unlock lasts.
    func unlock(reason: String, then: @escaping @MainActor (Bool) -> Void) {
        if isUnlocked() { then(true); return }
        authenticate(reason) { [weak self] ok in
            if ok { self?.unlockedUntil = Date().addingTimeInterval(Self.duration) }
            then(ok)
        }
    }

    func lock() { unlockedUntil = nil }

    #if DEBUG
    /// DEBUG automation only: stands in for Touch ID, which a script can't touch.
    func unlockForAutomation() { unlockedUntil = Date().addingTimeInterval(Self.duration) }
    #endif

    /// Touch ID, or the login password on a Mac without it.
    static func deviceOwner(reason: String, done: @escaping @MainActor (Bool) -> Void) {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            Task { @MainActor in done(false) }
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            Task { @MainActor in done(ok) }
        }
    }
}
