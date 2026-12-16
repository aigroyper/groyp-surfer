import CryptoKit
import Foundation
import os

private let shieldsLog = Logger(subsystem: "GroypSurfer", category: "FilterLists")

/// The downloaded filter lists as WebKit rule lists, for one profile's settings.
///
/// The compiled lists are named by a digest of everything that goes into them (the converter
/// version, the level, cosmetic filtering, the allowed sites and every list file), so a launch
/// with nothing changed only looks them up. `AdBlockRules.updateGroup` does the looking up and
/// compiling; this type says what to call them and how to build them.
enum FilterListRules {
    static let group = "parallax.shields"

    struct Config: Hashable {
        var lists: [FilterList]
        var options: FilterListConverter.Options
        var exceptions: [String]
    }

    /// The name of `config`'s compiled lists, or nil when none of its lists is downloaded yet.
    /// Reads the list files, so call it off the main thread.
    nonisolated static func key(for config: Config, directory: URL) -> String? {
        guard let inputs = inputsDigest(config, directory: directory) else { return nil }
        var hasher = SHA256()
        hasher.update(data: Data(inputs.utf8))
        hasher.update(data: Data(WebAdBlock.normalizedExceptions(config.exceptions).joined(separator: ",").utf8))
        return hex(hasher.finalize(), bytes: 10)
    }

    /// Everything but the allowed sites: when only those change, the converted rules are reused
    /// and only the last rule of each list differs.
    private nonisolated static func inputsDigest(_ config: Config, directory: URL) -> String? {
        var hasher = SHA256()
        hasher.update(data: Data("v\(FilterListConverter.version)|\(config.options.level.rawValue)|\(config.options.cosmetic)".utf8))
        var found = false
        for list in config.lists {
            guard let digest = FilterListStore.digest(of: list, in: directory) else { continue }
            found = true
            hasher.update(data: Data("|\(list.id)=\(digest)".utf8))
        }
        return found ? hex(hasher.finalize(), bytes: 16) : nil
    }

    private nonisolated static func hex(_ digest: SHA256.Digest, bytes: Int) -> String {
        digest.prefix(bytes).map { String(format: "%02x", $0) }.joined()
    }

    struct Built {
        var parts: [(json: String, rules: Int)]
        var rulesPerList: [String: Int]
        var stats: FilterListConverter.Stats
    }

    private static let cacheLock = NSLock()
    /// The last conversion, so allowing a few sites in a row doesn't parse every list again.
    /// Tens of megabytes, so it's let go a couple of minutes after its last use.
    nonisolated(unsafe) private static var lastBands: (key: String, bands: FilterListConverter.Bands,
                                                       rulesPerList: [String: Int], stats: FilterListConverter.Stats)?
    nonisolated(unsafe) private static var lastBandsUse = Date.distantPast
    private static let keepBands: TimeInterval = 120

    private nonisolated static func noteBandsUsed() {
        cacheLock.lock()
        lastBandsUse = Date()
        cacheLock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + keepBands + 1) {
            cacheLock.lock()
            if Date().timeIntervalSince(lastBandsUse) >= keepBands { lastBands = nil }
            cacheLock.unlock()
        }
    }

    /// Converts the downloaded lists and splits them into WebKit lists. Slow; off the main thread.
    nonisolated static func build(_ config: Config, directory: URL) throws -> Built {
        let start = Date()
        guard let inputs = inputsDigest(config, directory: directory) else { throw AdBlockRules.CompileError.empty }
        cacheLock.lock()
        let cached = lastBands?.key == inputs ? lastBands : nil
        cacheLock.unlock()
        let bands: FilterListConverter.Bands
        let rulesPerList: [String: Int]
        let stats: FilterListConverter.Stats
        if let cached {
            (bands, rulesPerList, stats) = (cached.bands, cached.rulesPerList, cached.stats)
        } else {
            var converter = FilterListConverter(options: config.options)
            for list in config.lists {
                guard let file = FilterListStore.cached(list, in: directory) else { continue }
                converter.add(file.text, listID: list.id, url: list.url, include: file.include)
            }
            bands = converter.convert()
            (rulesPerList, stats) = (converter.rulesPerList, converter.stats)
            cacheLock.lock()
            lastBands = (inputs, bands, rulesPerList, stats)
            cacheLock.unlock()
        }
        noteBandsUsed()
        let parts = FilterListConverter.parts(bands, siteExceptions: config.exceptions)
            .map { (json: ContentBlockerRule.json($0), rules: $0.count) }
        guard !parts.isEmpty, bands.count > 0 else { throw AdBlockRules.CompileError.empty }
        let total = parts.reduce(0) { $0 + $1.rules }
        shieldsLog.info("Converted \(config.lists.count) filter lists in \(Date().timeIntervalSince(start), format: .fixed(precision: 2)) s: \(total) rules in \(parts.count) lists. \(stats.summary, privacy: .public)")
        return Built(parts: parts, rulesPerList: rulesPerList, stats: stats)
    }
}
