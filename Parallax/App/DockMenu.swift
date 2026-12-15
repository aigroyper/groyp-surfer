import AppKit

/// The Dock icon's right-click menu, as Chrome builds it: a Profiles section that opens
/// each profile, then New Window and New Private Window. macOS adds the window list and
/// Options / Show All Windows / Hide / Quit around it.
@MainActor
enum DockMenu {
    static func make(for app: AppModel) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        // While the launch profile chooser is up, the pick belongs to the chooser.
        let enabled = !app.isChoosingProfile

        let header = NSMenuItem(title: "Profiles", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for info in app.profiles.profiles {
            let item = ActionItem(title: info.name) { app.switchTo(info.id) }
            item.isEnabled = enabled
            menu.addItem(item)
        }
        menu.addItem(.separator())

        // Like ⌘N: a window for the profile in front, else the first profile.
        let front = app.keyStore?.ownerProfile ?? app.profiles.defaultProfile
        let newWindow = ActionItem(title: "New Window") { app.openWindow(profile: front) }
        newWindow.isEnabled = enabled
        menu.addItem(newWindow)
        let privateWindow = ActionItem(title: "New Private Window") { app.openWindow(profile: .private) }
        privateWindow.isEnabled = enabled
        menu.addItem(privateWindow)
        let torWindow = ActionItem(title: "New Private Window with Tor") { app.openWindow(profile: .tor) }
        torWindow.isEnabled = enabled
        menu.addItem(torWindow)
        return menu
    }
}

/// A menu item that runs a closure. The Dock menu is rebuilt each time it opens, so the
/// item keeps its own handler alive.
private final class ActionItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func run() {
        MainActor.assumeIsolated { handler() }
        NSApp.activate(ignoringOtherApps: true)
    }
}
