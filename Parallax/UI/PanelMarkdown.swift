import AppKit
import SwiftUI

/// Assistant text with the marks the model writes (`**bold**`, `-` bullets) turned into type.
enum PanelMarkdown {
    enum Block: Equatable {
        case paragraph(String)
        case bullet(String)
        case numbered(Int, String)
        case heading(Int, String)
        case code(String)
    }

    static func blocks(from source: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String] = []
        var inCode = false

        func flushParagraph() {
            let text = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            paragraph.removeAll(keepingCapacity: true)
            if !text.isEmpty { blocks.append(.paragraph(text)) }
        }

        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let raw = String(line)
            if inCode {
                if raw.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    blocks.append(.code(code.joined(separator: "\n")))
                    code.removeAll(keepingCapacity: true)
                    inCode = false
                } else {
                    code.append(raw)
                }
                continue
            }
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                flushParagraph()
                inCode = true
                continue
            }
            if trimmed.isEmpty {
                flushParagraph()
                continue
            }
            if let block = listOrHeading(trimmed) {
                flushParagraph()
                blocks.append(block)
                continue
            }
            paragraph.append(trimmed)
        }
        if inCode {
            blocks.append(.code(code.joined(separator: "\n")))
        }
        flushParagraph()
        return blocks
    }

    /// Inline marks only. A failed parse keeps the original characters.
    static func inline(_ markdown: String, size: CGFloat) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        var text = (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
        let mono = max(11, size - 2)
        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                text[run.range].font = .dataMono(mono)
            } else if intent.contains(.stronglyEmphasized) {
                text[run.range].font = .ui(size, .semibold)
            } else if intent.contains(.emphasized) {
                text[run.range].font = .ui(size).italic()
            } else {
                text[run.range].font = .ui(size)
            }
            if let url = run.link, !isSafeLink(url) {
                text[run.range].link = nil
            }
        }
        applyBareURLFont(&text, size: mono)
        return text
    }

    private static func listOrHeading(_ line: String) -> Block? {
        if line.hasPrefix("#") {
            let marks = line.prefix { $0 == "#" }
            let rest = line.dropFirst(marks.count)
            guard (1...3).contains(marks.count), rest.first == " " else { return nil }
            let title = rest.dropFirst().trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { return nil }
            return .heading(marks.count, title)
        }
        if line.hasPrefix("> ") {
            let quote = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            return quote.isEmpty ? nil : .paragraph(quote)
        }
        if let bullet = bulletText(line) { return .bullet(bullet) }
        if let numbered = numberedText(line) { return numbered }
        return nil
    }

    /// `- item`, `• item`, and `* item`. A line that starts `**` stays a paragraph so bold is not a bullet.
    private static func bulletText(_ line: String) -> String? {
        let isBullet = line.hasPrefix("- ") || line.hasPrefix("• ") || (line.hasPrefix("* ") && !line.hasPrefix("**"))
        guard isBullet else { return nil }
        let rest = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : rest
    }

    private static func numberedText(_ line: String) -> Block? {
        var digits = ""
        var index = line.startIndex
        while index < line.endIndex, line[index].isNumber {
            digits.append(line[index])
            index = line.index(after: index)
        }
        guard !digits.isEmpty, index < line.endIndex, line[index] == "." else { return nil }
        let afterDot = line.index(after: index)
        guard afterDot < line.endIndex, line[afterDot] == " " else { return nil }
        let rest = line[line.index(after: afterDot)...].trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty, let number = Int(digits) else { return nil }
        return .numbered(number, rest)
    }

    private static func isSafeLink(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto": return true
        default: return false
        }
    }

    private static func applyBareURLFont(_ text: inout AttributedString, size: CGFloat) {
        guard let pattern = try? NSRegularExpression(pattern: "https?://\\S+") else { return }
        let plain = String(text.characters)
        let ns = plain as NSString
        for match in pattern.matches(in: plain, range: NSRange(location: 0, length: ns.length)) {
            guard let range = range(in: text, plain: plain, nsRange: match.range) else { continue }
            if text[range].link != nil { continue }
            text[range].font = .dataMono(size)
        }
    }

    private static func range(in text: AttributedString, plain: String, nsRange: NSRange) -> Range<AttributedString.Index>? {
        guard let stringRange = Range(nsRange, in: plain) else { return nil }
        let startOffset = plain.distance(from: plain.startIndex, to: stringRange.lowerBound)
        let endOffset = plain.distance(from: plain.startIndex, to: stringRange.upperBound)
        let start = text.index(text.startIndex, offsetByCharacters: startOffset)
        let end = text.index(text.startIndex, offsetByCharacters: endOffset)
        return start..<end
    }

    /// Rendered text for a selectable field. User bubbles pass `markdown: false` so marks stay literal.
    static func rendered(_ source: String, size: CGFloat, color: NSColor, markdown: Bool) -> NSAttributedString {
        let text = markdown ? nsInline(source, size: size, color: color) : nsPlain(source, size: size, color: color)
        return withParagraph(text, indent: 0)
    }

    static func rendered(block: Block, size: CGFloat, color: NSColor) -> NSAttributedString {
        switch block {
        case .paragraph(let text):
            return withParagraph(nsInline(text, size: size, color: color), indent: 0)
        case .heading(let level, let text):
            let heading = level == 1 ? size + 3 : size + 1
            return withParagraph(nsInline(text, size: heading, color: color), indent: 0)
        case .bullet(let text):
            return listItem("•\t", text, size: size, color: color, indent: 18)
        case .numbered(let number, let text):
            return listItem("\(number).\t", text, size: size, color: color, indent: 26)
        case .code(let text):
            let fontSize = max(11, size - 2)
            let body = NSMutableAttributedString(string: text, attributes: [
                .font: Typeface.monoFont(size: fontSize),
                .foregroundColor: color,
            ])
            return withParagraph(body, indent: 0, wrap: .byCharWrapping)
        }
    }

    /// Every block in one string, so one text view holds the reply and a drag selects across
    /// paragraphs, lists, and code. Blocks are separate paragraphs with space after each.
    /// Code sits in a shaded text block (TextKit 1), so it still reads as a box.
    static func document(_ blocks: [Block], size: CGFloat, color: NSColor, spacing: CGFloat = 8) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            let part = NSMutableAttributedString(attributedString: rendered(block: block, size: size, color: color))
            if case .code = block {
                let box = NSTextBlock()
                box.backgroundColor = Theme.surfaceRaisedNS
                box.setWidth(10, type: .absoluteValueType, for: .padding)
                part.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: part.length)) { value, range, _ in
                    let style = ((value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
                    style.textBlocks = [box]
                    part.addAttribute(.paragraphStyle, value: style, range: range)
                }
            }
            if index < blocks.count - 1 {
                part.append(NSAttributedString(string: "\n", attributes: part.length > 0 ? part.attributes(at: part.length - 1, effectiveRange: nil) : [:]))
                addSpaceAfterLastParagraph(part, spacing: spacing)
            }
            out.append(part)
        }
        return out
    }

    private static func addSpaceAfterLastParagraph(_ text: NSMutableAttributedString, spacing: CGFloat) {
        let ns = text.string as NSString
        guard ns.length > 0 else { return }
        let last = ns.paragraphRange(for: NSRange(location: ns.length - 1, length: 0))
        let current = text.attribute(.paragraphStyle, at: last.location, effectiveRange: nil) as? NSParagraphStyle
        let style = (current?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        style.paragraphSpacing = spacing
        text.addAttribute(.paragraphStyle, value: style, range: last)
    }

    private static func listItem(_ marker: String, _ markdown: String, size: CGFloat, color: NSColor, indent: CGFloat) -> NSAttributedString {
        let lead = NSMutableAttributedString(string: marker, attributes: [
            .font: Typeface.readingFont(size: size),
            .foregroundColor: color,
        ])
        lead.append(nsInline(markdown, size: size, color: color))
        return withParagraph(lead, indent: indent)
    }

    private static func nsPlain(_ source: String, size: CGFloat, color: NSColor) -> NSMutableAttributedString {
        let text = NSMutableAttributedString(string: source, attributes: [
            .font: Typeface.readingFont(size: size),
            .foregroundColor: color,
        ])
        applyBareURLNS(text, size: max(11, size - 2))
        return text
    }

    private static func nsInline(_ markdown: String, size: CGFloat, color: NSColor) -> NSMutableAttributedString {
        let parsed = inline(markdown, size: size)
        let plain = String(parsed.characters)
        let text = NSMutableAttributedString(string: plain)
        let whole = NSRange(location: 0, length: (plain as NSString).length)
        if whole.length > 0 {
            text.addAttributes([
                .font: Typeface.readingFont(size: size),
                .foregroundColor: color,
            ], range: whole)
        }
        for run in parsed.runs {
            guard let range = nsRange(of: run.range, in: parsed, plain: plain), range.length > 0 else { continue }
            let intent = run.inlinePresentationIntent ?? []
            let font: NSFont
            if intent.contains(.code) {
                font = Typeface.monoFont(size: max(11, size - 2))
            } else if intent.contains(.stronglyEmphasized) {
                font = Typeface.readingFont(size: size, weight: 600)
            } else {
                font = Typeface.readingFont(size: size)
            }
            text.addAttribute(.font, value: font, range: range)
            if intent.contains(.emphasized) {
                text.addAttribute(.obliqueness, value: 0.18, range: range)
            }
            if let url = run.link, isSafeLink(url) {
                text.addAttribute(.link, value: url, range: range)
            }
        }
        applyBareURLNS(text, size: max(11, size - 2))
        return text
    }

    private static func applyBareURLNS(_ text: NSMutableAttributedString, size: CGFloat) {
        guard let pattern = try? NSRegularExpression(pattern: "https?://\\S+") else { return }
        let plain = text.string
        let ns = plain as NSString
        let font = Typeface.monoFont(size: size)
        for match in pattern.matches(in: plain, range: NSRange(location: 0, length: ns.length)) {
            if text.attribute(.link, at: match.range.location, effectiveRange: nil) != nil { continue }
            text.addAttribute(.font, value: font, range: match.range)
        }
    }

    private static func nsRange(of range: Range<AttributedString.Index>, in text: AttributedString, plain: String) -> NSRange? {
        let startChars = text.characters.distance(from: text.startIndex, to: range.lowerBound)
        let endChars = text.characters.distance(from: text.startIndex, to: range.upperBound)
        guard startChars >= 0, endChars >= startChars, endChars <= plain.count else { return nil }
        let start = plain.index(plain.startIndex, offsetBy: startChars)
        let end = plain.index(start, offsetBy: endChars - startChars)
        return NSRange(start..<end, in: plain)
    }

    private static func withParagraph(_ text: NSMutableAttributedString, indent: CGFloat, wrap: NSLineBreakMode = .byWordWrapping) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        style.lineBreakMode = wrap
        if indent > 0 {
            style.headIndent = indent
            style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            style.defaultTabInterval = indent
        }
        let range = NSRange(location: 0, length: text.length)
        if range.length > 0 {
            text.addAttribute(.paragraphStyle, value: style, range: range)
        }
        return text
    }
}

/// One assistant message: paragraphs, lists, and code, without the Markdown marks.
/// The whole message is one AppKit text view so a drag selects across all of it. SwiftUI `Text`
/// inside the transcript scroll view does not select by drag.
struct PanelMessage: View {
    var source: String
    var size: CGFloat = 16
    var color: NSColor = Theme.textNS
    /// `http` and `https` only. The second value is true when Command is held.
    var onOpenLink: ((URL, Bool) -> Void)? = nil

    var body: some View {
        let blocks = PanelMarkdown.blocks(from: source)
        if blocks.isEmpty {
            selectable(PanelMarkdown.rendered(source, size: size, color: color, markdown: true))
        } else {
            selectable(PanelMarkdown.document(blocks, size: size, color: color))
        }
    }

    private func selectable(_ attributed: NSAttributedString) -> some View {
        SelectableText(attributed: attributed, fillsWidth: true, onOpenLink: onOpenLink)
    }
}

/// Read-only text that still accepts a drag selection and Copy.
struct SelectableText: NSViewRepresentable {
    var attributed: NSAttributedString
    var fillsWidth: Bool
    var onOpenLink: ((URL, Bool) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> PanelTextView {
        // TextKit 1: code blocks are drawn as NSTextBlock, which TextKit 2 does not lay out.
        let textView = PanelTextView(usingTextLayoutManager: false)
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.focusRingType = .none
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.textContainerInset = NSSize(width: 0, height: 0)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textView.delegate = context.coordinator
        textView.identifier = PanelTextView.identifier
        return textView
    }

    func updateNSView(_ textView: PanelTextView, context: Context) {
        context.coordinator.parent = self
        textView.linkTextAttributes = [
            .foregroundColor: Theme.textNS,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        guard textView.attributedString() != attributed else { return }
        let selected = textView.selectedRange()
        textView.textStorage?.setAttributedString(attributed)
        let limit = (attributed.string as NSString).length
        if selected.location <= limit {
            let length = min(selected.length, limit - selected.location)
            textView.setSelectedRange(NSRange(location: selected.location, length: length))
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PanelTextView, context: Context) -> CGSize? {
        if nsView.attributedString() != attributed {
            nsView.textStorage?.setAttributedString(attributed)
        }
        let width = Self.proposedWidth(proposal, view: nsView)
        let measured = nsView.measure(width: width)
        let fitted = fillsWidth ? width : min(width, measured.contentWidth)
        return CGSize(width: max(1, fitted), height: max(1, measured.height))
    }

    private static func proposedWidth(_ proposal: ProposedViewSize, view: NSView) -> CGFloat {
        if let width = proposal.width, width.isFinite, width > 1 { return width }
        if view.bounds.width > 1 { return view.bounds.width }
        return 320
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SelectableText

        init(_ parent: SelectableText) { self.parent = parent }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url: URL?
            if let value = link as? URL {
                url = value
            } else if let value = link as? String {
                url = URL(string: value)
            } else {
                url = nil
            }
            guard let url, let scheme = url.scheme?.lowercased() else { return true }
            let command = NSApp.currentEvent?.modifierFlags.contains(.command) == true
            switch scheme {
            case "http", "https":
                parent.onOpenLink?(url, command)
            case "mailto":
                NSWorkspace.shared.open(url)
            default:
                break
            }
            return true
        }
    }
}

final class PanelTextView: NSTextView {
    static let identifier = NSUserInterfaceItemIdentifier("PanelSelectableText")

    /// SwiftUI would otherwise treat the text view's huge AppKit max size as the row height.
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    /// Page find stays on the Find in Page command. This view still handles Copy and Select All.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "f" {
            return false
        }
        return super.performKeyEquivalent(with: event)
    }

    func measure(width: CGFloat) -> (height: CGFloat, contentWidth: CGFloat) {
        guard let container = textContainer, let manager = layoutManager else {
            let line = ceil((font?.pointSize ?? 14) + 4)
            return (line, width)
        }
        let target = max(1, width)
        if abs(frame.size.width - target) > 0.5 {
            frame.size.width = target
        }
        container.containerSize = NSSize(width: target, height: CGFloat.greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        let height = max(1, ceil(used.height + textContainerInset.height * 2))
        let contentWidth = max(1, ceil(min(target, used.width + textContainerInset.width * 2 + 1)))
        return (height, contentWidth)
    }
}
