import XCTest
@testable import GroypSurfer

/// The look choices offered by the first-run questions and Settings ▸ Appearance.
@MainActor
final class LookPresetsTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "look.presets.tests.\(UUID().uuidString)")!
    }

    func testCornerStylesNeverGoRounderThanTheOriginalLook() {
        XCTAssertEqual(CornerStyle.allCases.map(\.radius), [0, 6, 10])
        XCTAssertLessThanOrEqual(CornerStyle.round.radius, ThemeSpec.radiusRange.upperBound)
        XCTAssertEqual(CornerStyle.of(radius: 6), .medium)
        XCTAssertNil(CornerStyle.of(radius: 3), "a radius from the theme editor is not a preset")
    }

    func testPresetsWriteIntoTheProfileTheme() {
        let manager = ThemeManager(defaults: freshDefaults(), directory: nil)
        manager.setCornerStyle(.sharp)
        manager.setTitleFont(.tech)
        manager.setBodyFont(.geist)
        XCTAssertEqual(manager.spec.cornerRadius, 0)
        XCTAssertEqual(manager.cornerStyle, .sharp)
        XCTAssertEqual(manager.titleFont, .tech)
        XCTAssertEqual(manager.bodyFont, .geist)
        XCTAssertEqual(manager.spec.fonts.display, .bundled(Typeface.chakraPetch))
    }

    func testBundledPresetFontsAreInstalled() {
        for name in [Typeface.chakraPetch, Typeface.geist, Typeface.geistMono] {
            XCTAssertNotNil(NSFont(name: name, size: 13), "\(name) ships in the app")
        }
        let semibold = Typeface.nsFont(.bundled(Typeface.geist), size: 13, weight: 600)
        XCTAssertEqual(semibold.fontName, "Geist-SemiBold", "static families pick the weight's own file")
    }

    func testDefaultTheme() {
        let spec = ThemePresets.groypSurfer
        XCTAssertEqual(spec.dark[.window], .black, "true black")
        XCTAssertEqual(CornerStyle.of(radius: spec.cornerRadius), .medium)
    }

    func testNewProfileDefaultsAndFirstRun() {
        let fresh = BrowserSettings(defaults: freshDefaults())
        XCTAssertEqual(fresh.tabPlacement, .top)
        XCTAssertTrue(fresh.showStartSearch)
        XCTAssertTrue(fresh.showStartShortcuts)
        XCTAssertTrue(fresh.showStartRecents)
        XCTAssertFalse(fresh.showStartClock)
        XCTAssertEqual(fresh.shortcutSize, .medium)
        XCTAssertFalse(fresh.finishedFirstRun, "a new profile is asked the first-run questions")

        let returning = freshDefaults()
        returning.set("dark", forKey: BrowserSettings.Keys.appearance)
        XCTAssertTrue(BrowserSettings(defaults: returning).finishedFirstRun, "a profile set up before isn't asked")

        let defaults = freshDefaults()
        let settings = BrowserSettings(defaults: defaults)
        settings.tabPlacement = .side
        settings.shortcutSize = .large
        settings.finishedFirstRun = true
        let reloaded = BrowserSettings(defaults: defaults)
        XCTAssertEqual(reloaded.tabPlacement, .side)
        XCTAssertEqual(reloaded.shortcutSize, .large)
        XCTAssertTrue(reloaded.finishedFirstRun)
    }
}
