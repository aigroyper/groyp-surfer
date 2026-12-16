import AppKit
import PDFKit
import UniformTypeIdentifiers

/// An image or file the person added to the next assistant message.
/// Images are re-encoded as JPEG and sent as image blocks; files are sent as text in the message.
struct PanelAttachment: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Base64 JPEG, already sized to fit `PanelAttachments.imageBudget`.
        case image(String)
        /// The file's text, already cut to `PanelAttachments.textLimit`.
        case text(String, truncated: Bool)
    }

    let id = UUID()
    var name: String
    var kind: Kind
    /// A small preview for the composer strip. Not compared.
    var thumbnail: NSImage?

    var isImage: Bool { if case .image = kind { true } else { false } }

    /// "PDF", "SWIFT", "TXT": the badge on a file chip.
    var typeLabel: String {
        if name.hasPrefix("@") { return "TAB" }
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? "FILE" : ext.uppercased()
    }

    static func == (a: PanelAttachment, b: PanelAttachment) -> Bool {
        a.id == b.id && a.name == b.name && a.kind == b.kind
    }
}

enum PanelAttachmentError: LocalizedError, Equatable {
    case unreadable(String)
    case unsupported(String)
    case empty(String)
    case full

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): "Couldn’t read “\(name)”."
        case .unsupported(let name): "“\(name)” isn’t an image or a text file."
        case .empty(let name): "“\(name)” has no text to send."
        case .full: "That’s the most attachments one message can carry."
        }
    }
}

/// Reading, sizing, and sending attachments. Limits keep a turn inside what the CLIs accept:
/// Grok gets images in its argv, which macOS caps near 1 MB.
enum PanelAttachments {
    static let maxCount = 6
    static let maxImages = 4
    /// Base64 characters per image. Four of these and a page screenshot stay under the bridge's total.
    static let imageBudget = 180_000
    /// Characters of text per file, and for all files in one message.
    static let textLimit = 60_000
    static let totalTextLimit = 120_000
    /// Longest edge an image is scaled down to before encoding.
    static let maxEdge: CGFloat = 1568
    /// Longest edge for on-device models. A 2B vision model on an 8 GB Mac reads ~1000 px
    /// about as well as 1568 px, with roughly half the image tokens and memory.
    static let localMaxEdge: CGFloat = 1024
    /// Base64 characters per image for on-device models.
    static let localImageBudget = 120_000

    /// What the open panel offers. Anything else that decodes as UTF-8 text is also accepted.
    static let openTypes: [UTType] = [.image, .pdf, .text, .sourceCode, .json, .xml, .commaSeparatedText, .data]

    /// Reads one file the person picked or dropped.
    static func load(url: URL) throws -> PanelAttachment {
        let name = url.lastPathComponent
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .image) == true {
            guard let image = NSImage(contentsOf: url) else { throw PanelAttachmentError.unreadable(name) }
            guard let attachment = Self.image(image, name: name) else { throw PanelAttachmentError.unreadable(name) }
            return attachment
        }
        if type?.conforms(to: .pdf) == true {
            guard let document = PDFDocument(url: url) else { throw PanelAttachmentError.unreadable(name) }
            let text = document.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { throw PanelAttachmentError.empty(name) }
            return file(name: name, text: text)
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw PanelAttachmentError.unreadable(name) }
        guard let text = decodedText(data) else { throw PanelAttachmentError.unsupported(name) }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PanelAttachmentError.empty(name) }
        return file(name: name, text: text)
    }

    static func image(_ image: NSImage, name: String) -> PanelAttachment? {
        guard let encoded = jpegBase64(image, budget: imageBudget) else { return nil }
        return PanelAttachment(name: name, kind: .image(encoded), thumbnail: thumbnail(image))
    }

    /// Re-encodes an attached image for an on-device model. Already small images pass through unchanged.
    static func forLocalModel(_ base64: String) -> String {
        guard let data = Data(base64Encoded: base64), let image = NSImage(data: data),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return base64 }
        if CGFloat(max(cg.width, cg.height)) <= localMaxEdge && base64.count <= localImageBudget { return base64 }
        return jpegBase64(image, budget: localImageBudget, maxEdge: localMaxEdge) ?? base64
    }

    static func file(name: String, text: String) -> PanelAttachment {
        let truncated = text.count > textLimit
        let body = truncated ? String(text.prefix(textLimit)) : text
        return PanelAttachment(name: name, kind: .text(body, truncated: truncated))
    }

    /// UTF-8 (or UTF-16 with a BOM) with no NUL bytes. Binary files are refused, not mangled.
    static func decodedText(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        guard !data.prefix(8192).contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Scales to `maxEdge`, then lowers quality and size until the base64 fits `budget`.
    static func jpegBase64(_ image: NSImage, budget: Int, maxEdge: CGFloat = PanelAttachments.maxEdge) -> String? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var edge = min(maxEdge, CGFloat(max(cg.width, cg.height)))
        for _ in 0..<6 {
            guard let scaled = scaledBitmap(cg, maxEdge: edge) else { return nil }
            for quality in [0.82, 0.68, 0.55] {
                guard let data = scaled.representation(using: .jpeg, properties: [.compressionFactor: quality]) else { continue }
                if (data.count + 2) / 3 * 4 <= budget { return data.base64EncodedString() }
            }
            edge *= 0.75
        }
        return nil
    }

    /// Draws onto an opaque white canvas so transparent PNGs don't turn black as JPEG.
    private static func scaledBitmap(_ cg: CGImage, maxEdge: CGFloat) -> NSBitmapImageRep? {
        let scale = min(1, maxEdge / CGFloat(max(cg.width, cg.height)))
        let width = max(1, Int((CGFloat(cg.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(cg.height) * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        context.imageInterpolation = .high
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.cgContext.setFillColor(NSColor.white.cgColor)
        context.cgContext.fill(rect)
        context.cgContext.draw(cg, in: rect)
        return rep
    }

    private static func thumbnail(_ image: NSImage) -> NSImage {
        let side: CGFloat = 112
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let scale = side / min(size.width, size.height)
        let target = NSSize(width: size.width * scale, height: size.height * scale)
        let thumb = NSImage(size: target)
        thumb.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: target), from: .zero, operation: .copy, fraction: 1)
        thumb.unlockFocus()
        return thumb
    }

    /// The question followed by each attached file, fenced so the model can tell them apart.
    /// Files past `totalTextLimit` are named but not included.
    static func outbound(question: String, attachments: [PanelAttachment]) -> String {
        var parts = question.isEmpty ? [] : [question]
        var used = 0
        for attachment in attachments {
            guard case .text(let text, let truncated) = attachment.kind else { continue }
            guard used + text.count <= totalTextLimit else {
                parts.append("Attached file: \(attachment.name) (left out: the files in this message are too long)")
                continue
            }
            used += text.count
            let fence = text.contains("```") ? "~~~~" : "```"
            let note = truncated ? " (first \(textLimit) characters)" : ""
            parts.append("Attached file: \(attachment.name)\(note)\n\(fence)\n\(text)\n\(fence)")
        }
        let images = attachments.filter(\.isImage).count
        if images > 0 {
            parts.append(images == 1 ? "An image is attached." : "\(images) images are attached.")
            if question.isEmpty {
                parts.append("The person sent \(images == 1 ? "it" : "them") without a question. Say briefly what you see, and ask what they want to know if it isn't clear.")
            }
        }
        if parts.isEmpty { parts.append("(See the attached file.)") }
        return parts.joined(separator: "\n\n")
    }

    static func images(_ attachments: [PanelAttachment]) -> [String] {
        attachments.compactMap { if case .image(let data) = $0.kind { data } else { nil } }
    }
}
