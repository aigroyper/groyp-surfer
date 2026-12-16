import Foundation

/// Chrome's Memory Saver rules that apply to every window at once.
///
/// - Timer: a background tab sleeps after the time in Settings ▸ Performance (`TabStore.sleepIdleTabs`).
/// - Low memory: when macOS says memory is critically short, one background tab sleeps, the one
///   unused longest, then another every few seconds while it stays critical. A tab used in the
///   last 10 minutes is left alone, as in Chrome's urgent discarding. A memory warning, which comes
///   much more often, sleeps nothing: it can offer to sleep the heaviest background tabs instead.
enum MemorySaver {
    /// macOS memory pressure, as `DispatchSource.makeMemoryPressureSource` reports it.
    enum Pressure: Equatable { case normal, warning, critical }

    /// A tab used this recently is not slept for low memory (Chrome's urgent protection time).
    static let urgentProtection: TimeInterval = 10 * 60
    /// While memory stays critical, one more tab sleeps this often.
    static let criticalInterval: TimeInterval = 5
    /// At most one low-memory offer this often, across windows.
    static let offerInterval: TimeInterval = 15 * 60
    /// The heaviest tabs a low-memory offer sleeps.
    static let offerLimit = 3
    /// The offer is made only when the background tabs it would sleep hold this much.
    static let offerMinimumBytes: UInt64 = 300_000_000
    /// After waking a tab, the next "memory freed" notice waits at least this long.
    static let wakeNoticeInterval: TimeInterval = 5 * 60

    struct Candidate: Equatable {
        let id: UUID
        let lastActiveAt: Date
    }

    /// The tab to sleep when memory is critically short: of the tabs allowed to sleep, the one used
    /// longest ago, if that was at least `urgentProtection` ago.
    static func pressureVictim(_ candidates: [Candidate], now: Date) -> UUID? {
        candidates
            .filter { now.timeIntervalSince($0.lastActiveAt) >= urgentProtection }
            .min { $0.lastActiveAt < $1.lastActiveAt }?
            .id
    }

    /// The tabs a low-memory offer sleeps: the heaviest few, when together they are worth it.
    static func offer(_ sizes: [(id: UUID, bytes: UInt64)]) -> (ids: [UUID], bytes: UInt64)? {
        let top = sizes.sorted { $0.bytes > $1.bytes }.prefix(offerLimit)
        let total = top.reduce(UInt64(0)) { $0 + $1.bytes }
        guard !top.isEmpty, total >= offerMinimumBytes else { return nil }
        return (top.map(\.id), total)
    }

    /// The pressure an event from a memory-pressure source describes.
    static func pressure(_ event: DispatchSource.MemoryPressureEvent) -> Pressure {
        if event.contains(.critical) { return .critical }
        if event.contains(.warning) { return .warning }
        return .normal
    }
}
