import XCTest
import AppKit
import SwiftUI
@testable import GroypSurfer

/// Themes and light or dark mode belong to a profile; the saved-theme library is shared.
@MainActor
final class ProfileThemeTests: XCTestCase {
    private var suites: [String] = []

    private func store() -> UserDefaults {
        let name = "groyp.tests.profiletheme.\(UUID().uuidString)"
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    override func tearDown() {
        for name in suites { UserDefaults.standard.removePersistentDomain(forName: name) }
        suites = []
        ThemeManager.resolver = nil
        super.tearDown()
    }

    private func accent(_ hex: UInt32) -> ThemeSpec {
        var spec = ThemePresets.groypSurfer.copy(named: "Accent \(hex)")
        spec.dark[.accent] = RGBA(hex)
        return spec
    }

    // MARK: Storage

    func testEachProfileKeepsItsOwnActiveTheme() {
        let shared = store()
        let a = ThemeManager(defaults: shared, library: shared, directory: nil)
        let b = ThemeManager(defaults: store(), library: shared, directory: nil)
        a.update { $0.cornerRadius = 0 }
        b.update { $0.cornerRadius = 20 }
        XCTAssertEqual(a.spec.cornerRadius, 0)
        XCTAssertEqual(b.spec.cornerRadius, 20)
    }

    func testSavedThemesAreSharedAcrossProfiles() {
        let shared = store()
        let a = ThemeManager(defaults: shared, library: shared, directory: nil)
        let bDefaults = store()
        let b = ThemeManager(defaults: bDefaults, library: shared, directory: nil)
        let saved = a.saveActive(as: "Mine")
        XCTAssertEqual(b.customThemes.map(\.name), ["Mine"], "live managers see the new theme")
        XCTAssertEqual(ThemeManager(defaults: store(), library: shared, directory: nil).customThemes.map(\.id), [saved.id])
        XCTAssertEqual(b.spec, ThemePresets.groypSurfer, "saving in one profile doesn't switch the other")

        // Deleting a theme another profile is using puts that profile back on the default.
        b.apply(saved)
        a.delete(id: saved.id)
        XCTAssertEqual(b.spec, ThemePresets.groypSurfer)
        XCTAssertTrue(b.customThemes.isEmpty)
    }

    func testDidChangeNamesTheProfilesManager() {
        let a = ThemeManager(defaults: store(), directory: nil)
        let b = ThemeManager(defaults: store(), directory: nil)
        let changed = expectation(forNotification: ThemeManager.didChange, object: b)
        b.apply(accent(0x123456))
        wait(for: [changed], timeout: 1)
        XCTAssertEqual(a.spec, ThemePresets.groypSurfer)
    }

    // MARK: Migration

    private func standardWithAppWideValues() -> UserDefaults {
        let standard = store()
        standard.set("light", forKey: BrowserSettings.Keys.appearance)
        standard.set(24, forKey: BrowserSettings.Keys.readerFontSize)
        standard.set(try! JSONEncoder().encode(accent(0xABCDEF)), forKey: ThemeManager.Keys.active)
        standard.set("google", forKey: BrowserSettings.Keys.searchEngine)
        return standard
    }

    func testExistingProfileStartsFromTheAppWideThemeAndMode() {
        let standard = standardWithAppWideValues()
        let own = store()
        own.set(true, forKey: BrowserSettings.seededKey)  // a profile made before this change
        own.set("brave", forKey: BrowserSettings.Keys.searchEngine)
        BrowserSettings.seed(own, profile: BrowserProfile(rawValue: "b9a6c2e0-0000-4000-8000-000000000001")!, from: standard)
        let settings = BrowserSettings(defaults: own, shared: standard)
        XCTAssertEqual(settings.appearance, .light)
        XCTAssertEqual(settings.readerFontSize, 24)
        XCTAssertEqual(settings.theme.spec.dark[.accent].hex, RGBA(0xABCDEF).hex)
        XCTAssertEqual(own.string(forKey: BrowserSettings.Keys.searchEngine), "brave", "its own settings stay")
    }

    func testMigrationRunsOnce() {
        let standard = standardWithAppWideValues()
        let own = store()
        own.set(true, forKey: BrowserSettings.seededKey)
        let profile = BrowserProfile(rawValue: "b9a6c2e0-0000-4000-8000-000000000002")!
        BrowserSettings.seed(own, profile: profile, from: standard)
        own.set("dark", forKey: BrowserSettings.Keys.appearance)
        standard.set("system", forKey: BrowserSettings.Keys.appearance)
        BrowserSettings.seed(own, profile: profile, from: standard)
        XCTAssertEqual(own.string(forKey: BrowserSettings.Keys.appearance), "dark")
    }

    func testNewProfileStartsFromDefaults() {
        let standard = standardWithAppWideValues()
        let own = store()
        BrowserSettings.seed(own, profile: BrowserProfile(rawValue: "b9a6c2e0-0000-4000-8000-000000000003")!, from: standard)
        let settings = BrowserSettings(defaults: own, shared: standard)
        XCTAssertEqual(settings.appearance, .dark)
        XCTAssertEqual(settings.readerFontSize, 19)
        XCTAssertEqual(settings.theme.spec, ThemePresets.groypSurfer)
    }

    func testWorkCopiesEverythingTheFirstTime() {
        let standard = standardWithAppWideValues()
        let own = store()
        BrowserSettings.seed(own, profile: .work, from: standard)
        let settings = BrowserSettings(defaults: own, shared: standard)
        XCTAssertEqual(settings.searchEngine.rawValue, "google")
        XCTAssertEqual(settings.appearance, .light)
        XCTAssertEqual(settings.theme.spec.dark[.accent].hex, RGBA(0xABCDEF).hex)
    }

    func testPersonalKeepsItsValuesWhereTheyWere() {
        let standard = standardWithAppWideValues()
        let settings = BrowserSettings(defaults: standard)
        XCTAssertEqual(settings.appearance, .light)
        XCTAssertEqual(settings.readerFontSize, 24)
        XCTAssertEqual(settings.theme.spec.dark[.accent].hex, RGBA(0xABCDEF).hex)
    }

    // MARK: Which theme the chrome reads

    /// Two windows of different profiles, laid out together, each draw with their own theme, and
    /// an edit to one profile's theme reaches only its own window. (The old global "current theme"
    /// leaked one profile's theme onto the other's window when both updated at once.)
    func testEachWindowReadsItsOwnProfilesTheme() {
        let a = ThemeManager(defaults: store(), directory: nil)
        let b = ThemeManager(defaults: store(), directory: nil)
        a.update { $0.cornerRadius = 4 }
        b.update { $0.cornerRadius = 16 }
        let seenA = RadiusProbe.Box(), seenB = RadiusProbe.Box()
        let hostA = NSHostingView(rootView: ThemedRoot(manager: a) { RadiusProbe(box: seenA) })
        let hostB = NSHostingView(rootView: ThemedRoot(manager: b) { RadiusProbe(box: seenB) })
        for host in [hostA, hostB] { host.frame = NSRect(x: 0, y: 0, width: 40, height: 40) }
        func layOut() { for host in [hostA, hostB] { host.layoutSubtreeIfNeeded() } }
        layOut()
        XCTAssertEqual(seenA.radius, 4)
        XCTAssertEqual(seenB.radius, 16)

        a.update { $0.cornerRadius = 9 }
        let settle = expectation(description: "views update")
        DispatchQueue.main.async { layOut(); settle.fulfill() }
        wait(for: [settle], timeout: 2)
        XCTAssertEqual(seenA.radius, 9)
        XCTAssertEqual(seenB.radius, 16, "an edit to one profile's theme leaves the other's window alone")
    }

    func testAppKitCodeFindsAWindowsThemeThroughPopupsAndSheets() {
        let a = ThemeManager(defaults: store(), directory: nil)
        let b = ThemeManager(defaults: store(), directory: nil)
        let first = NSWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 100), styleMask: [], backing: .buffered, defer: true)
        let second = NSWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 100), styleMask: [], backing: .buffered, defer: true)
        let popup = NSPanel(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: [], backing: .buffered, defer: true)
        let stray = NSWindow(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: [], backing: .buffered, defer: true)
        for w in [first, second, popup, stray] { w.isReleasedWhenClosed = false }
        ThemeManager.resolver = { $0 === first ? a : $0 === second ? b : nil }
        second.addChildWindow(popup, ordered: .above)
        defer { second.removeChildWindow(popup) }
        XCTAssertTrue(ThemeManager.forWindow(first) === a)
        XCTAssertTrue(ThemeManager.forWindow(second) === b)
        XCTAssertTrue(ThemeManager.forWindow(popup) === b)
        XCTAssertTrue(ThemeManager.forWindow(stray) === ThemeManager.shared)
        XCTAssertTrue(ThemeManager.forWindow(nil) === ThemeManager.shared)
    }

    func testAppearanceMapsToAWindowColorScheme() {
        XCTAssertNil(AppAppearance.system.colorScheme)
        XCTAssertEqual(AppAppearance.light.colorScheme, .light)
        XCTAssertEqual(AppAppearance.dark.colorScheme, .dark)
    }
}

/// Records the card radius it was drawn with.
private struct RadiusProbe: View {
    final class Box { var radius: CGFloat = -1 }
    @Environment(\.theme) private var theme
    let box: Box

    var body: some View {
        box.radius = theme.radius.card
        return Color.clear
    }
}
