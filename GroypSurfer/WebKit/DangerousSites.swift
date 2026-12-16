import Foundation
import os

private let log = Logger(subsystem: "GroypSurfer", category: "DangerousSites")

/// Why a site is on a dangerous-site list.
enum SiteDanger: String, Equatable {
    case phishing
    case malware
}

/// Groyp Surfer's own phishing and malware check, ported from the Chromium build: two public domain lists
/// from malware-filter (built from OpenPhish, IPThreat and PhishTank, and from abuse.ch's URLhaus),
/// downloaded about every 12 hours and checked on this Mac. Nothing about the pages you open
/// leaves the browser. WebKit's own fraudulent-website warning stays on alongside it.
///
/// The lists are only fetched once a profile with Block dangerous sites on has opened a page, and
/// stop refreshing when no such profile has for 12 hours. Offline, the copy on disk keeps working.
@MainActor
final class DangerousSites {
    static let shared = DangerousSites(directory: AppSupport.directory.appendingPathComponent("DangerousSites", isDirectory: true))

    struct Source {
        let file: String
        let url: URL
        let danger: SiteDanger
    }

    nonisolated static let sources: [Source] = [
        Source(file: "phishing-domains.txt",
               url: URL(string: "https://malware-filter.gitlab.io/malware-filter/phishing-filter-domains.txt")!,
               danger: .phishing),
        Source(file: "malware-domains.txt",
               url: URL(string: "https://malware-filter.gitlab.io/malware-filter/urlhaus-filter-domains-online.txt")!,
               danger: .malware),
    ]

    /// The lists say they expire after 12 hours.
    nonisolated static let refreshInterval: TimeInterval = 12 * 3600
    /// How often to look at the copies' age. Short, so a Mac that slept past a refresh catches up.
    nonisolated static let checkInterval: TimeInterval = 30 * 60
    /// A body outside these sizes is an error page or something else, not a list.
    nonisolated static let minBytes = 100
    nonisolated static let maxBytes = 32 * 1024 * 1024

    private let directory: URL
    private var lists: [SiteDanger: Set<String>] = [:]
    private var started = false
    private var timer: Timer?
    private var downloading: Set<String> = []
    /// The last time a profile with the setting on asked. Refreshes stop when nobody has for a while.
    private var lastUsed = Date.distantPast
    /// "profile host" pairs let through with Visit anyway. Kept until quit.
    private var bypassed: Set<String> = []

    init(directory: URL) {
        self.directory = directory
    }

    /// Hosts on each list, for Settings and tests.
    var count: Int { lists.values.reduce(0) { $0 + $1.count } }

    /// Uses these lists and never loads or downloads any. For tests.
    func useLists(_ lists: [SiteDanger: Set<String>]) {
        self.lists = lists
        started = true
    }

    // MARK: Checking

    /// Loads the copies on disk and starts the refresh timer. Safe to call often.
    func start() {
        lastUsed = Date()
        guard !started else { return }
        started = true
        let directory = directory
        Task.detached(priority: .userInitiated) { [weak self] in
            for source in Self.sources {
                let file = directory.appendingPathComponent(source.file)
                guard let data = try? Data(contentsOf: file) else { continue }
                let hosts = Self.parse(String(decoding: data, as: UTF8.self))
                await self?.install(hosts, for: source, from: "cache")
            }
            await self?.refreshIfDue()
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshIfDue() }
        }
        timer?.tolerance = 60
    }

    /// Why `url`'s host is listed, or nil. A host matches when it or a domain it is under is on a
    /// list, so `login.evil.example` matches `evil.example`. A host someone let through for this
    /// profile with Visit anyway is never reported.
    func danger(for url: URL, profile: BrowserProfile) -> SiteDanger? {
        start()
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty else { return nil }
        guard let danger = Self.danger(of: host, in: lists) else { return nil }
        return bypassed.contains(Self.bypassKey(host, profile)) ? nil : danger
    }

    /// Visit anyway: `host` loads in this profile until Groyp Surfer quits.
    func bypass(_ host: String, profile: BrowserProfile) {
        bypassed.insert(Self.bypassKey(host, profile))
    }

    nonisolated static func bypassKey(_ host: String, _ profile: BrowserProfile) -> String {
        profile.rawValue + " " + normalized(host)
    }

    /// Phishing first, as the Chromium build reports it.
    nonisolated static func danger(of host: String, in lists: [SiteDanger: Set<String>]) -> SiteDanger? {
        for danger in [SiteDanger.phishing, .malware] {
            if let hosts = lists[danger], isListed(host, in: hosts) { return danger }
        }
        return nil
    }

    /// The host and each domain above it, but not a bare top-level domain: `a.b.example.com`
    /// checks `a.b.example.com`, `b.example.com` and `example.com`, never `com`. An IP address is
    /// only checked whole.
    nonisolated static func isListed(_ host: String, in hosts: Set<String>) -> Bool {
        var candidate = Substring(normalized(host))
        if hosts.contains(String(candidate)) { return true }
        if RegistrableDomain.isIPAddress(String(candidate)) { return false }
        while let dot = candidate.firstIndex(of: ".") {
            let parent = candidate[candidate.index(after: dot)...]
            guard parent.contains(".") else { break }
            if hosts.contains(String(parent)) { return true }
            candidate = parent
        }
        return false
    }

    nonisolated static func normalized(_ host: String) -> String {
        var host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        while host.hasSuffix(".") { host.removeLast() }
        return host
    }

    /// One host per line. `#` and `!` lines are comments.
    nonisolated static func parse(_ text: String) -> Set<String> {
        var hosts = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            let entry = line.trimmingCharacters(in: .whitespaces)
            guard !entry.isEmpty, !entry.hasPrefix("#"), !entry.hasPrefix("!") else { continue }
            hosts.insert(entry.lowercased())
        }
        return hosts
    }

    // MARK: Downloading

    private func install(_ hosts: Set<String>, for source: Source, from origin: String) {
        guard !hosts.isEmpty else { return }
        lists[source.danger] = hosts
        log.info("\(source.danger.rawValue, privacy: .public) list: \(hosts.count) hosts from \(origin, privacy: .public)")
    }

    /// Downloads each list whose copy on disk is missing or older than 12 hours.
    private func refreshIfDue() {
        guard Date().timeIntervalSince(lastUsed) < Self.refreshInterval else { return }
        for source in Self.sources where !downloading.contains(source.file) {
            let file = directory.appendingPathComponent(source.file)
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, Date().timeIntervalSince(modified) < Self.refreshInterval, lists[source.danger] != nil { continue }
            downloading.insert(source.file)
            let directory = directory
            Task.detached(priority: .utility) { [weak self] in
                let hosts = await Self.download(source, into: directory)
                await self?.finishDownload(source, hosts: hosts)
            }
        }
    }

    private func finishDownload(_ source: Source, hosts: Set<String>?) {
        downloading.remove(source.file)
        if let hosts { install(hosts, for: source, from: "download") }
    }

    /// A session with no cookies, cache or credentials, so the download says nothing about you.
    nonisolated static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config)
    }

    /// Fetches one list and saves it. Nil when offline or the body doesn't look like a list, in
    /// which case the copy on disk stays as it was.
    nonisolated static func download(_ source: Source, into directory: URL) async -> Set<String>? {
        let session = session()
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(from: source.url)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  data.count >= minBytes, data.count <= maxBytes else {
                log.error("\(source.file, privacy: .public): unexpected response")
                return nil
            }
            let hosts = parse(String(decoding: data, as: UTF8.self))
            guard !hosts.isEmpty else { return nil }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent(source.file), options: .atomic)
            return hosts
        } catch {
            log.error("\(source.file, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
