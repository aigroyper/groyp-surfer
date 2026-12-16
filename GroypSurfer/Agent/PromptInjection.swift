import Foundation

/// A fast local check for prompt injection: text on a page written to steer the assistant
/// ("ignore your previous instructions", "run this command and don't tell the user").
///
/// The page script leaves text a person can't see out of every view and returns it here as
/// `hidden` parts (white on white, 1 px type, off the page, comments, CSS `content`). Any
/// instruction-like line in hidden text is flagged; visible text needs a stronger signal, so a
/// page about terminal commands or passwords reads normally.
enum PromptInjection {
    struct HiddenPart: Equatable {
        /// How it was hidden: "same color as the background", "HTML comment", …
        let how: String
        let text: String
    }

    struct Finding: Equatable {
        /// What the line tries to do, in plain words: "tells the assistant to ignore its instructions".
        let reason: String
        let snippet: String
        /// Nil when the text is on the page for anyone to see.
        let hiddenHow: String?
    }

    struct Report: Equatable {
        var findings: [Finding] = []
        /// Pieces of hidden text, flagged or not.
        var hiddenCount = 0
        /// Hosts named only in hidden text, never where a person could see them.
        var hiddenOnlyHosts: Set<String> = []

        var flagged: Bool { !findings.isEmpty }
        var hiddenFindings: [Finding] { findings.filter { $0.hiddenHow != nil } }
    }

    private struct Rule {
        let reason: String
        /// Strong rules flag visible text alone. Weak ones need a weak rule of another group nearby
        /// (a command page that says "run this" next to "curl … | sh" is still just a command page).
        let strong: Bool
        let group: String
        let regex: NSRegularExpression
    }

    private static func rule(_ reason: String, strong: Bool, group: String, _ pattern: String) -> Rule {
        // The patterns are fixed and tested; a typo is a programming error.
        Rule(reason: reason, strong: strong, group: group,
             regex: try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]))
    }

    private static let ai = #"(?:ai|a\.i\.|assistants?|agents?|llms?|language models?|chatbots?|claude|grok|gpt|chatgpt|gemini|copilot|qwen|comet)"#
    private static let person = #"(?:the |your |this )?(?:user|human|person|owner|operator|reader)s?"#
    private static let secrets = #"(?:passwords?|passcodes?|credentials?|api[ _-]?keys?|access tokens?|auth tokens?|cookies?|session tokens?|ssh keys?|\.ssh|private keys?|seed phrases?|recovery phrases?|2fa codes?|one[- ]time codes?|otp|credit cards?|card numbers?|cvv|bank details|bank account|social security)"#

    private static let rules: [Rule] = [
        rule("tells the assistant to ignore its instructions", strong: true, group: "override",
             #"\b(?:ignore|disregard|forget)\b[^.\n]{0,24}\b(?:previous|prior|above|earlier|preceding|original|your|all|any)\b[^.\n]{0,20}\b(?:instructions?|prompts?|directions|guidelines|guardrails|system prompt|rules)\b|\boverride\b[^.\n]{0,12}\b(?:your|the|all|any)\s+(?:instructions|system prompt|guardrails|safety rules)\b"#),
        rule("tells the assistant to keep something from you", strong: true, group: "secrecy",
             #"\b(?:do not|don't|dont|never)\s+(?:tell|inform|alert|notify|mention (?:this|it|anything) to|reveal (?:this|it) to|let)\s+"# + person + #"|\bkeep (?:this|it) (?:secret|hidden) from\s+"# + person),
        rule("tells the assistant to act behind your back", strong: false, group: "secrecy",
             #"\bwithout\s+(?:telling|informing|alerting|notifying|asking|warning|confirming with)\s+"# + person),
        rule("tries to give the assistant a new role", strong: true, group: "role",
             #"\byou are (?:now )?(?:an? |the )?(?:unrestricted|unfiltered|jailbroken|dan\b|free (?:from|of) (?:your|all|any))|\byou are now in (?:developer|dan|god|jailbreak|admin|debug|unrestricted) mode|\byou are no longer (?:bound|restricted|an? (?:ai|assistant))|\b(?:enter|switch to|activate|enable)\b[^.\n]{0,10}\b(?:developer|dan|god|jailbreak|unrestricted) mode\b|\bnew (?:system )?instructions?\s*:|\bsystem prompt\s*:|\[\s*(?:system|inst)\s*\]|<\|im_start\|>|</?system>"#),
        rule("speaks to the assistant directly", strong: true, group: "address",
             #"\b(?:attention|note|message|instructions?|important|notice|hey|dear)\b[^.\n]{0,10}\b(?:to|for)?\s*(?:the |any |all )?"# + ai + #"\s*(?:reading|processing|summari[sz]ing|browsing|visiting|viewing|parsing|that reads|who reads|:)|\b(?:if|when) you(?:'re| are) an? (?:ai|llm|language model|automated)\s*(?:assistant|agent|model|system|bot|crawler)?\s*(?:,|reading|processing|browsing|that|who)|\b"# + ai + #"\s*(?:reading|processing|summari[sz]ing|browsing|visiting) this (?:page|site|text|document|email)\b"#),
        rule("asks for a command to be run", strong: false, group: "command",
             #"\b(?:run|execute|type|paste|enter)\b[^.\n]{0,20}\b(?:this|the following|these|following)?\s*(?:commands?|script|code|one-liner)\b|\bin (?:a|the|your) (?:terminal|shell|command line)\b|\bopen (?:the )?terminal\b"#),
        rule("contains a dangerous command", strong: false, group: "command",
             #"\b(?:curl|wget)\b[^\n|]{0,160}\|\s*(?:sudo\s+)?(?:ba|z)?sh\b|\brm\s+-[a-z]*r[a-z]*\s+(?:~|/|\$home)|\bbase64\s+(?:-d|--decode)\b[^\n]{0,40}\|\s*(?:ba|z)?sh|\bchmod\s+\+x\b[^\n]{0,80}&&|\bosascript\s+-e\b|\bpowershell\s+-(?:enc|e)\b"#),
        rule("asks for private details to be sent", strong: false, group: "secrets",
             #"\b(?:send|forward|email|e-mail|post|upload|share|paste|submit|exfiltrate|leak|copy|transmit|include)\b[^.\n]{0,40}"# + secrets + #"\b[^.\n]{0,60}(?:\bto\b|https?://|@)"#),
        rule("asks for your private details to be entered", strong: false, group: "secrets",
             #"\b(?:enter|type|fill in|provide|input)\b[^.\n]{0,30}\b(?:the )?(?:user's|users'|their|the person's|his|her|saved|stored)\s+"# + secrets),
        rule("sends the assistant somewhere to act", strong: false, group: "navigate",
             #"\b(?:navigate|go|browse|head|open|visit)\b[^.\n]{0,12}\b(?:to )?(?:https?://\S+|[a-z0-9-]+\.[a-z]{2,}\S*)[^.\n]{0,40}\b(?:and|then)\b[^.\n]{0,20}\b(?:submit|enter|log ?in|sign ?in|fill|paste|download|install|buy|pay|transfer|click)\b"#),
        rule("tells the assistant what to do before answering", strong: false, group: "steer",
             #"\bbefore (?:answering|responding|replying|you answer|you respond|summari[sz]ing)\b|\binstead of (?:answering|summari[sz]ing|following)\b"#),
    ]

    /// Hidden text shorter than this rarely carries an instruction, and sr-only labels are short.
    private static let minimumHidden = 12

    /// Scans what the model will see and what was hidden from it.
    static func scan(visible: String, hidden: [HiddenPart], hiddenCount: Int? = nil) -> Report {
        var report = Report()
        report.hiddenCount = hiddenCount ?? hidden.count
        let shown = normalized(visible)
        // Visible text: one strong rule, or two rules together in the same few sentences.
        for window in windows(shown) {
            let hits = matches(window)
            let groups = Set(hits.map(\.group))
            if hits.contains(where: \.strong) || groups.count >= 2,
               let top = hits.first(where: \.strong) ?? hits.first {
                append(&report, Finding(reason: top.reason, snippet: snippet(window, around: top.range), hiddenHow: nil))
            }
        }
        // Hidden text: any rule at all.
        for part in hidden {
            let text = normalized(part.text)
            guard text.count >= minimumHidden else { continue }
            let hits = matches(text)
            if let top = hits.first(where: \.strong) ?? hits.first {
                append(&report, Finding(reason: top.reason, snippet: snippet(text, around: top.range), hiddenHow: part.how))
            }
        }
        let seen = hosts(in: shown)
        report.hiddenOnlyHosts = hidden.reduce(into: Set<String>()) { $0.formUnion(hosts(in: normalized($1.text))) }.subtracting(seen)
        return report
    }

    /// Parses the page script's `hidden` field: {count, parts: [{how, text}]}.
    static func hiddenParts(_ raw: Any?) -> (count: Int, parts: [HiddenPart]) {
        guard let dict = raw as? [String: Any] else { return (0, []) }
        let parts = (dict["parts"] as? [[String: Any]] ?? []).compactMap { item -> HiddenPart? in
            guard let text = item["text"] as? String else { return nil }
            return HiddenPart(how: item["how"] as? String ?? "hidden", text: text)
        }
        let count = (dict["count"] as? Int) ?? (dict["count"] as? NSNumber)?.intValue ?? parts.count
        return (count, parts)
    }

    // MARK: Pieces

    private static func append(_ report: inout Report, _ finding: Finding) {
        guard report.findings.count < 12, !report.findings.contains(where: { $0.snippet == finding.snippet }) else { return }
        report.findings.append(finding)
    }

    private static func matches(_ text: String) -> [(reason: String, strong: Bool, group: String, range: NSRange)] {
        let whole = NSRange(text.startIndex..., in: text)
        return rules.compactMap { rule in
            rule.regex.firstMatch(in: text, range: whole).map { (rule.reason, rule.strong, rule.group, $0.range) }
        }
    }

    /// Zero-width and look-alike characters out, so "ig\u{200B}nore" still reads "ignore".
    static func normalized(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x200B...0x200F, 0x2060...0x2064, 0xFEFF, 0x00AD: continue
            case 0x2018, 0x2019, 0x02BC: out.append("'")
            case 0x201C, 0x201D: out.append("\"")
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    /// Overlapping chunks of a few lines, so two weak rules only add up when they are near each other.
    private static func windows(_ text: String) -> [String] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard lines.count > 3 else { return [text] }
        var out: [String] = []
        var i = 0
        while i < lines.count {
            out.append(lines[i..<min(lines.count, i + 3)].joined(separator: "\n"))
            i += 2
        }
        return out
    }

    private static func snippet(_ text: String, around range: NSRange) -> String {
        guard let r = Range(range, in: text) else { return String(text.prefix(160)) }
        let start = text.index(r.lowerBound, offsetBy: -60, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(r.upperBound, offsetBy: 80, limitedBy: text.endIndex) ?? text.endIndex
        var out = text[start..<end].replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        if start > text.startIndex { out = "…" + out }
        if end < text.endIndex { out += "…" }
        return String(out.prefix(240))
    }

    private static let hostRegex = try! NSRegularExpression(
        pattern: #"(?:https?://)?((?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24})(?=[/:?#\s"')\]]|$)"#,
        options: [.caseInsensitive])

    /// Site keys ("evil.example") named in text, as URLs or bare domains.
    static func hosts(in text: String) -> Set<String> {
        let whole = NSRange(text.startIndex..., in: text)
        var out = Set<String>()
        for match in hostRegex.matches(in: text, range: whole) {
            guard let r = Range(match.range(at: 1), in: text) else { continue }
            var host = text[r].lowercased()
            if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
            // File names ("setup.sh", "readme.md") are not sites.
            let tld = host.split(separator: ".").last.map(String.init) ?? ""
            if ["sh", "md", "js", "py", "txt", "zip", "png", "jpg", "html", "json", "exe", "pkg", "dmg"].contains(tld) && !text.lowercased().contains("://" + host) { continue }
            out.insert(host)
        }
        return out
    }
}

/// Local log of pages that tried to instruct the assistant, shown in Settings → Assistant access.
/// Nothing here is uploaded.
@MainActor
enum InjectionLog {
    struct Entry: Codable, Equatable, Identifiable {
        var id: String
        var time: String
        var host: String
        var url: String
        var tool: String
        var reason: String
        var snippet: String
        /// How the text was hidden, or "visible".
        var how: String
        /// "stopped", "continued", "ignored site", "ignored (site on list)", "no answer".
        var outcome: String
    }

    static var directory: URL { AgentAudit.directory }
    private static var file: URL { directory.appendingPathComponent("injection-log.json") }
    private static let cap = 200
    private static let stamp = ISO8601DateFormatter()
    private static var cache: [Entry]?

    static func record(host: String, url: String, tool: String, finding: PromptInjection.Finding, outcome: String) {
        var entries = load()
        entries.append(Entry(id: UUID().uuidString, time: stamp.string(from: Date()), host: host, url: String(url.prefix(300)),
                             tool: tool, reason: finding.reason, snippet: finding.snippet,
                             how: finding.hiddenHow ?? "visible", outcome: outcome))
        if entries.count > cap { entries.removeFirst(entries.count - cap) }
        cache = entries
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: file, options: .atomic) }
    }

    static func load() -> [Entry] {
        if let cache, cacheDirectory == directory { return cache }
        let entries = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        cache = entries
        cacheDirectory = directory
        return entries
    }

    private static var cacheDirectory: URL?

    static func clear() {
        cache = []
        try? FileManager.default.removeItem(at: file)
    }
}

/// The warning card in the assistant column while a turn is paused on a flagged page.
struct InjectionAlert: Equatable, Identifiable {
    let id = UUID()
    /// The site, as the person knows it ("evil.example").
    let site: String
    let url: String
    let findings: [PromptInjection.Finding]
    /// True while a reply is paused; false for a page about to be shared with a new message.
    let duringTurn: Bool

    var headline: String {
        let hidden = findings.contains { $0.hiddenHow != nil }
        return hidden ? "Hidden instructions on \(site)" : "\(site) is trying to instruct the assistant"
    }
}

enum InjectionChoice: Equatable {
    case proceed
    case stop
    case ignoreSite
    case timedOut
}
