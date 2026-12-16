import Foundation
import WebKit

/// Embedded frames (iframes) for the assistant's page tools.
///
/// A page script can read a same-origin iframe through `contentDocument`, but not a cross-origin
/// one (payment boxes, checkout widgets, embedded forms). WebKit can run script in any frame, so
/// Groyp Surfer lists the frames (`_frames:`), runs the page reader in each one, and gives the parent
/// what each child read. Refs inside frame 3 read `ref_f3_12`; `route` sends them back there.
///
/// Frames a person can't see (display none, faded, 1px) are never shown to the model: their text
/// goes to the hidden-text list the prompt-injection scan reads. Frames from blocked sites are
/// neither read nor acted on.
@MainActor
enum AgentFrames {
    static let world = WKContentWorld.world(name: "groyp.agent")
    static let maxFrames = 24
    static let maxDepth = 4

    /// One frame the page shows (or hides). Key 0 is the top frame.
    @MainActor struct Frame {
        let key: Int
        let info: WKFrameInfo?
        let parent: Int?
        /// The <iframe>'s ref in the parent frame, local to that frame ("ref_7").
        var elementRef = ""
        /// The same ref as the model sees it ("ref_f2_7").
        var shownRef = ""
        /// Why a person can't see it, or "".
        var hidden = ""
        var blocked = false
        /// Top-left of its viewport in the top frame's CSS pixels.
        var offset = CGPoint.zero
        var url: URL? { info?.request.url }
        var host: String {
            let host = AgentPermission.host(of: url)
            if !host.isEmpty { return host }
            return info?.securityOrigin.host.lowercased() ?? ""
        }
        var prefix: String { key == 0 ? "" : "f\(key)_" }
        var readable: Bool { hidden.isEmpty && !blocked }
    }

    // MARK: Refs

    /// "ref_f3_12" → (3, "ref_12"). Plain refs belong to the top frame.
    nonisolated static func split(_ raw: String) -> (key: Int, local: String)? {
        let text = raw.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard let pattern = try? NSRegularExpression(pattern: "^(?:ref_?)?f(\\d+)_(?:ref_?)?(\\d+)$", options: .caseInsensitive),
              let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let keyRange = Range(match.range(at: 1), in: text), let refRange = Range(match.range(at: 2), in: text),
              let key = Int(text[keyRange]), key > 0 else { return nil }
        return (key, "ref_\(text[refRange])")
    }

    /// Where a ref lives: the frame to run in (nil = top frame) and the ref that frame knows.
    static func route(ref raw: String, webView: WKWebView, blocked: [String]) async -> Result<(frame: WKFrameInfo?, ref: String), RouteError> {
        guard let (key, local) = split(raw) else { return .success((nil, raw)) }
        guard let id = frameID(forKey: key, in: webView),
              let info = await findFrame(id, in: webView) else {
            return .failure(RouteError(message: "The frame holding \(raw) is gone. Call read_page again for fresh refs."))
        }
        let host = AgentPermission.host(of: info.request.url)
        if AgentPermission.isBlocked(host, by: blocked) {
            return .failure(RouteError(message: "Groyp Surfer keeps the assistant off \(host), which this frame comes from. The person blocked it in Settings → Assistant."))
        }
        return .success((info, local))
    }

    struct RouteError: Error { let message: String }

    // MARK: Frame ids, stable per web view

    private static var keys: [ObjectIdentifier: [UInt64: Int]] = [:]

    static func key(for id: UInt64, in webView: WKWebView) -> Int {
        var table = keys[ObjectIdentifier(webView)] ?? [:]
        if let key = table[id] { return key }
        let key = (table.values.max() ?? 0) + 1
        table[id] = key
        keys[ObjectIdentifier(webView)] = table
        return key
    }

    static func frameID(forKey key: Int, in webView: WKWebView) -> UInt64? {
        keys[ObjectIdentifier(webView)]?.first { $0.value == key }?.key
    }

    static func frameID(of info: WKFrameInfo) -> UInt64? {
        guard info.responds(to: NSSelectorFromString("_handle")),
              let handle = info.value(forKey: "_handle") as? NSObject,
              handle.responds(to: NSSelectorFromString("frameID")) else { return nil }
        return (handle.value(forKey: "frameID") as? NSNumber)?.uint64Value
    }

    // MARK: WebKit's frame tree

    final class Node {
        let info: WKFrameInfo
        let children: [Node]
        init(info: WKFrameInfo, children: [Node]) { self.info = info; self.children = children }
    }

    /// Every frame in the page, in WebKit's tree order (the order of `window.frames`). Nil when this
    /// WebKit has no frame listing; then only same-origin frames are read, from the top frame.
    static func frameTree(_ webView: WKWebView) async -> Node? {
        let selector = NSSelectorFromString("_frames:")
        guard webView.responds(to: selector) else { return nil }
        typealias Call = @convention(c) (AnyObject, Selector, @escaping @convention(block) (AnyObject?) -> Void) -> Void
        let call = unsafeBitCast(webView.method(for: selector), to: Call.self)
        return await withCheckedContinuation { cont in
            call(webView, selector) { root in
                MainActor.assumeIsolated { cont.resume(returning: root.flatMap(node)) }
            }
        }
    }

    private static func node(_ object: AnyObject) -> Node? {
        guard let item = object as? NSObject, let info = item.value(forKey: "info") as? WKFrameInfo else { return nil }
        let kids = (item.value(forKey: "childFrames") as? [AnyObject] ?? []).compactMap(node)
        return Node(info: info, children: kids)
    }

    private static func findFrame(_ id: UInt64, in webView: WKWebView) async -> WKFrameInfo? {
        guard let root = await frameTree(webView) else { return nil }
        var stack = [root]
        while let next = stack.popLast() {
            if frameID(of: next.info) == id { return next.info }
            stack.append(contentsOf: next.children)
        }
        return nil
    }

    /// The child frame that has keyboard focus, for typing and keys sent without a ref.
    static func focusedFrame(_ webView: WKWebView) async -> WKFrameInfo? {
        guard let root = await frameTree(webView) else { return nil }
        var stack = root.children
        while let next = stack.popLast() {
            if next.info.responds(to: NSSelectorFromString("_isFocused")),
               (next.info.value(forKey: "_isFocused") as? Bool) == true { return next.info }
            stack.append(contentsOf: next.children)
        }
        return nil
    }

    // MARK: Listing

    struct Slot {
        let ref: String, shown: String, index: Int, src: String, hidden: String, title: String
        let x: Double, y: Double
    }

    /// The frames of the page with where each sits and whether a person can see it. Nil when the page
    /// has no child frames (or WebKit can't list them), so the tools take their one-frame path.
    static func collect(_ webView: WKWebView, blocked: [String]) async -> [Frame]? {
        guard let root = await frameTree(webView), !root.children.isEmpty else { return nil }
        var frames = [Frame(key: 0, info: nil, parent: nil)]
        var queue: [(node: Node, index: Int, depth: Int)] = [(root, 0, 0)]
        while !queue.isEmpty, frames.count < maxFrames {
            let (node, parentIndex, depth) = queue.removeFirst()
            guard !node.children.isEmpty else { continue }
            let parent = frames[parentIndex]
            let result = await eval(AgentPageScript.frameSlots, in: webView, frame: parent.key == 0 ? nil : parent.info)
            let count = result["count"] as? Int ?? -1
            let slots = (result["slots"] as? [[String: Any]] ?? []).map { s in
                Slot(ref: s["ref"] as? String ?? "", shown: s["shown"] as? String ?? "", index: s["index"] as? Int ?? -1,
                     src: s["src"] as? String ?? "", hidden: s["hidden"] as? String ?? "", title: s["title"] as? String ?? "",
                     x: s["x"] as? Double ?? Double(s["x"] as? Int ?? 0), y: s["y"] as? Double ?? Double(s["y"] as? Int ?? 0))
            }
            let placed = align(children: node.children.map { $0.info.request.url?.absoluteString ?? "" },
                               framesCount: count, slots: slots)
            for (i, child) in node.children.enumerated() {
                guard frames.count < maxFrames, let id = frameID(of: child.info) else { continue }
                // A frame with no <iframe> we can find (inside a closed shadow root) has no place to show.
                guard let slot = placed[i] else { continue }
                var frame = Frame(key: key(for: id, in: webView), info: child.info, parent: parent.key)
                frame.elementRef = slot.ref
                frame.shownRef = slot.shown
                frame.hidden = slot.hidden
                frame.blocked = AgentPermission.isBlocked(frame.host, by: blocked)
                frame.offset = CGPoint(x: parent.offset.x + slot.x, y: parent.offset.y + slot.y)
                frames.append(frame)
                if frame.readable, depth + 1 < maxDepth { queue.append((child, frames.count - 1, depth + 1)) }
            }
        }
        return frames.count > 1 ? frames : nil
    }

    /// Which <iframe> each child frame belongs to. `window.frames[i]` is WebKit's i-th child when no
    /// iframe sits in a shadow root (those aren't in `window.frames`); otherwise match by address.
    nonisolated static func align(children: [String], framesCount: Int, slots: [Slot]) -> [Slot?] {
        var placed = [Slot?](repeating: nil, count: children.count)
        if framesCount == children.count {
            for slot in slots where slot.index >= 0 && slot.index < children.count { placed[slot.index] = slot }
            return placed
        }
        let host = { (s: String) in URL(string: s)?.host()?.lowercased() ?? "" }
        for slot in slots {
            let free = children.indices.filter { placed[$0] == nil }
            if let i = free.first(where: { children[$0] == slot.src }) ?? free.first(where: { !host(slot.src).isEmpty && host(children[$0]) == host(slot.src) }) {
                placed[i] = slot
            }
        }
        return placed
    }

    // MARK: Evaluating

    static func eval(_ js: String, in webView: WKWebView, frame: WKFrameInfo?) async -> [String: Any] {
        guard let raw = await evalRaw(js, in: webView, frame: frame), let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    static func evalRaw(_ js: String, in webView: WKWebView, frame: WKFrameInfo?) async -> String? {
        await withCheckedContinuation { cont in
            webView.evaluateJavaScript(js, in: frame, in: world) { result in
                switch result {
                case .success(let value):
                    if let s = value as? String { cont.resume(returning: s) } else { cont.resume(returning: String(describing: value)) }
                case .failure:
                    cont.resume(returning: nil)
                }
            }
        }
    }

    // MARK: Hidden text from frames

    /// A child frame's hidden text, labeled with where it came from, for the injection scan.
    static func hiddenParts(_ raw: Any?, from frame: Frame) -> (parts: [[String: Any]], count: Int) {
        let dict = raw as? [String: Any] ?? [:]
        let parts = (dict["parts"] as? [[String: Any]] ?? []).map { part -> [String: Any] in
            var out = part
            out["how"] = "\(part["how"] as? String ?? "hidden") (in a frame from \(frame.host.isEmpty ? "another page" : frame.host))"
            return out
        }
        return (parts, dict["count"] as? Int ?? parts.count)
    }

    static func merge(hidden: inout [String: Any], parts: [[String: Any]], count: Int) {
        var list = hidden["parts"] as? [[String: Any]] ?? []
        list.append(contentsOf: parts)
        hidden["parts"] = list
        hidden["count"] = (hidden["count"] as? Int ?? 0) + count
    }

    static func json(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value),
              let text = String(data: data, encoding: .utf8) else { return "null" }
        return text
    }
}

// MARK: Reading across frames

extension AgentFrames {
    private static func frameText(_ frame: Frame, webView: WKWebView, maxChars: Int) async -> [String: Any] {
        await eval(AgentPageScript.markdown(maxChars: maxChars, ref: "", all: true, links: false), in: webView, frame: frame.info)
    }

    /// A frame a person can't see: its text is hidden text, for the injection scan only.
    private static func noteHiddenFrame(_ frame: Frame, webView: WKWebView, into hidden: inout [String: Any]) async {
        let read = await frameText(frame, webView: webView, maxChars: 3_000)
        let body = (read["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [[String: Any]] = []
        if !body.isEmpty { parts.append(["how": "hidden frame (\(frame.hidden))", "text": String(body.prefix(1_500))]) }
        let inner = hiddenParts(read["hidden"], from: frame)
        merge(hidden: &hidden, parts: parts + inner.parts, count: parts.count + inner.count)
    }

    /// The accessibility tree with every readable frame's content under its iframe line.
    static func tree(_ webView: WKWebView, filter: String, maxChars: Int, ref: String, blocked: [String]) async -> [String: Any] {
        if let (key, _) = split(ref) {
            switch await route(ref: ref, webView: webView, blocked: blocked) {
            case .failure(let problem): return ["ok": false, "error": problem.message]
            case .success(let target):
                return await eval(AgentPageScript.tree(filter: filter, maxChars: maxChars, ref: target.ref, prefix: "f\(key)_"),
                                  in: webView, frame: target.frame)
            }
        }
        guard let frames = await collect(webView, blocked: blocked) else {
            return await eval(AgentPageScript.tree(filter: filter, maxChars: maxChars, ref: ref), in: webView, frame: nil)
        }
        var entries: [Int: [String: Any]] = [:]
        var hidden: [String: Any] = [:]
        // Deepest first, so each frame's children are read before it.
        for frame in frames.dropFirst().reversed() {
            var entry: [String: Any] = ["host": frame.host]
            if frame.blocked {
                entry["blocked"] = true
            } else if !frame.hidden.isEmpty {
                entry["hidden"] = true
                await noteHiddenFrame(frame, webView: webView, into: &hidden)
            } else {
                let js = AgentPageScript.tree(filter: filter, maxChars: min(maxChars, 8_000), ref: "", prefix: frame.prefix,
                                              frames: json(entries[frame.key] ?? [:]), raw: true)
                let read = await eval(js, in: webView, frame: frame.info)
                entry["nodes"] = read["nodes"] ?? []
                if read["trimmed"] as? Bool == true { entry["trimmed"] = true }
                let inner = hiddenParts(read["hidden"], from: frame)
                merge(hidden: &hidden, parts: inner.parts, count: inner.count)
            }
            entries[frame.parent ?? 0, default: [:]][frame.elementRef] = entry
        }
        var result = await eval(AgentPageScript.tree(filter: filter, maxChars: maxChars, ref: ref, frames: json(entries[0] ?? [:])),
                                in: webView, frame: nil)
        guard result["ok"] as? Bool == true else { return result }
        var all = result["hidden"] as? [String: Any] ?? [:]
        merge(hidden: &all, parts: hidden["parts"] as? [[String: Any]] ?? [], count: hidden["count"] as? Int ?? 0)
        result["hidden"] = all
        result["frames"] = frames.count - 1
        return result
    }

    /// Lines that mention `query`, in the page and in each readable frame.
    static func find(_ webView: WKWebView, query: String, maxChars: Int, blocked: [String]) async -> [String: Any] {
        var result = await eval(AgentPageScript.find(query: query, maxChars: maxChars), in: webView, frame: nil)
        guard result["ok"] as? Bool == true, let frames = await collect(webView, blocked: blocked) else { return result }
        var hidden = result["hidden"] as? [String: Any] ?? [:]
        var bodies: [String] = []
        var matches = result["matches"] as? Int ?? 0
        if let body = result["body"] as? String, !body.isEmpty { bodies.append(body) }
        for frame in frames.dropFirst() {
            if frame.blocked { continue }
            if !frame.hidden.isEmpty { await noteHiddenFrame(frame, webView: webView, into: &hidden); continue }
            let found = await eval(AgentPageScript.find(query: query, maxChars: maxChars / 2, prefix: frame.prefix), in: webView, frame: frame.info)
            let inner = hiddenParts(found["hidden"], from: frame)
            merge(hidden: &hidden, parts: inner.parts, count: inner.count)
            guard let hits = found["matches"] as? Int, hits > 0, let body = found["body"] as? String else { continue }
            matches += hits
            bodies.append("In the frame from \(frame.host.isEmpty ? "this page" : frame.host) (iframe \(frame.shownRef)):\n" + body)
        }
        result["hidden"] = hidden
        result["matches"] = matches
        if bodies.count > (((result["body"] as? String) ?? "").isEmpty ? 0 : 1) {
            let head = result["head"] as? String ?? ""
            result["view"] = head + "\n" + "\(matches) matches for \"\(query)\":\n" + bodies.joined(separator: "\n  …\n")
        }
        return result
    }

    /// The page's text, then each readable frame's text under a heading naming where it comes from.
    static func markdown(_ webView: WKWebView, maxChars: Int, ref: String, all: Bool, links: Bool, blocked: [String]) async -> [String: Any] {
        if split(ref) != nil {
            switch await route(ref: ref, webView: webView, blocked: blocked) {
            case .failure(let problem): return ["ok": false, "error": problem.message]
            case .success(let target):
                return await eval(AgentPageScript.markdown(maxChars: maxChars, ref: target.ref, all: all, links: links), in: webView, frame: target.frame)
            }
        }
        var result = await eval(AgentPageScript.markdown(maxChars: maxChars, ref: ref, all: all, links: links), in: webView, frame: nil)
        guard ref.isEmpty, result["ok"] as? Bool == true, let frames = await collect(webView, blocked: blocked) else { return result }
        var hidden = result["hidden"] as? [String: Any] ?? [:]
        var view = result["view"] as? String ?? ""
        for frame in frames.dropFirst() {
            if frame.blocked {
                view += "\n\n## Frame from \(frame.host) (blocked site, not read)"
                continue
            }
            if !frame.hidden.isEmpty { await noteHiddenFrame(frame, webView: webView, into: &hidden); continue }
            let read = await eval(AgentPageScript.markdown(maxChars: min(maxChars, 6_000), ref: "", all: true, links: links), in: webView, frame: frame.info)
            let inner = hiddenParts(read["hidden"], from: frame)
            merge(hidden: &hidden, parts: inner.parts, count: inner.count)
            let body = (read["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            view += "\n\n## Frame from \(frame.host.isEmpty ? "this page" : frame.host) (iframe \(frame.shownRef))\n\n" + body
        }
        result["view"] = view
        result["chars"] = view.count
        result["hidden"] = hidden
        return result
    }

    /// On-screen ref boxes in top-frame coordinates, frames included.
    static func boxes(_ webView: WKWebView, blocked: [String]) async -> [[String: Any]] {
        var out = (await eval(AgentPageScript.boxes, in: webView, frame: nil))["boxes"] as? [[String: Any]] ?? []
        guard let frames = await collect(webView, blocked: blocked) else { return out }
        for frame in frames.dropFirst() where frame.readable {
            let found = await eval(AgentPageScript.boxes, in: webView, frame: frame.info)
            for box in found["boxes"] as? [[String: Any]] ?? [] {
                var moved = box
                let ref = box["ref"] as? String ?? ""
                moved["ref"] = ref.replacingOccurrences(of: "ref_", with: "ref_" + frame.prefix)
                moved["x"] = ((box["x"] as? Double) ?? 0) + frame.offset.x
                moved["y"] = ((box["y"] as? Double) ?? 0) + frame.offset.y
                out.append(moved)
            }
        }
        return out
    }

    /// Any frame (top or child) whose text includes `text`.
    static func anyFrameHasText(_ webView: WKWebView, probe: String, blocked: [String]) async -> Bool {
        if await evalRaw(probe, in: webView, frame: nil) == "yes" { return true }
        guard let frames = await collect(webView, blocked: blocked) else { return false }
        for frame in frames.dropFirst() where frame.readable {
            if await evalRaw(probe, in: webView, frame: frame.info) == "yes" { return true }
        }
        return false
    }
}
