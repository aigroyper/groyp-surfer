import AppKit
import Combine
import Network
import WebKit
import os

private let torLog = Logger(subsystem: "GroypSurfer", category: "Tor")

/// Runs the bundled tor for Private windows with Tor, and makes the data stores those windows
/// load through.
///
/// Failing closed is the point of the design. Groyp Surfer picks tor's SOCKS port itself, once per
/// launch, before any Tor window exists, and every Tor data store is pointed at it from the
/// moment it is made. There is never a moment when a Tor store has no proxy, and WebKit is told
/// not to fall back to a direct connection. Until tor listens on that port every load is refused
/// by the system; on top of that, Tor windows hold navigation until tor reports 100%.
///
/// Host names go to tor, not to the Mac's resolver: WebKit hands a SOCKS v5 proxy the name
/// (address type 3) and lets the proxy resolve it, which is why `.onion` addresses load and DNS
/// stays inside Tor. `TorWebKitTests` checks both: check.torproject.org reports a Tor exit, and an
/// onion address (which only tor can resolve) loads.
@MainActor
final class TorLauncher: ObservableObject {
    static let shared = TorLauncher()

    enum State: Equatable {
        case stopped
        /// Connecting: tor's bootstrap percentage and what it is doing.
        case starting(percent: Int, status: String)
        case ready
        case failed(String)
    }

    @Published private(set) var state: State = .stopped
    /// tor's last lines, for diagnosis. Tests read it to check tor never warned that an
    /// application handed it a bare IP address (which would mean a DNS lookup outside Tor).
    private(set) var recentLog: [String] = []

    var isReady: Bool { state == .ready }

    /// `Contents/Resources/GroypSurferTor`, or nil when this build was made without Tor
    /// (scripts/bundle-tor.sh couldn't get the tarball).
    static var torDirectory: URL? {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("GroypSurferTor", isDirectory: true),
              FileManager.default.isExecutableFile(atPath: dir.appendingPathComponent("tor").path) else { return nil }
        return dir
    }

    static var isAvailable: Bool { torDirectory != nil }

    /// Tor's folder: its cached consensus and keys. Inside the app's container.
    static var dataDirectory: URL { AppSupport.directory.appendingPathComponent("Tor", isDirectory: true) }

    /// The SOCKS port for this launch. Picked before the first Tor store exists and kept, so a
    /// restart with other bridges doesn't strand open pages on an old port.
    private(set) var socksPort: Int = 0
    private var process: Process?
    /// Bumped on every start and stop. Log lines and exits from an older tor are ignored.
    private var generation = 0
    private var listening = false
    private var lastProblem: String?
    /// tor quit because another program took its port. It is started again once, on a new port.
    private var portTaken = false
    private var portRetries = 0
    /// Every Tor data store made this launch, so a new port reaches all of them.
    private let stores = NSHashTable<WKWebsiteDataStore>.weakObjects()
    private var quitObserver: NSObjectProtocol?
    private var bridgeWatch: AnyCancellable?

    private init() {
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    // MARK: Data stores

    /// A fresh, throwaway store that loads only through tor. Each one sends its own SOCKS user
    /// name, so tor gives each Tor window its own circuits (IsolateSOCKSAuth).
    func makeDataStore() -> WKWebsiteDataStore {
        let store = WKWebsiteDataStore.nonPersistent()
        let isolation = UUID().uuidString
        objc_setAssociatedObject(store, &Self.isolationKey, isolation, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        stores.add(store)
        point(store, at: ensurePort())
        return store
    }

    /// True for a store made by `makeDataStore`. Web views on such a store get the Tor
    /// hardening in `WebViewFactory`.
    func isTorStore(_ store: WKWebsiteDataStore) -> Bool { stores.contains(store) }

    private static var isolationKey: UInt8 = 0

    private func point(_ store: WKWebsiteDataStore, at port: Int) {
        store.proxyConfigurations = [Self.proxy(port: port, isolation: objc_getAssociatedObject(store, &Self.isolationKey) as? String)]
    }

    /// SOCKS v5 to tor on loopback. No failover: if tor isn't there, the load fails.
    nonisolated static func proxy(port: Int, isolation: String?) -> ProxyConfiguration {
        // A port that can't be represented would be a bug; port 9 (discard) refuses connections.
        let endpointPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? 9
        var proxy = ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: endpointPort))
        proxy.allowFailover = false
        if let isolation { proxy.applyCredential(username: isolation, password: "groyp") }
        return proxy
    }

    /// For the few fetches Groyp Surfer makes itself on a Tor window's behalf (Copy Image, Save
    /// Image): through tor, with no cookies or cache. Like the stores, it fails while tor isn't
    /// listening instead of going direct.
    func makeURLSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.proxyConfigurations = [Self.proxy(port: ensurePort(), isolation: UUID().uuidString)]
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 60
        return URLSession(configuration: config)
    }

    /// `base` sent through tor on the same circuits as `store` (its SOCKS user name), so a fetch
    /// Groyp Surfer makes for a Tor window looks like that window. Used by Site Map. A store that
    /// isn't a Tor store gets a circuit of its own.
    func routeThroughTor(_ base: URLSessionConfiguration, like store: WKWebsiteDataStore?) -> URLSessionConfiguration {
        let isolation = store.flatMap { objc_getAssociatedObject($0, &Self.isolationKey) as? String } ?? UUID().uuidString
        base.proxyConfigurations = [Self.proxy(port: ensurePort(), isolation: isolation)]
        return base
    }

    /// The SOCKS port tor is (or will be) told to listen on. Changes only if another program took it.
    var currentPort: Int { ensurePort() }

    private func ensurePort() -> Int {
        if socksPort == 0 { socksPort = Self.freeLoopbackPort() ?? 9 }
        return socksPort
    }

    /// A port nothing on 127.0.0.1 listens on right now, from the system's ephemeral range.
    nonisolated static func freeLoopbackPort() -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else { return nil }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard named == 0 else { return nil }
        let port = Int(UInt16(bigEndian: addr.sin_port))
        return port > 0 ? port : nil
    }

    // MARK: Running tor

    /// Starts tor unless it is already starting or running.
    func start() {
        switch state {
        case .starting, .ready: return
        case .stopped, .failed: break
        }
        watchBridgeSettings()
        generation += 1
        let generation = generation
        listening = false
        lastProblem = nil
        portTaken = false
        guard let torDirectory = Self.torDirectory else {
            state = .failed("Tor isn’t in this copy of Groyp Surfer. Build it again with the Tor download available (scripts/bundle-tor.sh).")
            return
        }
        state = .starting(percent: 0, status: "Starting Tor…")
        let settings = TorSettings.shared
        let ptConfig = try? Data(contentsOf: torDirectory.appendingPathComponent("pluggable_transports/pt_config.json"))
        let bridges = TorConfig.bridges(for: settings.bridges, custom: settings.customBridges, ptConfig: ptConfig)
        if settings.bridges != .none && bridges.isEmpty {
            state = .failed(settings.bridges == .custom
                ? "Add at least one bridge line in Settings ▸ Privacy ▸ Tor, or pick another bridge."
                : "This copy of Groyp Surfer has no \(settings.bridges.label) bridges.")
            return
        }
        let port = ensurePort()
        let dataDirectory = Self.dataDirectory
        do {
            try Self.prepare(dataDirectory)
            let torrc = TorConfig.torrc(paths: .init(dataDirectory: dataDirectory.path, torDirectory: torDirectory.path),
                                        socksPort: port, ownerPID: ProcessInfo.processInfo.processIdentifier,
                                        bridges: bridges)
            let torrcURL = dataDirectory.appendingPathComponent("torrc")
            let defaultsURL = dataDirectory.appendingPathComponent("torrc-defaults")
            try torrc.write(to: torrcURL, atomically: true, encoding: .utf8)
            try "".write(to: defaultsURL, atomically: true, encoding: .utf8)

            let process = Process()
            process.executableURL = torDirectory.appendingPathComponent("tor")
            process.arguments = ["-f", torrcURL.path, "--defaults-torrc", defaultsURL.path]
            // The transport plugin paths in the torrc are relative to this.
            process.currentDirectoryURL = torDirectory
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            let buffer = LineBuffer()
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                if chunk.isEmpty { handle.readabilityHandler = nil; return }
                let lines = buffer.append(chunk)
                guard !lines.isEmpty else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { for line in lines { self?.handle(line, generation: generation) } }
                }
            }
            process.terminationHandler = { [weak self] ended in
                let status = ended.terminationStatus
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.exited(status: status, generation: generation) }
                }
            }
            try process.run()
            self.process = process
            torLog.info("tor started, SOCKS port \(port), bridges \(settings.bridges.rawValue, privacy: .public)")
        } catch {
            state = .failed("Couldn’t start Tor: \(error.localizedDescription)")
        }
    }

    /// Stops tor and starts it again with the current settings.
    func restart() {
        stop()
        start()
    }

    /// Stops tor. Open Tor windows stay open; their loads fail until tor is back.
    func stop() {
        generation += 1
        listening = false
        if let process, process.isRunning { process.terminate() }
        process = nil
        state = .stopped
    }

    /// Restarts a running tor when the bridge choice changes. Custom lines apply when the
    /// settings card's button saves them, so typing doesn't restart tor on every key.
    private func watchBridgeSettings() {
        guard bridgeWatch == nil else { return }
        bridgeWatch = TorSettings.shared.$bridges
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.state != .stopped else { return }
                self.restart()
            }
    }

    /// Tor won't use a data folder others can read.
    private static func prepare(_ directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    private func handle(_ line: String, generation: Int) {
        guard generation == self.generation else { return }
        recentLog.append(line)
        if recentLog.count > 300 { recentLog.removeFirst(recentLog.count - 300) }
        #if DEBUG
        torLog.debug("tor: \(line, privacy: .public)")
        #endif
        guard let event = TorConfig.parse(line) else { return }
        switch event {
        case .socksListening(let port):
            listening = port == socksPort
        case .bootstrap(let percent, let summary):
            if percent >= 100 && listening {
                portRetries = 0
                state = .ready
            } else {
                state = .starting(percent: percent, status: summary.isEmpty ? "Connecting to Tor…" : summary)
            }
        case .portInUse:
            // Another program took the port between picking it and tor binding it. Pick another;
            // every Tor store moves with it, and tor is started again on it.
            torLog.error("SOCKS port \(self.socksPort) was taken")
            socksPort = Self.freeLoopbackPort() ?? 9
            for store in stores.allObjects { point(store, at: socksPort) }
            portTaken = true
            lastProblem = "Another program took Tor’s port. Try again."
        case .problem(let message):
            if !portTaken { lastProblem = message }
            if case .starting(let percent, _) = state {
                state = .starting(percent: percent, status: message)
            }
        }
    }

    private func exited(status: Int32, generation: Int) {
        guard generation == self.generation else { return }
        process = nil
        listening = false
        torLog.error("tor exited with status \(status)")
        state = .failed(lastProblem ?? "Tor stopped unexpectedly.")
        if portTaken && portRetries < 1 {
            portRetries += 1
            start()
        }
    }
}

/// Splits tor's output into lines. Only touched from the pipe's handler, one chunk at a time.
private final class LineBuffer: @unchecked Sendable {
    private var data = Data()

    func append(_ chunk: Data) -> [String] {
        data.append(chunk)
        var lines: [String] = []
        while let newline = data.firstIndex(of: 0x0A) {
            lines.append(String(decoding: data[data.startIndex..<newline], as: UTF8.self))
            data.removeSubrange(data.startIndex...newline)
        }
        return lines
    }
}
