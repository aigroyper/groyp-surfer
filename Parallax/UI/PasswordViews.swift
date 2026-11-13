import SwiftUI

/// Toolbar key. Opens Apple Passwords for this site, or fills the focused field from the clipboard.
struct PasswordsButton: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @State private var hovering = false

    var body: some View {
        Menu {
            Button("Open Passwords for This Site  ⌥⇧⌘P") { store.openPasswords() }
            Button("Fill Field from Clipboard  ⌥⌘P") { store.fillFromClipboard() }
        } label: {
            Image(systemName: tab.hasLoginForm ? "key.fill" : "key")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(hovering ? Theme.text : Theme.textSecondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 28, height: 28)
        .background(Rectangle().fill(hovering ? Theme.surfaceRaised : .clear))
        .overlay(alignment: .topTrailing) {
            if tab.hasLoginForm {
                Rectangle().fill(Theme.accentInkMuted).frame(width: 5, height: 5)
                    .shadow(color: Theme.accentInkMuted, radius: 3)
                    .offset(x: -4, y: 4)
                    .allowsHitTesting(false)
            }
        }
        .onHover { hovering = $0 }
        .help(tab.hasLoginForm ? "This page has a login field. Passwords stay in iCloud Passwords." : "Passwords")
    }
}
