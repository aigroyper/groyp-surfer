import Foundation

/// Parsing for the `batch` tool: a list of page actions run in order in one call.
enum AgentBatch {
    /// Long enough for a form, short enough that a wrong guess doesn't run far.
    static let limit = 10

    /// The actions, from `actions` (or `steps`). A JSON string of the list is accepted too:
    /// small models often send one.
    static func steps(_ args: [String: Any]) -> [[String: Any]] {
        let raw = args["actions"] ?? args["steps"]
        if let list = raw as? [[String: Any]] { return list }
        if let text = raw as? String, let data = text.data(using: .utf8),
           let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] { return list }
        return []
    }

    /// click, type, select, press, scroll, or wait. Tool names work too (type_text, press_key).
    static func kind(_ step: [String: Any]) -> String {
        let raw = ((step["action"] ?? step["do"] ?? step["type"]) as? String ?? "").lowercased()
        switch raw {
        case "click", "tap": return "click"
        case "type", "type_text", "fill": return "type"
        case "select", "select_option", "choose": return "select"
        case "press", "press_key", "key": return "press"
        case "scroll": return "scroll"
        case "wait": return "wait"
        default: return raw
        }
    }

    /// One plain line for the permission sheet and the result.
    static func summary(_ step: [String: Any]) -> String {
        let ref = (step["ref"] as? String).map { " " + $0 } ?? ""
        switch kind(step) {
        case "click": return "click" + ref
        case "type":
            let text = String((step["text"] as? String ?? "").prefix(40))
            return "type \"\(text)\" into" + ref + ((step["submit"] as? Bool) == true ? " and submit" : "")
        case "select": return "choose \"\(step["value"] as? String ?? "")\" in" + ref
        case "press": return "press \(step["key"] as? String ?? step["text"] as? String ?? "a key")" + ref
        case "scroll": return "scroll \(step["direction"] as? String ?? step["to"] as? String ?? "down")"
        case "wait": return "wait"
        default: return kind(step).isEmpty ? "unknown action" : kind(step)
        }
    }
}
