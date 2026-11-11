import Foundation

enum SiteChoice: String, Codable, Equatable {
    case ask, allow, deny
}

enum SitePermissionKind: String, Codable {
    case camera, microphone, popups
}

struct SitePolicy: Codable, Equatable {
    var camera: SiteChoice = .ask
    var microphone: SiteChoice = .ask
    var popups: SiteChoice = .ask
    var zoom: Double = 1
    var audioMuted: Bool = false

    var isDefault: Bool {
        camera == .ask && microphone == .ask && popups == .ask && abs(zoom - 1) < 0.001 && !audioMuted
    }
}

enum SiteHost {
    /// Host used as the settings key. `www.` is ignored. Non-web URLs have no key.
    static func key(for url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return stripWWW(host)
    }

    static func stripWWW(_ host: String) -> String {
        let host = host.lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

enum SiteAccess {
    /// Camera+microphone asks unless both are allowed, and denies if either is denied.
    static func decision(camera: SiteChoice, microphone: SiteChoice, wantsCamera: Bool, wantsMicrophone: Bool) -> SiteChoice {
        var choices: [SiteChoice] = []
        if wantsCamera { choices.append(camera) }
        if wantsMicrophone { choices.append(microphone) }
        if choices.isEmpty { return .ask }
        if choices.contains(.deny) { return .deny }
        if choices.allSatisfy({ $0 == .allow }) { return .allow }
        return .ask
    }
}

/// Per-host camera, microphone, popups, zoom, and mute. One store per profile.
/// Private windows use an in-memory store that is thrown away with the window.
@MainActor
final class SiteSettingsStore: ObservableObject {
    @Published private(set) var policies: [String: SitePolicy] = [:]
    private let fileURL: URL?

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: SitePolicy].self, from: data) {
            policies = saved
        }
    }

    func policy(for host: String) -> SitePolicy {
        policies[SiteHost.stripWWW(host)] ?? SitePolicy()
    }

    var customizedHosts: [String] {
        policies.keys.filter { policies[$0]?.isDefault == false }.sorted()
    }

    func set(_ choice: SiteChoice, kind: SitePermissionKind, host: String) {
        var policy = policy(for: host)
        switch kind {
        case .camera: policy.camera = choice
        case .microphone: policy.microphone = choice
        case .popups: policy.popups = choice
        }
        write(policy, host: host)
    }

    func setZoom(_ zoom: Double, host: String) {
        var policy = policy(for: host)
        policy.zoom = min(3, max(0.5, zoom))
        write(policy, host: host)
    }

    func setAudioMuted(_ muted: Bool, host: String) {
        var policy = policy(for: host)
        policy.audioMuted = muted
        write(policy, host: host)
    }

    func reset(host: String) {
        policies.removeValue(forKey: SiteHost.stripWWW(host))
        save()
    }

    private func write(_ policy: SitePolicy, host: String) {
        let key = SiteHost.stripWWW(host)
        if policy.isDefault { policies.removeValue(forKey: key) }
        else { policies[key] = policy }
        save()
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(policies) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
