import AppKit

/// Whether Groyp Surfer is the app that opens http and https links.
@MainActor
final class DefaultBrowser: ObservableObject {
    static let shared = DefaultBrowser()

    @Published private(set) var isDefault = false
    @Published private(set) var detail = "Checking…"

    func refresh() {
        isDefault = Self.handlesWebLinks()
        detail = isDefault
            ? "Groyp Surfer opens web links from other apps."
            : "Web links from other apps open somewhere else."
    }

    func makeDefault() {
        let bundle = Bundle.main.bundleURL
        let group = DispatchGroup()
        var errors: [String] = []
        for scheme in ["https", "http"] {
            group.enter()
            NSWorkspace.shared.setDefaultApplication(at: bundle, toOpenURLsWithScheme: scheme) { error in
                if let error { errors.append(error.localizedDescription) }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            self?.refresh()
            if self?.isDefault == false, let message = errors.first {
                self?.detail = message
            }
        }
    }

    private static func handlesWebLinks() -> Bool {
        guard let sample = URL(string: "https://example.com"),
              let app = NSWorkspace.shared.urlForApplication(toOpen: sample) else { return false }
        return app.resolvingSymlinksInPath() == Bundle.main.bundleURL.resolvingSymlinksInPath()
    }
}
