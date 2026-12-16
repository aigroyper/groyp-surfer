import Foundation
import Combine

/// How a Tor window reaches the Tor network. Bridges are for networks that block or watch Tor:
/// the built-in ones come from the Tor Project's `pt_config.json` in the bundle, so they stay
/// as current as the bundled Tor.
enum TorBridgeMode: String, CaseIterable, Identifiable {
    /// Straight to the public Tor relays.
    case none
    /// obfs4 makes the connection look like random bytes.
    case obfs4
    /// Snowflake goes through volunteers' browsers over WebRTC.
    case snowflake
    /// meek goes through a big content delivery network.
    case meek
    /// Bridge lines the person pasted (from bridges.torproject.org or a friend).
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: "None"
        case .obfs4: "obfs4"
        case .snowflake: "Snowflake"
        case .meek: "meek"
        case .custom: "Custom"
        }
    }

    /// The key under `bridges` in pt_config.json.
    var builtInKey: String? {
        switch self {
        case .obfs4, .snowflake, .meek: rawValue
        case .none, .custom: nil
        }
    }
}

/// Tor's settings. App-wide, not per profile: there is one Tor for every Tor window, so it is
/// kept on `UserDefaults.standard` apart from `BrowserSettings`.
@MainActor
final class TorSettings: ObservableObject {
    static let shared = TorSettings(defaults: .standard)

    private enum Key {
        static let bridges = "tor.bridges"
        static let customBridges = "tor.customBridges"
        static let searchEngine = "tor.searchEngine"
    }

    private let defaults: UserDefaults

    @Published var bridges: TorBridgeMode {
        didSet { defaults.set(bridges.rawValue, forKey: Key.bridges) }
    }
    /// One bridge per line, with or without a leading `Bridge`.
    @Published var customBridges: String {
        didSet { defaults.set(customBridges, forKey: Key.customBridges) }
    }

    /// What Tor windows search with. Kept apart from the profile's engine, which Private windows
    /// still follow: engines that challenge Tor traffic make a poor default there. Stored only
    /// once picked (didSet does not run in init), so an unpicked choice follows `SearchEngine.torDefault`.
    @Published var searchEngine: SearchEngine {
        didSet { defaults.set(searchEngine.rawValue, forKey: Key.searchEngine) }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        bridges = defaults.string(forKey: Key.bridges).flatMap(TorBridgeMode.init(rawValue:)) ?? .none
        customBridges = defaults.string(forKey: Key.customBridges) ?? ""
        searchEngine = defaults.string(forKey: Key.searchEngine).flatMap(SearchEngine.init(rawValue:)) ?? .torDefault
    }
}

/// Builds tor's settings file and reads its log. No state and no I/O beyond what it is handed,
/// so tests can check every bridge mode.
enum TorConfig {
    /// Where things are, for one launch.
    struct Paths {
        /// Tor's own folder (`Application Support/Parallax/Tor`, mode 0700).
        var dataDirectory: String
        /// `Contents/Resources/GroypSurferTor` in the app.
        var torDirectory: String
    }

    /// The transports the bundle can run. Tor starts the plugin only when a bridge uses it.
    /// The paths are relative because tor splits these lines on spaces and an app can live in a
    /// folder whose path has one; tor runs with `torDirectory` as its working directory.
    static let transportPlugins = [
        "ClientTransportPlugin meek_lite,obfs2,obfs3,obfs4,scramblesuit,webtunnel exec pluggable_transports/lyrebird",
        "ClientTransportPlugin snowflake exec pluggable_transports/lyrebird",
        "ClientTransportPlugin conjure exec pluggable_transports/conjure-client -registerURL https://registration.refraction.network/api",
    ]

    /// The whole torrc.
    /// - socksPort: the port Groyp Surfer picked; every Tor data store is already pointed at it,
    ///   so until tor listens there every load fails instead of going out directly.
    /// - ownerPID: tor quits by itself when this process is gone, even after a crash.
    static func torrc(paths: Paths, socksPort: Int, ownerPID: Int32, bridges: [String]) -> String {
        var lines = [
            "DataDirectory \(paths.dataDirectory)",
            "GeoIPFile \(paths.torDirectory)/geoip",
            "GeoIPv6File \(paths.torDirectory)/geoip6",
            // IsolateSOCKSAuth (on by default) gives each Tor window its own circuits: each
            // window's store sends its own SOCKS user name. ExtendedErrors tells WebKit why a
            // connection failed (for example an onion service that is offline).
            "SocksPort 127.0.0.1:\(socksPort) IsolateSOCKSAuth ExtendedErrors",
            "ClientOnly 1",
            "AvoidDiskWrites 1",
            "DormantCanceledByStartup 1",
            "Log notice stdout",
            "__OwningControllerProcess \(ownerPID)",
        ]
        if !bridges.isEmpty {
            lines.append("UseBridges 1")
            lines += transportPlugins
            lines += bridges.map { "Bridge \($0)" }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The bridge lines for a mode: built-in ones from pt_config.json, or the custom text.
    static func bridges(for mode: TorBridgeMode, custom: String, ptConfig: Data?) -> [String] {
        if mode == .custom { return parseCustomBridges(custom) }
        guard let key = mode.builtInKey, let ptConfig else { return [] }
        return builtInBridges(key, ptConfig: ptConfig)
    }

    /// Bridge lines as pasted: one per line, blank lines and `#` comments skipped, a leading
    /// `Bridge` dropped (bridges.torproject.org shows lines both ways).
    static func parseCustomBridges(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { return nil }
            if line.lowercased().hasPrefix("bridge ") || line.lowercased().hasPrefix("bridge\t") {
                line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            }
            // Tabs and runs of spaces become one space: torrc lines are space-separated.
            line = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
            return line.isEmpty ? nil : line
        }
    }

    /// `bridges.<key>` from pt_config.json.
    static func builtInBridges(_ key: String, ptConfig: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: ptConfig) as? [String: Any],
              let bridges = root["bridges"] as? [String: Any],
              let lines = bridges[key] as? [String] else { return [] }
        return lines.filter { !$0.contains("\n") && !$0.isEmpty }
    }

    // MARK: Log

    /// What one line of tor's log means for Groyp Surfer.
    enum LogEvent: Equatable {
        /// "Bootstrapped 45% (requesting_descriptors): Asking for relay descriptors"
        case bootstrap(percent: Int, summary: String)
        /// "Opened Socks listener connection (ready) on 127.0.0.1:9150"
        case socksListening(port: Int)
        /// tor couldn't take the SOCKS port: someone else has it.
        case portInUse
        /// An `[err]` line, or a `[warn]` worth showing while connecting.
        case problem(String)
    }

    static func parse(_ line: String) -> LogEvent? {
        if let range = line.range(of: "Bootstrapped ") {
            let rest = line[range.upperBound...]
            guard let percentSign = rest.firstIndex(of: "%"),
                  let percent = Int(rest[..<percentSign]) else { return nil }
            let summary: String
            if let colon = rest.range(of: "): ") {
                summary = String(rest[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
            } else {
                summary = ""
            }
            return .bootstrap(percent: min(100, max(0, percent)), summary: summary)
        }
        if line.contains("Opened Socks listener"), let colon = line.lastIndex(of: ":"),
           let port = Int(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)),
           (1...65535).contains(port) {
            return .socksListening(port: port)
        }
        if line.contains("Could not bind to"), line.contains("Address already in use") {
            return .portInUse
        }
        if let err = line.range(of: "[err] ") {
            return .problem(String(line[err.upperBound...]).trimmingCharacters(in: .whitespaces))
        }
        // "[warn] Problem bootstrapping. Stuck at 14% (handshake_done): Handshake finished with a
        // relay to build circuits. (Connection refused; CONNECTREFUSED; count 1; ...)"
        if line.contains("[warn] Problem bootstrapping"), let stuck = line.range(of: "Stuck at "),
           let percentSign = line[stuck.upperBound...].firstIndex(of: "%") {
            let percent = line[stuck.upperBound..<percentSign]
            var message = "Stuck at \(percent)%"
            if let open = line.range(of: " (", options: .backwards), open.lowerBound > percentSign {
                let reason = line[open.upperBound...].prefix { $0 != ";" && $0 != ")" }
                if !reason.isEmpty { message += ": \(reason)" }
            }
            return .problem(message)
        }
        return nil
    }
}
