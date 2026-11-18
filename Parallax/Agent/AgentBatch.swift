import Foundation

/// Parsing for the `batch` tool: a list of page actions run in order in one call.
enum AgentBatch {
    /// Long enough for a form, short enough that a wrong guess doesn't run far.
    static let limit = 10

    /// The actions, from `actions` (or `steps`). A JSON string of the list is accepted too:
    /// small models often send one.
    static func steps(_ args: [String: Any]) -> [[String: Any]] {
        let raw = args["actions"] ?? args["steps"]
        if let list = raw as? [[String: Any]] { return list.map(normalized) }
        if let text = raw as? String, let data = text.data(using: .utf8),
           let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] { return list.map(normalized) }
        return []
    }

    /// double_click, triple_click and right_click are clicks with clicks or button set.
    static func normalized(_ step: [String: Any]) -> [String: Any] {
        var out = step
        let raw = ((step["action"] ?? step["do"] ?? step["type"]) as? String ?? "").lowercased()
        switch raw {
        case "double_click", "dblclick", "doubleclick": out["action"] = "click"; out["clicks"] = 2
        case "triple_click", "tripleclick": out["action"] = "click"; out["clicks"] = 3
        case "right_click", "rightclick", "context_click": out["action"] = "click"; out["button"] = "right"
        default: break
        }
        return out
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
        case "hover", "mouse_over", "point": return "hover"
        case "drag", "drag_and_drop", "left_click_drag": return "drag"
        default: return raw
        }
    }

    /// One plain line for the permission sheet and the result.
    static func summary(_ step: [String: Any]) -> String {
        let ref = (step["ref"] as? String).map { " " + $0 } ?? ""
        switch kind(step) {
        case "click":
            let clicks = (step["clicks"] as? Int) ?? 1
            let how = (step["button"] as? String)?.lowercased() == "right" ? "right-click" : (clicks == 2 ? "double-click" : (clicks == 3 ? "triple-click" : "click"))
            return how + ref
        case "hover": return "point at" + ref
        case "drag":
            let from = (step["from_ref"] as? String).map { " " + $0 } ?? ref
            let to = (step["to_ref"] as? String).map { " to " + $0 } ?? ""
            return "drag" + from + to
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
