import UniformTypeIdentifiers

/// A link dragged onto the tab bar opens in a new tab. Only http and https are accepted.
enum LinkDrop {
    static func open(_ providers: [NSItemProvider], opened: @escaping (URL) -> Void) -> Bool {
        let provider = providers.first { $0.canLoadObject(ofClass: URL.self) }
            ?? providers.first { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }
            ?? providers.first { $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) }
        guard let provider else { return false }
        if provider.canLoadObject(ofClass: URL.self) {
            _ = provider.loadObject(ofClass: URL.self) { object, _ in
                guard let url = (object as? URL).flatMap(webURL) else { return }
                DispatchQueue.main.async { opened(url) }
            }
            return true
        }
        let type = provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
            ? UTType.url.identifier : UTType.plainText.identifier
        provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
            let url: URL?
            if let found = item as? URL { url = webURL(found) }
            else if let text = item as? String { url = webURL(URL(string: text)) }
            else if let data = item as? Data { url = webURL(URL(dataRepresentation: data, relativeTo: nil)) }
            else { url = nil }
            guard let url else { return }
            DispatchQueue.main.async { opened(url) }
        }
        return true
    }

    private static func webURL(_ url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }
}
