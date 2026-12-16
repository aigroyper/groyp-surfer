import Foundation

/// Two to four tabs shown side by side in one window, as in Arc's Split View.
///
/// The panes run left to right in the order their tabs sit in the strip, so dragging a tab
/// in the strip also moves its pane. Each tab keeps its own share of the width.
struct TabSplit: Identifiable, Equatable {
    var id = UUID()
    /// Members, in no particular order. The strip order decides where each pane goes.
    var tabIDs: [UUID]
    /// Each member's share of the width. Shares are normalised when they are read.
    var widths: [UUID: Double] = [:]

    static let maxPanes = 4
    /// The narrowest a pane may be dragged, as a share of the whole width.
    static let minShare = 0.15

    init(id: UUID = UUID(), tabIDs: [UUID], widths: [UUID: Double] = [:]) {
        self.id = id
        self.tabIDs = tabIDs
        self.widths = widths
    }

    func contains(_ id: UUID) -> Bool { tabIDs.contains(id) }

    var isFull: Bool { tabIDs.count >= Self.maxPanes }

    /// The shares for `ordered` members, summing to 1. A member with no share yet gets an even one.
    func shares(_ ordered: [UUID]) -> [Double] {
        guard !ordered.isEmpty else { return [] }
        let even = 1 / Double(ordered.count)
        let raw = ordered.map { max(widths[$0] ?? even, 0.01) }
        let total = raw.reduce(0, +)
        return raw.map { $0 / total }
    }

    /// Adds a member and gives every pane the same width, as Arc does when a pane is added.
    mutating func add(_ id: UUID) {
        guard !contains(id), !isFull else { return }
        tabIDs.append(id)
        widths = [:]
    }

    mutating func remove(_ id: UUID) {
        tabIDs.removeAll { $0 == id }
        widths[id] = nil
    }

    /// Moves the divider after pane `index` of `ordered` by `delta` (a share of the whole width).
    /// Only the two panes beside the divider change, and neither gets narrower than `minShare`.
    mutating func moveDivider(after index: Int, by delta: Double, ordered: [UUID]) {
        guard ordered.indices.contains(index), ordered.indices.contains(index + 1) else { return }
        var current = shares(ordered)
        let pair = current[index] + current[index + 1]
        let floor = min(Self.minShare, pair / 2)
        let left = min(max(current[index] + delta, floor), pair - floor)
        current[index] = left
        current[index + 1] = pair - left
        widths = Dictionary(uniqueKeysWithValues: zip(ordered, current))
    }

    /// Even widths again (double-click on a divider).
    mutating func equalize() { widths = [:] }
}
