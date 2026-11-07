import Foundation
import Combine

/// User-facing browser settings, persisted in UserDefaults.
@MainActor
final class BrowserSettings: ObservableObject {
    private let defaults: UserDefaults

    @Published var restoreTabsOnLaunch: Bool { didSet { defaults.set(restoreTabsOnLaunch, forKey: Keys.restore) } }
    /// Offer to save a login after you sign in somewhere.
    @Published var offerToSavePasswords: Bool { didSet { defaults.set(offerToSavePasswords, forKey: Keys.offerSave) } }
    /// Show saved logins when you click a username or password field.
    @Published var suggestSavedLogins: Bool { didSet { defaults.set(suggestSavedLogins, forKey: Keys.suggest) } }
    /// Ask for Touch ID or the Mac password before filling a saved login.
    @Published var requireAuthToFill: Bool { didSet { defaults.set(requireAuthToFill, forKey: Keys.requireAuth) } }

    /// Whether the save/fill page script is needed at all.
    var passwordManagerActive: Bool { offerToSavePasswords || suggestSavedLogins }

    enum Keys {
        static let restore = "settings.restoreTabsOnLaunch"
        static let offerSave = "settings.passwords.offerToSave"
        static let suggest = "settings.passwords.suggest"
        static let requireAuth = "settings.passwords.requireAuthToFill"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
        restoreTabsOnLaunch = bool(Keys.restore, true)
        offerToSavePasswords = bool(Keys.offerSave, true)
        suggestSavedLogins = bool(Keys.suggest, true)
        requireAuthToFill = bool(Keys.requireAuth, false)
    }
}
