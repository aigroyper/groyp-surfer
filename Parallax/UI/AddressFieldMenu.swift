import AppKit
import ObjectiveC

/// Adds Chrome's "Paste and Go" / "Paste and Search" and "Always Show Full URLs" to the address
/// field's right-click menu.
///
/// SwiftUI's TextField edits through the window's shared field editor (an NSTextView), whose menu
/// SwiftUI does not expose. `menu(for:)` is exchanged once on NSTextView; the extra item is added
/// only while the address bar of the window that owns the field editor has focus.
@MainActor
enum AddressFieldMenu {
    /// The window whose address bar is being edited. Set by `AddressBar` while it has focus.
    static weak var focusedStore: TabStore?

    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        let original = #selector(NSView.menu(for:))
        let replacement = #selector(NSTextView.parallax_addressMenu(for:))
        guard let a = class_getInstanceMethod(NSTextView.self, original),
              let b = class_getInstanceMethod(NSTextView.self, replacement) else { return }
        // NSTextView inherits menu(for:) from NSView. Add it to NSTextView first so the exchange
        // does not change every NSView.
        if class_addMethod(NSTextView.self, original, method_getImplementation(a), method_getTypeEncoding(a)) {
            guard let added = class_getInstanceMethod(NSTextView.self, original) else { return }
            method_exchangeImplementations(added, b)
        } else {
            method_exchangeImplementations(a, b)
        }
    }

    /// "Paste and Go" when the clipboard holds an address, else "Paste and Search".
    static func title(for clip: String, store: TabStore) -> String {
        if SiteSearch.match(clip, in: store.settings.siteSearches) != nil { return "Paste and Search" }
        if case .navigate = InputClassifier.classify(clip) { return "Paste and Go" }
        return "Paste and Search"
    }

    static func pasteAndGo(store: TabStore) {
        guard let clip = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty else { return }
        store.addressFocused = false
        store.submitAddress(clip)
    }
}

private final class FullURLsAction: NSObject {
    weak var store: TabStore?
    init(store: TabStore) { self.store = store }
    @MainActor @objc func fire(_ sender: Any?) {
        guard let settings = store?.settings else { return }
        settings.showFullURLs.toggle()
    }
}

private final class PasteAndGoAction: NSObject {
    weak var store: TabStore?
    init(store: TabStore) { self.store = store }
    @MainActor @objc func fire(_ sender: Any?) {
        if let store { AddressFieldMenu.pasteAndGo(store: store) }
    }
}

extension NSTextView {
    @objc func parallax_addressMenu(for event: NSEvent) -> NSMenu? {
        // After the exchange this calls the original menu(for:).
        let menu = parallax_addressMenu(for: event)
        guard isFieldEditor, let menu else { return menu }
        return MainActor.assumeIsolated {
            guard let store = AddressFieldMenu.focusedStore, store.addressFocused, store.window === window else { return menu }
            let full = FullURLsAction(store: store)
            let fullItem = NSMenuItem(title: "Always Show Full URLs", action: #selector(FullURLsAction.fire(_:)), keyEquivalent: "")
            fullItem.target = full
            fullItem.representedObject = full
            fullItem.state = store.settings.showFullURLs ? .on : .off
            menu.addItem(.separator())
            menu.addItem(fullItem)
            guard let clip = NSPasteboard.general.string(forType: .string)?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty, clip.count < 4096 else { return menu }
            let action = PasteAndGoAction(store: store)
            let item = NSMenuItem(title: AddressFieldMenu.title(for: clip, store: store),
                                  action: #selector(PasteAndGoAction.fire(_:)), keyEquivalent: "")
            item.target = action
            item.representedObject = action
            let paste = menu.items.firstIndex { $0.action == #selector(NSText.paste(_:)) }
            menu.insertItem(item, at: paste.map { $0 + 1 } ?? 0)
            return menu
        }
    }
}
