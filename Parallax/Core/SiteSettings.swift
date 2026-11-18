import Foundation

enum SiteChoice: String, Codable, Equatable {
    case ask, allow, deny
}

enum SitePermissionKind: String, Codable {
    case camera, microphone, popups, location, notifications
}

struct SitePolicy: Codable, Equatable {
    var camera: SiteChoice = .ask
    var microphone: SiteChoice = .ask
    var popups: SiteChoice = .ask
    var location: SiteChoice = .ask
    var notifications: SiteChoice = .ask
    var zoom: Double = 1
    var audioMuted: Bool = false
    /// The person allowed this host to stay on plain HTTP.
    var allowHTTP: Bool = false
    /// Autoplay with sound. `.ask` follows the profile's default in Settings ▸ Privacy.
    var autoplay: SiteChoice = .ask
    /// Page JavaScript. `.deny` turns it off on this site; anything else leaves it on.
    var javascript: SiteChoice = .ask

    var isDefault: Bool {
        camera == .ask && microphone == .ask && popups == .ask && location == .ask
            && notifications == .ask && abs(zoom - 1) < 0.001 && !audioMuted && !allowHTTP && autoplay == .ask
            && javascript != .deny
    }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case camera, microphone, popups, location, notifications, zoom, audioMuted, allowHTTP, autoplay, javascript
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(camera, forKey: .camera)
        try c.encode(microphone, forKey: .microphone)
        try c.encode(popups, forKey: .popups)
        try c.encode(location, forKey: .location)
        try c.encode(notifications, forKey: .notifications)
        try c.encode(zoom, forKey: .zoom)
        try c.encode(audioMuted, forKey: .audioMuted)
        try c.encode(allowHTTP, forKey: .allowHTTP)
        if autoplay != .ask { try c.encode(autoplay, forKey: .autoplay) }
        if javascript == .deny { try c.encode(javascript, forKey: .javascript) }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        camera = try c.decodeIfPresent(SiteChoice.self, forKey: .camera) ?? .ask
        microphone = try c.decodeIfPresent(SiteChoice.self, forKey: .microphone) ?? .ask
        popups = try c.decodeIfPresent(SiteChoice.self, forKey: .popups) ?? .ask
        location = try c.decodeIfPresent(SiteChoice.self, forKey: .location) ?? .ask
        notifications = try c.decodeIfPresent(SiteChoice.self, forKey: .notifications) ?? .ask
        zoom = try c.decodeIfPresent(Double.self, forKey: .zoom) ?? 1
        audioMuted = try c.decodeIfPresent(Bool.self, forKey: .audioMuted) ?? false
        allowHTTP = try c.decodeIfPresent(Bool.self, forKey: .allowHTTP) ?? false
        autoplay = try c.decodeIfPresent(SiteChoice.self, forKey: .autoplay) ?? .ask
        javascript = try c.decodeIfPresent(SiteChoice.self, forKey: .javascript) ?? .ask
    }

    /// Whether this site's own scripts may run (Chrome's per-site JavaScript switch).
    var allowsJavaScript: Bool { javascript != .deny }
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
        case .location: policy.location = choice
        case .notifications: policy.notifications = choice
        }
        write(policy, host: host)
    }

    func setZoom(_ zoom: Double, host: String) {
        var policy = policy(for: host)
        policy.zoom = min(3, max(0.5, zoom))
        write(policy, host: host)
    }

    func setAllowHTTP(_ allowed: Bool, host: String) {
        var policy = policy(for: host)
        policy.allowHTTP = allowed
        write(policy, host: host)
    }

    func setAutoplay(_ choice: SiteChoice, host: String) {
        var policy = policy(for: host)
        policy.autoplay = choice
        write(policy, host: host)
    }

    /// Turns page JavaScript on or off for `host`. On is the default and isn't stored.
    func setJavaScript(_ allowed: Bool, host: String) {
        var policy = policy(for: host)
        policy.javascript = allowed ? .ask : .deny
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
