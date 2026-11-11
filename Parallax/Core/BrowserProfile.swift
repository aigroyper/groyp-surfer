import WebKit

/// Personal and Work keep their own cookies and site data. Private is a throwaway store.
enum BrowserProfile: String, Codable, Equatable {
    case personal
    case work
    case `private`

    /// Stable id for the Work website-data store. Personal uses WebKit's default store.
    static let workIdentifier = UUID(uuidString: "A7C3E1B2-4D5F-4A6B-8C9D-0E1F2A3B4C5D")!

    var label: String {
        switch self {
        case .personal: "Personal"
        case .work: "Work"
        case .private: "Private"
        }
    }

    var recordsHistory: Bool { self != .private }
    var persistsSession: Bool { self != .private }
    var offersPasswordSave: Bool { self != .private }

    /// A new private store on every call. Personal and Work return the shared persistent store.
    func makeDataStore() -> WKWebsiteDataStore {
        switch self {
        case .personal: return .default()
        case .work: return WKWebsiteDataStore(forIdentifier: Self.workIdentifier)
        case .private: return .nonPersistent()
        }
    }
}

enum AppSupport {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Parallax", isDirectory: true)
    }

    static func file(_ name: String) -> URL { directory.appendingPathComponent(name) }
}
