import Foundation

/// One WebKit content-blocker rule, as the filter-list converter builds it. A struct rather than
/// a dictionary so duplicate rules from overlapping lists collapse in a set, and so a list of
/// 150,000 rules is written as JSON directly instead of through `JSONSerialization`.
struct ContentBlockerRule: Hashable {
    enum Action: Hashable {
        case block
        case ignorePreviousRules
        case cssDisplayNone(String)
    }

    var urlFilter: String
    var caseSensitive = false
    var resourceTypes: [String]? = nil
    var loadType: String? = nil
    var ifDomain: [String]? = nil
    var unlessDomain: [String]? = nil
    var ifTopURL: [String]? = nil
    var unlessTopURL: [String]? = nil
    var action: Action

    /// Appends this rule as one JSON object.
    func appendJSON(to out: inout String) {
        out += "{\"trigger\":{\"url-filter\":"
        Self.appendString(urlFilter, to: &out)
        if caseSensitive { out += ",\"url-filter-is-case-sensitive\":true" }
        if let resourceTypes { out += ",\"resource-type\":"; Self.appendArray(resourceTypes, to: &out) }
        if let loadType { out += ",\"load-type\":"; Self.appendArray([loadType], to: &out) }
        if let ifDomain { out += ",\"if-domain\":"; Self.appendArray(ifDomain, to: &out) }
        if let unlessDomain { out += ",\"unless-domain\":"; Self.appendArray(unlessDomain, to: &out) }
        if let ifTopURL { out += ",\"if-top-url\":"; Self.appendArray(ifTopURL, to: &out) }
        if let unlessTopURL { out += ",\"unless-top-url\":"; Self.appendArray(unlessTopURL, to: &out) }
        out += "},\"action\":{\"type\":"
        switch action {
        case .block: out += "\"block\""
        case .ignorePreviousRules: out += "\"ignore-previous-rules\""
        case .cssDisplayNone(let selector):
            out += "\"css-display-none\",\"selector\":"
            Self.appendString(selector, to: &out)
        }
        out += "}}"
    }

    static func json(_ rules: [ContentBlockerRule]) -> String {
        var out = "["
        out.reserveCapacity(rules.count * 120)
        for (index, rule) in rules.enumerated() {
            if index > 0 { out += "," }
            rule.appendJSON(to: &out)
        }
        out += "]"
        return out
    }

    private static func appendArray(_ values: [String], to out: inout String) {
        out += "["
        for (index, value) in values.enumerated() {
            if index > 0 { out += "," }
            appendString(value, to: &out)
        }
        out += "]"
    }

    /// A JSON string literal. Only quotes, backslashes and control characters need escaping.
    private static func appendString(_ value: String, to out: inout String) {
        out += "\""
        if !value.utf8.contains(where: { $0 == 0x22 || $0 == 0x5C || $0 < 0x20 }) {
            out += value
        } else {
            for scalar in value.unicodeScalars {
                switch scalar {
                case "\"": out += "\\\""
                case "\\": out += "\\\\"
                case "\n": out += "\\n"
                case "\r": out += "\\r"
                case "\t": out += "\\t"
                default:
                    if scalar.value < 0x20 {
                        out += String(format: "\\u%04x", scalar.value)
                    } else {
                        out.unicodeScalars.append(scalar)
                    }
                }
            }
        }
        out += "\""
    }
}
