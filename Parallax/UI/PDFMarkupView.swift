import PDFKit
import SwiftUI

/// Annotate over a PDF tab: PDFKit's view of the same file with a tool bar on top.
struct PDFMarkupOverlay: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @ObservedObject var session: PDFMarkupSession

    var body: some View {
        VStack(spacing: 0) {
            toolBar
            Rectangle().fill(theme.stroke).frame(height: 1)
            PDFMarkupCanvas(session: session) { point, page, existing in
                askForNote(at: point, on: page, editing: existing)
            }
        }
        .background(theme.window)
    }

    private var toolBar: some View {
        HStack(spacing: 2) {
            ForEach(PDFMarkupSession.Tool.allCases) { tool in
                ToolButton(symbol: symbol(for: tool), help: tool.title, selected: session.tool == tool) {
                    session.tool = tool
                }
            }
            Rectangle().fill(theme.stroke).frame(width: 1, height: 18).padding(.horizontal, 6)
            ForEach(PDFMarkupSession.palette.indices, id: \.self) { index in
                let entry = PDFMarkupSession.palette[index]
                Button { session.colorIndex = index } label: {
                    Circle().fill(Color(nsColor: entry.color))
                        .frame(width: 14, height: 14)
                        .overlay(Circle().strokeBorder(theme.text.opacity(session.colorIndex == index ? 0.9 : 0.15),
                                                       lineWidth: session.colorIndex == index ? 2 : 1))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(entry.name)
                .accessibilityLabel("\(entry.name) color")
            }
            Rectangle().fill(theme.stroke).frame(width: 1, height: 18).padding(.horizontal, 6)
            ChromeButton(symbol: .undo, help: "Undo (⌘Z)", isEnabled: session.canUndo) { session.undo() }
                .keyboardShortcut("z", modifiers: .command)
            ChromeButton(symbol: .redo, help: "Redo (⇧⌘Z)", isEnabled: session.canRedo) { session.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
            Spacer()
            Text(session.hasUnsavedChanges ? "Not saved" : (session.canUndo ? "Saved" : hint))
                .font(theme.ui(TypeScale.footnote))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
                .padding(.trailing, 8)
            Button("Save…") { store.savePDFMarkup(session, tab: tab) }
                .buttonStyle(SettingsButtonStyle(kind: .primary))
                .keyboardShortcut("s", modifiers: .command)
            Button("Done") { store.closePDFMarkup(tab) }
                .buttonStyle(SettingsButtonStyle())
                .padding(.leading, 4)
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(theme.chrome)
    }

    private var hint: String {
        switch session.tool {
        case .select: "Select text to copy it"
        case .highlight, .underline, .strikeOut: "Select text to mark it"
        case .note: "Click to add a note, click a note to edit it"
        case .draw: "Drag to draw"
        case .erase: "Click a mark to remove it"
        }
    }

    private func symbol(for tool: PDFMarkupSession.Tool) -> Lucide {
        switch tool {
        case .select: .mousePointer
        case .highlight: .highlighter
        case .underline: .underline
        case .strikeOut: .strikethrough
        case .note: .stickyNote
        case .draw: .penLine
        case .erase: .eraser
        }
    }

    private func askForNote(at point: CGPoint, on page: PDFPage, editing note: PDFAnnotation?) {
        store.prompter.textInput(title: note == nil ? "Add a note" : "Edit note",
                                 message: note == nil ? "The note is placed where you clicked." : "Leave it empty to remove the note.",
                                 defaultText: note?.contents ?? "") { [weak session] text in
            guard let session, let text else { return }
            if let note { session.editNote(note, text: text) } else { session.addNote(text, at: point, on: page) }
        }
    }
}

private struct ToolButton: View {
    @Environment(\.theme) private var theme
    let symbol: Lucide
    let help: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Icon(symbol, size: 15)
                .foregroundStyle(selected ? theme.text : theme.textSecondary)
                .frame(width: 28, height: 28)
                .background(theme.controlShape.fill(selected ? theme.surfaceRaised : (hovering ? theme.surfaceHover : .clear)))
                .overlay(theme.controlShape.strokeBorder(selected ? theme.strokeStrong : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// PDFKit's view, with the session's tools on the mouse.
struct PDFMarkupCanvas: NSViewRepresentable {
    let session: PDFMarkupSession
    /// A Note click: where (page space), on which page, and the note under it, if any.
    let onNote: (CGPoint, PDFPage, PDFAnnotation?) -> Void

    func makeNSView(context: Context) -> MarkupPDFView {
        let view = MarkupPDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.backgroundColor = NSColor(white: 0.5, alpha: 1)
        view.document = session.document
        view.session = session
        view.onNote = onNote
        session.view = view
        return view
    }

    func updateNSView(_ view: MarkupPDFView, context: Context) {
        view.onNote = onNote
        view.window?.invalidateCursorRects(for: view)
    }
}

final class MarkupPDFView: PDFView {
    weak var session: PDFMarkupSession?
    var onNote: ((CGPoint, PDFPage, PDFAnnotation?) -> Void)?
    private var stroke: [CGPoint] = []
    private var strokePage: PDFPage?
    private var preview: PDFAnnotation?

    private var selectionStart: (PDFPage, CGPoint)?

    /// PDFKit's page views take the mouse. Every tool but Select takes it here instead.
    /// The text tools select text themselves and mark it when the button comes up. Select is PDFKit's own.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard let session, let hit, hit === self || hit.isDescendant(of: self), !(hit is NSScroller) else { return hit }
        switch session.tool {
        case .draw, .note, .erase, .highlight, .underline, .strikeOut: return self
        case .select: return hit
        }
    }

    /// The tools take the mouse at this view, so scrolling and pinching go on to PDFKit's scroll view.
    override func scrollWheel(with event: NSEvent) {
        if let scroll = documentView?.enclosingScrollView { scroll.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }

    override func magnify(with event: NSEvent) {
        if let scroll = documentView?.enclosingScrollView { scroll.magnify(with: event) } else { super.magnify(with: event) }
    }

    private func markSelectionIfNeeded() {
        guard let session, session.tool.marksText, let selection = currentSelection,
              !(selection.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        session.mark(selection)
        clearSelection()
    }

    private func pagePoint(_ event: NSEvent) -> (PDFPage, CGPoint)? {
        let point = convert(event.locationInWindow, from: nil)
        guard let page = page(for: point, nearest: true) else { return nil }
        return (page, convert(point, to: page))
    }

    override func mouseDown(with event: NSEvent) {
        guard let session else { return super.mouseDown(with: event) }
        switch session.tool {
        case .draw:
            guard let (page, point) = pagePoint(event) else { return }
            strokePage = page
            stroke = [point]
        case .note:
            guard let (page, point) = pagePoint(event) else { return }
            let existing = page.annotations.last { $0.type == "FreeText" && $0.bounds.contains(point) }
            onNote?(point, page, existing)
        case .erase:
            guard let (page, point) = pagePoint(event) else { return }
            if !session.erase(at: point, on: page) { NSSound.beep() }
        case .highlight, .underline, .strikeOut:
            guard let (page, point) = pagePoint(event) else { return }
            selectionStart = (page, point)
            if event.clickCount == 2, let word = page.selectionForWord(at: point) {
                setCurrentSelection(word, animate: false)
            } else if event.clickCount >= 3, let line = page.selectionForLine(at: point) {
                setCurrentSelection(line, animate: false)
            } else {
                clearSelection()
            }
        case .select:
            super.mouseDown(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if let session, session.tool.marksText, let (startPage, start) = selectionStart {
            // Text tools select the way PDFKit's own selection does, across pages too.
            guard let (page, point) = pagePoint(event) else { return }
            if let selection = session.document.selection(from: startPage, at: start, to: page, at: point) {
                setCurrentSelection(selection, animate: false)
            }
            return
        }
        guard let session, session.tool == .draw else { return super.mouseDragged(with: event) }
        guard let page = strokePage else { return }
        let point = convert(convert(event.locationInWindow, from: nil), to: page)
        stroke.append(point)
        if let preview { page.removeAnnotation(preview) }
        preview = PDFMarkupSession.inkAnnotation(stroke, on: page, color: session.color, width: session.lineWidth)
        if let preview { page.addAnnotation(preview) }
    }

    override func mouseUp(with event: NSEvent) {
        guard let session else { return super.mouseUp(with: event) }
        switch session.tool {
        case .draw:
            if let page = strokePage {
                if let preview { page.removeAnnotation(preview) }
                session.addStroke(stroke, on: page)
            }
            preview = nil
            stroke = []
            strokePage = nil
        case .note, .erase:
            break
        case .highlight, .underline, .strikeOut:
            selectionStart = nil
            markSelectionIfNeeded()
        case .select:
            super.mouseUp(with: event)
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard let session else { return }
        switch session.tool {
        case .draw, .note: addCursorRect(bounds, cursor: .crosshair)
        case .erase: addCursorRect(bounds, cursor: .pointingHand)
        default: break
        }
    }
}
