import XCTest
import AppKit
@testable import Parallax

final class ThemeSpecTests: XCTestCase {
    func testHexRoundTripWithAndWithoutAlpha() {
        XCTAssertEqual(RGBA(hex: "#FF8800")?.hex, "#FF8800")
        XCTAssertEqual(RGBA(hex: "ff880080")?.hex, "#FF880080")
        XCTAssertEqual(RGBA(0xFFFFFF, alpha: 0.11).hex, "#FFFFFF1C")
        XCTAssertNil(RGBA(hex: "#12345"))
        XCTAssertNil(RGBA(hex: "zzzzzz"))
    }

    func testDefaultThemeIsSquareAndMatchesOriginalPalette() {
        let p = ThemePresets.parallax
        XCTAssertEqual(p.cornerRadius, 0)
        XCTAssertEqual(p.density, .standard)
        XCTAssertTrue(p.fonts.uppercaseLabels)
        XCTAssertEqual(p.dark[.window].hex, "#000000")
        XCTAssertEqual(p.light[.window].hex, "#FFFFFF")
        XCTAssertEqual(p.dark[.text].hex, "#FEFEFF")
        XCTAssertEqual(p.fonts.display, .bundled(Typeface.aldrich))
    }

    func testEveryPresetHasFullPalettesAndUniqueIDs() {
        XCTAssertEqual(Set(ThemePresets.all.map(\.id)).count, ThemePresets.all.count)
        for theme in ThemePresets.all {
            for role in ColorRole.allCases {
                XCTAssertNotNil(theme.dark.colors[role], "\(theme.name) dark \(role)")
                XCTAssertNotNil(theme.light.colors[role], "\(theme.name) light \(role)")
            }
        }
    }

    func testPresetTextIsReadable() {
        for theme in ThemePresets.all {
            for (side, p) in [("dark", theme.dark), ("light", theme.light)] {
                XCTAssertGreaterThanOrEqual(p[.text].contrast(with: p[.surface]), 7, "\(theme.name) \(side) text")
                XCTAssertGreaterThanOrEqual(p[.textTertiary].contrast(with: p[.surface]), 4.5, "\(theme.name) \(side) muted text")
                // Primary buttons draw window-colored ink on the accent.
                XCTAssertGreaterThanOrEqual(p[.window].contrast(with: p[.accent]), 4.5, "\(theme.name) \(side) accent ink")
            }
        }
    }

    func testFileRoundTrip() throws {
        let theme = ThemePresets.lavender
        let decoded = try ThemeSpec.decodeFile(try theme.encodedFile())
        XCTAssertEqual(decoded, theme)
    }

    func testPartialFileFallsBackToDefaults() throws {
        let json = ##"{"name":"Tiny","cornerRadius":99,"dark":{"accent":"#FF0000","bogus":"#00FF00"},"fonts":{"body":"system-rounded"},"future":true}"##
        let t = try ThemeSpec.decodeFile(Data(json.utf8))
        XCTAssertEqual(t.name, "Tiny")
        XCTAssertEqual(t.cornerRadius, ThemeSpec.radiusRange.upperBound, "radius is clamped")
        XCTAssertEqual(t.dark[.accent].hex, "#FF0000")
        XCTAssertEqual(t.dark[.window], ThemePresets.parallaxDark[.window], "missing roles come from the default")
        XCTAssertEqual(t.light, ThemePresets.parallaxLight)
        XCTAssertEqual(t.fonts.body, .systemRounded)
        XCTAssertEqual(t.fonts.display, .bundled(Typeface.aldrich))
        XCTAssertEqual(t.density, .standard)
    }

    func testGarbageIsRejected() {
        XCTAssertThrowsError(try ThemeSpec.decodeFile(Data("not json".utf8)))
        XCTAssertThrowsError(try ThemeSpec.decodeFile(Data("[1,2]".utf8)))
    }

    func testFontChoiceKeys() {
        for choice in FontChoice.builtIn + [.family("Avenir Next")] {
            XCTAssertEqual(FontChoice(key: choice.key), choice)
        }
    }
}

@MainActor
final class ThemeManagerTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "parallax-theme-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private func png() -> Data {
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 4, height: 4).fill(); image.unlockFocus()
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return rep.representation(using: .png, properties: [:])!
    }

    func testApplyPersistsAndReloads() {
        let m = ThemeManager(defaults: defaults, directory: nil)
        XCTAssertEqual(m.spec, ThemePresets.parallax)
        m.apply(ThemePresets.midnight)
        m.update { $0.cornerRadius = 9 }
        let reloaded = ThemeManager(defaults: defaults, directory: nil)
        XCTAssertEqual(reloaded.spec.id, "midnight")
        XCTAssertEqual(reloaded.spec.cornerRadius, 9)
    }

    func testDidChangeIsPosted() {
        let m = ThemeManager(defaults: defaults, directory: nil)
        let posted = expectation(forNotification: ThemeManager.didChange, object: m)
        m.update { $0.density = .compact }
        wait(for: [posted], timeout: 1)
    }

    func testSavingAnEditedPresetMakesACustomCopy() {
        let m = ThemeManager(defaults: defaults, directory: nil)
        m.apply(ThemePresets.ember)
        m.update { $0.cornerRadius = 12 }
        XCTAssertFalse(m.activeMatchesSaved)
        let saved = m.saveActive(as: "My Ember")
        XCTAssertNotEqual(saved.id, "ember")
        XCTAssertEqual(saved.name, "My Ember")
        XCTAssertTrue(m.isCustom(saved.id))
        XCTAssertTrue(m.activeMatchesSaved)
        XCTAssertEqual(ThemePresets.ember.cornerRadius, 4, "the preset itself is unchanged")
        // Saving again overwrites the custom theme instead of copying it.
        m.update { $0.cornerRadius = 2 }
        m.saveActive()
        XCTAssertEqual(m.customThemes.count, 1)
        XCTAssertEqual(m.customThemes.first?.cornerRadius, 2)
        XCTAssertEqual(ThemeManager(defaults: defaults, directory: nil).customThemes.map(\.name), ["My Ember"])
    }

    func testDeletingActiveCustomThemeFallsBackToDefault() {
        let m = ThemeManager(defaults: defaults, directory: nil)
        m.apply(ThemePresets.forest)
        let saved = m.saveActive(as: "Mine")
        m.delete(id: saved.id)
        XCTAssertTrue(m.customThemes.isEmpty)
        XCTAssertEqual(m.spec, ThemePresets.parallax)
        m.delete(id: "forest")
        XCTAssertNotNil(ThemePresets.preset(id: "forest"), "presets can't be deleted")
    }

    func testExportEmbedsImageAndImportRestoresIt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("parallax-themes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let m = ThemeManager(defaults: defaults, directory: dir)
        let file = try m.storeImage(png())
        XCTAssertEqual(try m.storeImage(png()), file, "same bytes, same file")
        m.apply(ThemePresets.paper)
        m.update { $0.background.kind = .image; $0.background.imageFile = file; $0.name = "Wallpaper" }
        XCTAssertNotNil(m.wallpaper)
        let data = try m.exportData(for: m.spec)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(json.contains("imageData"))
        XCTAssertFalse(json.contains(file), "the local file name isn't exported")

        let other = ThemeManager(defaults: UserDefaults(suiteName: suite + "-b")!,
                                 directory: dir.appendingPathComponent("b"))
        defer { UserDefaults().removePersistentDomain(forName: suite + "-b") }
        let imported = try other.importTheme(data: data)
        XCTAssertEqual(other.spec, imported)
        XCTAssertEqual(imported.background.kind, .image)
        XCTAssertNil(imported.background.imageData)
        XCTAssertNotNil(other.wallpaper)
        XCTAssertNotEqual(imported.id, m.spec.id, "imports get their own id")
        // A second import of the same file doesn't collide by name.
        let again = try other.importTheme(data: data)
        XCTAssertEqual(again.name, "Wallpaper 2")
    }

    func testImportWithoutImageDropsImageBackground() throws {
        let m = ThemeManager(defaults: defaults, directory: nil)
        let json = ##"{"name":"Ghost","background":{"kind":"image","imageFile":"../../etc/passwd"}}"##
        let t = try m.importTheme(data: Data(json.utf8))
        XCTAssertEqual(t.background.kind, .none)
        XCTAssertNil(t.background.imageFile)
        XCTAssertNil(m.imageData(file: "../../etc/passwd"))
    }

    func testTokensFollowTheActiveTheme() {
        let m = ThemeManager(defaults: defaults, directory: nil)
        m.apply(ThemePresets.midnight)
        let dark = m.tokens.nsColor(.accent)
        var resolved = RGBA(.black)
        NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance { resolved = RGBA(dark) }
        XCTAssertEqual(resolved.hex, ThemePresets.midnight.dark[.accent].hex)
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { resolved = RGBA(dark) }
        XCTAssertEqual(resolved.hex, ThemePresets.midnight.light[.accent].hex)
    }

    func testRadiusScale() {
        // The shared manager drives `Theme`; leave it as found.
        let shared = ThemeManager.shared
        let before = shared.spec
        defer { shared.apply(before) }
        shared.apply(ThemePresets.parallax)
        XCTAssertEqual(Theme.Radius.control, 0)
        XCTAssertEqual(Theme.Radius.panel, 0)
        XCTAssertEqual(Theme.labelCase, .uppercase)
        shared.update { $0.cornerRadius = 8; $0.fonts.uppercaseLabels = false; $0.density = .compact }
        XCTAssertEqual(Theme.Radius.card, 8)
        XCTAssertEqual(Theme.Radius.control, 5)
        XCTAssertEqual(Theme.Radius.panel, 10)
        XCTAssertNil(Theme.labelCase)
        XCTAssertEqual(Theme.Space.l, 12)
        XCTAssertEqual(Theme.toolbarHeight, 38)
    }
}
