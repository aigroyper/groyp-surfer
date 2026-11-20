import SwiftUI
import AppKit

/// What Return does in the assistant composer. Shift+Return inserts a line break.
enum ComposerCommand: Equatable {
    case send
    case insertNewline
    case passthrough

    static func decide(selector: Selector, shift: Bool) -> ComposerCommand {
        let name = NSStringFromSelector(selector)
        if name == "insertNewline:" || name == "insertLineBreak:" {
            return shift ? .insertNewline : .send
        }
        return .passthrough
    }
}

/// Return sends. Shift+Return inserts a newline. The SwiftUI text editor cannot make that split.
struct ComposerField: NSViewRepresentable {
    /// Comet's composer text is large. The placeholder drawn over the field uses the same size.
    static let size: CGFloat = TypeScale.headline

    @Binding var text: String
    var focusToken: Int
    var isOpen: Bool
    var reportedHeight: CGFloat
    var onHeight: (CGFloat) -> Void
    var onSubmit: () -> Void
    /// Files pasted from Finder.
    var onPasteFiles: ([URL]) -> Void = { _ in }
    /// An image on the pasteboard with no text (a copied screenshot or picture).
    var onPasteImage: (NSImage) -> Void = { _ in }
    /// Esc. Return true when it closed something, so the field doesn't pass it on.
    var onEscape: () -> Bool = { false }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> ComposerScroll {
        let textView = ComposerTextView()
        textView.isRichText = false
        textView.importsGraphics = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.focusRingType = .none
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.textContainerInset = NSSize(width: 0, height: 1)
        textView.textContainer?.lineFragmentPadding = 2
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.delegate = context.coordinator
        let theme = context.environment.theme
        context.coordinator.theme = theme
        textView.font = theme.uiFont(size: Self.size)
        textView.textColor = theme.textNS
        textView.insertionPointColor = theme.textNS
        textView.typingAttributes = context.coordinator.typingAttributes
        textView.setAccessibilityLabel("Message")

        let scroll = ComposerScroll()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = textView
        context.coordinator.textView = textView
        return scroll
    }

    func updateNSView(_ scroll: ComposerScroll, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? ComposerTextView else { return }
        textView.onSend = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onSubmit()
        }
        textView.onPasteFiles = { [weak coordinator = context.coordinator] in coordinator?.parent.onPasteFiles($0) }
        textView.onPasteImage = { [weak coordinator = context.coordinator] in coordinator?.parent.onPasteImage($0) }
        textView.onEscape = { [weak coordinator = context.coordinator] in coordinator?.parent.onEscape() ?? false }
        scroll.onLayout = { [weak coordinator = context.coordinator] in
            guard let textView = coordinator?.textView else { return }
            coordinator?.publishHeight(textView)
        }
        let theme = context.environment.theme
        context.coordinator.theme = theme
        textView.font = theme.uiFont(size: Self.size)
        textView.textColor = theme.textNS
        textView.insertionPointColor = theme.textNS
        textView.typingAttributes = context.coordinator.typingAttributes
        if textView.string != text {
            context.coordinator.updating = true
            textView.string = text
            context.coordinator.updating = false
            context.coordinator.publishHeight(textView)
        }
        let width = scroll.contentSize.width
        if width > 1, abs(textView.frame.width - width) > 0.5 {
            textView.frame.size.width = width
        }
        if context.coordinator.appliedFocus < 0 {
            context.coordinator.appliedFocus = focusToken
        } else if focusToken != context.coordinator.appliedFocus {
            context.coordinator.appliedFocus = focusToken
            guard isOpen else { return }
            DispatchQueue.main.async {
                scroll.window?.makeFirstResponder(textView)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerField
        weak var textView: ComposerTextView?
        var appliedFocus = -1
        var updating = false
        /// The window's theme, from the environment at the last update.
        var theme = ThemeTokens.standard

        init(_ parent: ComposerField) { self.parent = parent }

        var typingAttributes: [NSAttributedString.Key: Any] {
            [.font: theme.uiFont(size: ComposerField.size), .foregroundColor: theme.textNS]
        }

        func textDidChange(_ notification: Notification) {
            guard !updating, let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            publishHeight(textView)
        }

        func publishHeight(_ textView: NSTextView) {
            guard let container = textView.textContainer, let manager = textView.layoutManager else { return }
            manager.ensureLayout(for: container)
            let measured = manager.usedRect(for: container).height + textView.textContainerInset.height * 2
            let height = min(128, max(28, ceil(measured)))
            guard abs(height - parent.reportedHeight) > 0.5 else { return }
            let report = parent.onHeight
            DispatchQueue.main.async { report(height) }
        }
    }
}

final class ComposerScroll: NSScrollView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        guard let textView = documentView as? NSTextView else { return }
        let width = contentSize.width
        guard width > 1 else { return }
        guard abs(textView.frame.width - width) > 0.5 else { return }
        textView.frame.size.width = width
        onLayout?()
    }
}

final class ComposerTextView: NSTextView {
    var onSend: (() -> Void)?
    var onPasteFiles: (([URL]) -> Void)?
    var onPasteImage: ((NSImage) -> Void)?
    var onEscape: (() -> Bool)?

    /// Files and pictures become attachments. Text, including text copied with an image, pastes as text.
    override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            onPasteFiles?(urls)
            return
        }
        if Self.pastesAsImage(text: board.string(forType: .string)), let image = NSImage(pasteboard: board) {
            onPasteImage?(image)
            return
        }
        super.paste(sender)
    }

    /// "Copy Image" in a browser puts the picture and its address on the pasteboard. That is an image paste;
    /// copied prose that happens to include a picture is a text paste.
    static func pastesAsImage(text: String?) -> Bool {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return true }
        guard !text.contains(where: \.isWhitespace), let url = URL(string: text) else { return false }
        return ["http", "https", "data", "blob", "file"].contains(url.scheme?.lowercased() ?? "")
    }

    override func cancelOperation(_ sender: Any?) {
        if onEscape?() == true { return }
        super.cancelOperation(sender)
    }

    override func doCommand(by selector: Selector) {
        let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
        switch ComposerCommand.decide(selector: selector, shift: shift) {
        case .send:
            onSend?()
        case .insertNewline:
            insertText("\n", replacementRange: selectedRange())
        case .passthrough:
            super.doCommand(by: selector)
        }
    }
}
