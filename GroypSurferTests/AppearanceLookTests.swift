import XCTest
@testable import GroypSurfer

/// Settings ▸ Appearance's simple choices, and the popup menu rows they share a style with.
@MainActor
final class AppearanceLookTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "appearance.look.tests.\(UUID().uuidString)")!
    }

    func testModesReadLightDarkAuto() {
        XCTAssertEqual(LookChoices.modes, [.light, .dark, .system])
        XCTAssertEqual(LookChoices.modes.map(LookChoices.label), ["Light", "Dark", "Auto"])
        XCTAssertEqual(Set(LookChoices.modes), Set(AppAppearance.allCases), "every mode has a card")
    }

    func testRunSetupAgainAsksTheFirstRunQuestions() {
        let settings = BrowserSettings(defaults: freshDefaults())
        settings.finishedFirstRun = true
        LookChoices.runSetupAgain(settings)
        XCTAssertFalse(settings.finishedFirstRun)
    }

    func testCornerCardsFollowTheThemeRadius() {
        let manager = ThemeManager(defaults: freshDefaults(), directory: nil)
        for style in CornerStyle.allCases {
            manager.setCornerStyle(style)
            XCTAssertEqual(manager.cornerStyle, style, "picking \(style) selects its card")
        }
        manager.update { $0.cornerRadius = 7 }
        XCTAssertNil(manager.cornerStyle, "a radius from the theme editor selects no card")
        manager.setCornerStyle(.round)
        XCTAssertEqual(manager.spec.cornerRadius, 10)
    }

    func testFontCardsFollowTheThemeFonts() {
        let manager = ThemeManager(defaults: freshDefaults(), directory: nil)
        for preset in TitleFontPreset.allCases {
            manager.setTitleFont(preset)
            XCTAssertEqual(manager.titleFont, preset)
        }
        for preset in BodyFontPreset.allCases {
            manager.setBodyFont(preset)
            XCTAssertEqual(manager.bodyFont, preset)
        }
        manager.update { $0.fonts.body = .family("Helvetica Neue") }
        XCTAssertNil(manager.bodyFont, "an installed font from the editor selects no card")
        XCTAssertEqual(manager.titleFont, .system, "changing the body font leaves the title font")
    }

    func testTabPlacementCardWritesTheSetting() {
        let defaults = freshDefaults()
        let settings = BrowserSettings(defaults: defaults)
        settings.tabPlacement = .side
        XCTAssertEqual(BrowserSettings(defaults: defaults).tabPlacement, .side, "saved per profile")
    }

    func testAssistantButtonIconHasItsAsset() {
        XCTAssertNotNil(Lucide.messageSquare.nsImage())
        XCTAssertEqual(Lucide.messageSquare.rawValue, "message-square")
    }

    func testMenuRowsAreRoomyAndInsetTheSame() {
        XCTAssertGreaterThanOrEqual(MenuRowLabel.height, 32)
        XCTAssertLessThanOrEqual(MenuRowLabel.height, 34)
        XCTAssertEqual(MenuRowLabel.inset, 10)
    }
}
