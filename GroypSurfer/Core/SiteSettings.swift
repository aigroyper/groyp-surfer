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
    /// Page JavaScript. `.ask` follows the profile's Block scripts switch; `.allow` runs scripts
    /// even while that blocks them (an exception); `.deny` turns them off on this site.
    var javascript: SiteChoice = .ask
    /// This site's own fingerprinting level. Nil follows the profile's (Settings ▸ Privacy).
    var fingerprinting: FingerprintingLevel?
    /// Forget this site when its last tab closes. Nil follows the profile's switch.
    var forget: Bool?

    var isDefault: Bool {
        camera == .ask && microphone == .ask && popups == .ask && location == .ask
            && notifications == .ask && abs(zoom - 1) < 0.001 && !audioMuted && !allowHTTP && autoplay == .ask
            && javascript == .ask && fingerprinting == nil && forget == nil
    }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case camera, microphone, popups, location, notifications, zoom, audioMuted, allowHTTP, autoplay, javascript
        case fingerprinting, forget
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
        if javascript != .ask { try c.encode(javascript, forKey: .javascript) }
        try c.encodeIfPresent(fingerprinting, forKey: .fingerprinting)
        try c.encodeIfPresent(forget, forKey: .forget)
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
        // An unknown level from a newer build follows the profile instead of failing the whole file.
        fingerprinting = (try? c.decodeIfPresent(FingerprintingLevel.self, forKey: .fingerprinting)) ?? nil
        forget = try c.decodeIfPresent(Bool.self, forKey: .forget)
    }

    /// Whether this site's own scripts may run when nothing blocks scripts everywhere.
    var allowsJavaScript: Bool { javascript != .deny }

    /// Whether this site's scripts run, given the profile's Block scripts switch (Chrome's
    /// JavaScript default plus per-site exceptions).
    func allowsJavaScript(blockingByDefault: Bool) -> Bool {
        switch javascript {
        case .allow: true
        case .deny: false
        case .ask: !blockingByDefault
        }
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

    /// Turns page JavaScript on or off for `host`. A choice that matches the profile's default
    /// (scripts on, or off while Block scripts is on) isn't stored; the other is an exception.
    func setJavaScript(_ allowed: Bool, host: String, blockingByDefault: Bool = false) {
        var policy = policy(for: host)
        if allowed == !blockingByDefault {
            policy.javascript = .ask
        } else {
            policy.javascript = allowed ? .allow : .deny
        }
        write(policy, host: host)
    }

    /// This site's own fingerprinting level, or nil to follow the profile.
    func setFingerprinting(_ level: FingerprintingLevel?, host: String) {
        var policy = policy(for: host)
        policy.fingerprinting = level
        write(policy, host: host)
    }

    /// Whether to forget this site when its last tab closes, or nil to follow the profile.
    func setForget(_ forget: Bool?, host: String) {
        var policy = policy(for: host)
        policy.forget = forget
        write(policy, host: host)
    }

    /// Sites with their own fingerprinting level, for the strict page script.
    var fingerprintingOverrides: [String: FingerprintingLevel] {
        policies.compactMapValues(\.fingerprinting)
    }

    func setAudioMuted(_ muted: Bool, host: String) {
        var policy = policy(for: host)
        policy.audioMuted = muted
        write(policy, host: host)
    }

    /// Forgets every site's choices (Clear when quitting ▸ Site settings).
    func resetAll() {
        policies = [:]
        save()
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
