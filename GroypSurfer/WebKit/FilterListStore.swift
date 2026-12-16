import CryptoKit
import Foundation

/// Downloads the filter lists turned on and keeps the last good copy of each in
/// Application Support/Parallax/FilterLists. Shared by every profile: a list is the same file
/// whoever uses it. Lists are checked about once a day; a failed download is tried again after
/// an hour and the copy already on disk stays in use.
///
/// Requests go through an ephemeral session with no cookies or cache, so a list publisher
/// sees one anonymous fetch a day.
@MainActor
final class FilterListStore: ObservableObject {
    static let shared = FilterListStore()

    struct ListState: Codable, Equatable {
        /// The last download that worked.
        var updated: Date?
        var lastAttempt: Date?
        /// Why the last download failed, in plain words; nil once one works.
        var error: String?
        /// Lines turned into rules the last time the list was converted.
        var rules: Int?
    }

    /// What the compiled lists hold, for Settings.
    enum Status: Equatable {
        case idle
        case preparing
        case ready(rules: Int, lists: Int)
        case failed(String)
    }

    @Published private(set) var states: [String: ListState] = [:]
    @Published private(set) var downloading: Set<String> = []
    /// Bumped when list files change, so rule lists are rebuilt from them.
    @Published private(set) var revision = 0
    @Published var status: Status = .idle

    nonisolated let directory: URL
    /// Off under XCTest unless a test turns it on, so unit tests don't reach the network.
    var downloadsEnabled: Bool

    nonisolated static let updateInterval: TimeInterval = 24 * 3600
    nonisolated static let retryInterval: TimeInterval = 3600
    /// Larger than any list offered (AdGuard Base is about 5 MB); stops a bad response early.
    nonisolated static let maxListBytes = 40 * 1024 * 1024

    private var wanted: [ObjectIdentifier: Set<String>] = [:]
    private var timer: Timer?
    private var checkTask: Task<Void, Never>?
    private var changedSinceLastBatch = false

    init(directory: URL? = nil) {
        let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        self.directory = directory ?? (testing
            ? FileManager.default.temporaryDirectory.appendingPathComponent("GroypSurferFilterLists-\(UUID().uuidString)", isDirectory: true)
            : AppSupport.directory.appendingPathComponent("FilterLists", isDirectory: true))
        downloadsEnabled = !testing
        states = Self.loadStates(from: self.directory)
    }

    // MARK: Wanted lists

    /// Records the lists `owner` (one window's rule host) uses, and fetches any that are missing
    /// or due. Each window reports its own, so a list another profile still uses stays fresh.
    func want(_ ids: [String], by owner: AnyObject) {
        wanted[ObjectIdentifier(owner)] = Set(ids)
        startTimer()
        scheduleCheck()
    }

    func release(_ owner: AnyObject) {
        release(ObjectIdentifier(owner))
    }

    func release(_ owner: ObjectIdentifier) {
        wanted.removeValue(forKey: owner)
    }

    /// Checks shortly after windows open or settings change, once for all of them. Lists already
    /// on disk are in use meanwhile, so launch doesn't wait on the network.
    private func scheduleCheck() {
        guard downloadsEnabled, checkTask == nil else { return }
        let missing = allWanted.contains { !FileManager.default.fileExists(atPath: fileURL(for: $0).path) }
        checkTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: missing ? 300_000_000 : 5_000_000_000)
            self?.checkTask = nil
            self?.checkForUpdates(force: false)
        }
    }

    private var allWanted: Set<String> { wanted.values.reduce(into: Set()) { $0.formUnion($1) } }

    /// Downloads every list in use now, fresh or not (Settings ▸ Update lists now).
    func updateNow() {
        checkForUpdates(force: true)
    }

    private func startTimer() {
        guard timer == nil, downloadsEnabled else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.retryInterval / 4, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkForUpdates(force: false) }
        }
    }

    func checkForUpdates(force: Bool) {
        guard downloadsEnabled else { return }
        let now = Date()
        for id in allWanted.sorted() where !downloading.contains(id) {
            guard let list = FilterListCatalog.list(id: id) else { continue }
            let state = states[id] ?? ListState()
            if !force {
                let hasFile = FileManager.default.fileExists(atPath: fileURL(for: id).path)
                let fresh = hasFile && state.updated.map { now.timeIntervalSince($0) < Self.updateInterval } == true
                let waiting = state.error != nil && state.lastAttempt.map { now.timeIntervalSince($0) < Self.retryInterval } == true
                if fresh || waiting { continue }
            }
            download(list)
        }
    }

    private func download(_ list: FilterList) {
        downloading.insert(list.id)
        let directory = directory
        Task.detached(priority: .utility) {
            let result = await Self.fetchList(list, into: directory)
            await MainActor.run { self.finish(list.id, result) }
        }
    }

    private func finish(_ id: String, _ result: Result<Bool, Error>) {
        downloading.remove(id)
        var state = states[id] ?? ListState()
        state.lastAttempt = Date()
        switch result {
        case .success(let changed):
            state.updated = Date()
            state.error = nil
            if changed { changedSinceLastBatch = true }
        case .failure(let error):
            state.error = (error as? FilterListError)?.message ?? Self.describe(error)
        }
        states[id] = state
        saveStates()
        // Rebuild once a batch of downloads is done, not after each list.
        if downloading.isEmpty && changedSinceLastBatch {
            changedSinceLastBatch = false
            revision += 1
        }
    }

    /// Notes how many rules each list gave the last time it was converted.
    func noteRuleCounts(_ counts: [String: Int]) {
        for (id, count) in counts { states[id, default: ListState()].rules = count }
        saveStates()
    }

    // MARK: Files

    nonisolated func fileURL(for id: String) -> URL {
        directory.appendingPathComponent(id + ".txt")
    }

    nonisolated static func includeFileName(listID: String, url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return listID + "-inc-" + digest.prefix(8).map { String(format: "%02x", $0) }.joined() + ".txt"
    }

    /// An `!#include` target: relative to the including file and on the same host and scheme.
    nonisolated static func includeURL(_ path: String, base: URL) -> URL? {
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL,
              url.scheme == base.scheme, url.host()?.lowercased() == base.host()?.lowercased() else { return nil }
        return url
    }

    /// The list's text as last downloaded, with a resolver for its `!#include` files.
    nonisolated static func cached(_ list: FilterList, in directory: URL) -> (text: String, include: FilterListConverter.IncludeResolver)? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(list.id + ".txt")),
              let text = decode(data) else { return nil }
        return (text, { path, base in
            guard let url = Self.includeURL(path, base: base),
                  let data = try? Data(contentsOf: directory.appendingPathComponent(Self.includeFileName(listID: list.id, url: url))),
                  let text = Self.decode(data) else { return nil }
            return (url, text)
        })
    }

    /// A digest of everything on disk for the list (the file and its includes), or nil when it
    /// hasn't been downloaded. Names the compiled rule lists, so they are reused while it's the same.
    nonisolated static func digest(of list: FilterList, in directory: URL) -> String? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(list.id + ".txt")) else { return nil }
        var hasher = SHA256()
        hasher.update(data: data)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasPrefix(list.id + "-inc-") && $0.hasSuffix(".txt") }
            .sorted()
        for name in names {
            hasher.update(data: Data(name.utf8))
            if let include = try? Data(contentsOf: directory.appendingPathComponent(name)) { hasher.update(data: include) }
        }
        return hasher.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func decode(_ data: Data) -> String? {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    // MARK: Download

    enum FilterListError: Error {
        case http(Int)
        case tooLarge
        case notAList

        var message: String {
            switch self {
            case .http(let code): "The server answered \(code)."
            case .tooLarge: "The list is larger than \(FilterListStore.maxListBytes / 1_048_576) MB."
            case .notAList: "The download wasn't a filter list."
            }
        }
    }

    nonisolated static func describe(_ error: Error) -> String {
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost: return "Not connected to the internet."
            case .timedOut: return "The download timed out."
            case .cannotFindHost, .dnsLookupFailed: return "Couldn't find the list's server."
            default: break
            }
        }
        return "Couldn't download the list."
    }

    nonisolated static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 180
        return URLSession(configuration: configuration)
    }

    /// Downloads one list and the files it includes into `directory`. Success says whether
    /// anything on disk changed. On failure nothing is replaced.
    nonisolated static func fetchList(_ list: FilterList, into directory: URL) async -> Result<Bool, Error> {
        let session = session()
        defer { session.finishTasksAndInvalidate() }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let text = try await fetchText(list.url, session: session)
            var changed = write(text, to: directory.appendingPathComponent(list.id + ".txt"))
            changed = await fetchIncludes(of: text, base: list.url, listID: list.id, into: directory,
                                          depth: 1, session: session) || changed
            return .success(changed)
        } catch {
            return .failure(error)
        }
    }

    /// Follows `!#include` lines up to `FilterListConverter.maxIncludeDepth` deep. A failed
    /// include keeps its last copy, and the list itself still counts as updated.
    private nonisolated static func fetchIncludes(of text: String, base: URL, listID: String, into directory: URL,
                                                  depth: Int, session: URLSession) async -> Bool {
        guard depth <= FilterListConverter.maxIncludeDepth else { return false }
        var changed = false
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("!#include ") {
            let path = line.dropFirst(10).trimmingCharacters(in: .whitespaces)
            guard let url = includeURL(path, base: base),
                  let included = try? await fetchText(url, session: session) else { continue }
            changed = write(included, to: directory.appendingPathComponent(includeFileName(listID: listID, url: url))) || changed
            changed = await fetchIncludes(of: included, base: url, listID: listID, into: directory,
                                          depth: depth + 1, session: session) || changed
        }
        return changed
    }

    nonisolated static func fetchText(_ url: URL, session: URLSession) async throws -> String {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpShouldHandleCookies = false
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FilterListError.http(http.statusCode)
        }
        if response.expectedContentLength > Int64(maxListBytes) { throw FilterListError.tooLarge }
        var text = ""
        var size = 0
        for try await line in bytes.lines {
            size += line.utf8.count + 1
            if size > maxListBytes { throw FilterListError.tooLarge }
            text += line
            text += "\n"
        }
        guard looksLikeFilterList(text) else { throw FilterListError.notAList }
        return text
    }

    /// Not an HTML error or captive-portal page.
    nonisolated static func looksLikeFilterList(_ text: String) -> Bool {
        let start = text.prefix(512).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !start.isEmpty && !start.hasPrefix("<!doctype") && !start.hasPrefix("<html") && !start.hasPrefix("<?xml")
    }

    /// Replaces the file only when the text differs. True when it did.
    @discardableResult
    nonisolated static func write(_ text: String, to url: URL) -> Bool {
        let data = Data(text.utf8)
        if let old = try? Data(contentsOf: url), old == data { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    // MARK: State

    private nonisolated static func stateURL(in directory: URL) -> URL {
        directory.appendingPathComponent("state.json")
    }

    private nonisolated static func loadStates(from directory: URL) -> [String: ListState] {
        guard let data = try? Data(contentsOf: stateURL(in: directory)),
              let states = try? JSONDecoder().decode([String: ListState].self, from: data) else { return [:] }
        return states
    }

    private func saveStates() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(states) {
            try? data.write(to: Self.stateURL(in: directory), options: .atomic)
        }
    }

    // MARK: For tests

    /// Puts a list's text in place as if it had been downloaded.
    func install(_ text: String, for id: String, includes: [URL: String] = [:]) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Self.write(text, to: fileURL(for: id))
        for (url, text) in includes {
            Self.write(text, to: directory.appendingPathComponent(Self.includeFileName(listID: id, url: url)))
        }
        states[id, default: ListState()].updated = Date()
        revision += 1
    }
}
