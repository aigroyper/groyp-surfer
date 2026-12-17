import XCTest
import AppKit
@testable import GroypSurfer

final class ThemeSpecTests: XCTestCase {
    func testHexRoundTripWithAndWithoutAlpha() {
        XCTAssertEqual(RGBA(hex: "#FF8800")?.hex, "#FF8800")
        XCTAssertEqual(RGBA(hex: "ff880080")?.hex, "#FF880080")
        XCTAssertEqual(RGBA(0xFFFFFF, alpha: 0.11).hex, "#FFFFFF1C")
        XCTAssertNil(RGBA(hex: "#12345"))
        XCTAssertNil(RGBA(hex: "zzzzzz"))
    }

    func testGroypSurferIsTheFirstPresetAndTheDefault() {
        XCTAssertEqual(ThemePresets.all.first?.id, ThemePresets.defaultID)
        let o = ThemePresets.groypSurfer
        XCTAssertEqual(o.id, "parallax")
        XCTAssertEqual(o.name, "Groyp Surfer")
        XCTAssertEqual(o.dark[.accent], RGBA(0xB5A5FF))
        XCTAssertEqual(o.cornerRadius, CornerStyle.medium.radius)
        XCTAssertFalse(o.fonts.uppercaseLabels)
        XCTAssertNil(ThemePresets.preset(id: "midnight"), "retired presets are gone")
    }

    func testGalleryPresets() {
        XCTAssertGreaterThanOrEqual(ThemePresets.all.count, 9)
        for theme in ThemePresets.all {
            XCTAssertFalse(ThemePresets.retiredIDs.contains(theme.id), "\(theme.id) reuses a retired id")
            XCTAssertNotEqual(theme.id, ThemePresets.legacyDefaultID)
            XCTAssertNotNil(ThemePresets.blurbs[theme.id], "\(theme.name) has a picker blurb")
            XCTAssertTrue(ThemeSpec.radiusRange.contains(theme.cornerRadius))
        }
        let mono = try? XCTUnwrap(ThemePresets.preset(id: "monolith"))
        XCTAssertEqual(mono?.cornerRadius, 0, "Monolith is the square look")
        XCTAssertEqual(mono?.light[.window], .white, "pure white in light mode")
        XCTAssertEqual(mono?.light[.accent], .black, "true black accent")
    }

    @MainActor
    func testEditingAPresetSavesACopyAndKeepsCustomThemes() {
        let suite = "theme-gallery-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let m = ThemeManager(defaults: d, directory: nil)
        m.apply(ThemePresets.groypSurfer)
        let mine = m.saveActive(as: "Mine")
        let prism = ThemePresets.preset(id: "prism")!
        m.apply(prism)
        m.update { $0.cornerRadius = 3 }
        let copy = m.saveActive(as: "Prism Tweak")
        XCTAssertNotEqual(copy.id, prism.id)
        XCTAssertEqual(ThemePresets.preset(id: "prism"), prism, "the preset itself is unchanged")
        XCTAssertEqual(m.customThemes.map(\.name), [mine.name, "Prism Tweak"])
        XCTAssertEqual(m.customThemes.last?.dark[.accent], prism.dark[.accent])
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
        var theme = ThemePresets.groypSurfer.copy(named: "Round Trip")
        theme.cornerRadius = 14
        theme.background.kind = .gradient
        let decoded = try ThemeSpec.decodeFile(try theme.encodedFile())
        XCTAssertEqual(decoded, theme)
    }

    func testPartialFileFallsBackToDefaults() throws {
        let json = ##"{"name":"Tiny","cornerRadius":99,"dark":{"accent":"#FF0000","bogus":"#00FF00"},"fonts":{"body":"system-rounded"},"future":true}"##
        let t = try ThemeSpec.decodeFile(Data(json.utf8))
        XCTAssertEqual(t.name, "Tiny")
        XCTAssertEqual(t.cornerRadius, ThemeSpec.radiusRange.upperBound, "radius is clamped")
        XCTAssertEqual(t.dark[.accent].hex, "#FF0000")
        XCTAssertEqual(t.dark[.window], ThemePresets.baseDark[.window], "missing roles come from the default")
        XCTAssertEqual(t.light, ThemePresets.baseLight)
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
        suite = "groyp-theme-tests-\(UUID().uuidString)"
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
        XCTAssertEqual(m.spec, ThemePresets.groypSurfer, "a fresh install starts on Groyp Surfer")
        m.update { $0.cornerRadius = 9 }
        let reloaded = ThemeManager(defaults: defaults, directory: nil)
        XCTAssertEqual(reloaded.spec.id, "parallax")
        XCTAssertEqual(reloaded.spec.cornerRadius, 9)
    }

    func testRetiredActivePresetFallsBackToGroypSurfer() throws {
        var old = ThemePresets.groypSurfer
        old.id = "midnight"
        old.name = "Midnight"
        defaults.set(try JSONEncoder().encode(old), forKey: ThemeManager.Keys.active)
        XCTAssertEqual(ThemeManager(defaults: defaults, directory: nil).spec, ThemePresets.groypSurfer)
    }

    func testSavedOrbitThemeMovesToGroypSurferKeepingEdits() throws {
        var old = ThemePresets.groypSurfer
        old.id = "orbit"
        old.name = "Orbit"
        old.cornerRadius = 4
        old.dark[.accent] = RGBA(0x20B8CD)
        defaults.set(try JSONEncoder().encode(old), forKey: ThemeManager.Keys.active)
        let spec = ThemeManager(defaults: defaults, directory: nil).spec
        XCTAssertEqual(spec.id, "parallax")
        XCTAssertEqual(spec.name, "Groyp Surfer")
        XCTAssertEqual(spec.cornerRadius, 4, "non-color edits survive the rename")
        XCTAssertEqual(spec.dark[.accent], RGBA(0xB5A5FF), "the old teal accent is replaced")
    }

    /// The default theme was saved as "Parallax" before the rename; it keeps its id and edits and takes the new name.
    func testSavedDefaultThemeNamedParallaxTakesTheNewName() throws {
        var old = ThemePresets.groypSurfer
        old.name = "Parallax"
        old.cornerRadius = 6
        defaults.set(try JSONEncoder().encode(old), forKey: ThemeManager.Keys.active)
        let spec = ThemeManager(defaults: defaults, directory: nil).spec
        XCTAssertEqual(spec.id, "parallax", "the stored id stays, so the default is still recognized")
        XCTAssertEqual(spec.name, "Groyp Surfer")
        XCTAssertEqual(spec.cornerRadius, 6)
        old.cornerRadius = ThemePresets.groypSurfer.cornerRadius
        defaults.set(try JSONEncoder().encode(old), forKey: ThemeManager.Keys.active)
        XCTAssertEqual(ThemeManager(defaults: defaults, directory: nil).spec, ThemePresets.groypSurfer)
    }

    func testDidChangeIsPosted() {
        let m = ThemeManager(defaults: defaults, directory: nil)
        let posted = expectation(forNotification: ThemeManager.didChange, object: m)
        m.update { $0.density = .compact }
        wait(for: [posted], timeout: 1)
    }

    func testSavingAnEditedPresetMakesACustomCopy() {
        let m = ThemeManager(defaults: defaults, directory: nil)
        m.update { $0.cornerRadius = 12 }
        XCTAssertFalse(m.activeMatchesSaved)
        let saved = m.saveActive(as: "My Groyp Surfer")
        XCTAssertNotEqual(saved.id, "parallax")
        XCTAssertEqual(saved.name, "My Groyp Surfer")
        XCTAssertTrue(m.isCustom(saved.id))
        XCTAssertTrue(m.activeMatchesSaved)
        XCTAssertEqual(ThemePresets.groypSurfer.cornerRadius, CornerStyle.medium.radius, "the preset itself is unchanged")
        // Saving again overwrites the custom theme instead of copying it.
        m.update { $0.cornerRadius = 2 }
        m.saveActive()
        XCTAssertEqual(m.customThemes.count, 1)
        XCTAssertEqual(m.customThemes.first?.cornerRadius, 2)
        XCTAssertEqual(ThemeManager(defaults: defaults, directory: nil).customThemes.map(\.name), ["My Groyp Surfer"])
    }

    func testDeletingActiveCustomThemeFallsBackToDefault() {
        let m = ThemeManager(defaults: defaults, directory: nil)
        m.update { $0.density = .comfortable }
        let saved = m.saveActive(as: "Mine")
        m.delete(id: saved.id)
        XCTAssertTrue(m.customThemes.isEmpty)
        XCTAssertEqual(m.spec, ThemePresets.groypSurfer)
        m.delete(id: "parallax")
        XCTAssertNotNil(ThemePresets.preset(id: "parallax"), "presets can't be deleted")
    }

    func testExportEmbedsImageAndImportRestoresIt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("groyp-themes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let m = ThemeManager(defaults: defaults, directory: dir)
        let file = try m.storeImage(png())
        XCTAssertEqual(try m.storeImage(png()), file, "same bytes, same file")
        m.update { $0.background.kind = .image; $0.background.imageFile = file; $0.name = "Wallpaper" }
        XCTAssertNotNil(m.tokens.wallpaper)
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
        XCTAssertNotNil(other.tokens.wallpaper)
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
        var custom = ThemePresets.groypSurfer.copy(named: "Accent")
        custom.dark[.accent] = RGBA(0x6EA8FF)
        custom.light[.accent] = RGBA(0x2558BA)
        m.apply(custom)
        let dark = m.tokens.nsColor(.accent)
        var resolved = RGBA(.black)
        NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance { resolved = RGBA(dark) }
        XCTAssertEqual(resolved.hex, custom.dark[.accent].hex)
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { resolved = RGBA(dark) }
        XCTAssertEqual(resolved.hex, custom.light[.accent].hex)
    }

    func testRadiusScale() {
        let m = ThemeManager(defaults: defaults, directory: nil)
        m.apply(ThemePresets.groypSurfer)
        m.update { $0.cornerRadius = 0; $0.fonts.uppercaseLabels = true; $0.density = .standard }
        XCTAssertEqual(m.tokens.radius.control, 0)
        XCTAssertEqual(m.tokens.radius.panel, 0)
        XCTAssertEqual(m.tokens.labelCase, .uppercase)
        m.update { $0.cornerRadius = 8; $0.fonts.uppercaseLabels = false; $0.density = .compact }
        XCTAssertEqual(m.tokens.radius.card, 8)
        XCTAssertEqual(m.tokens.radius.control, 5)
        XCTAssertEqual(m.tokens.radius.panel, 10)
        XCTAssertNil(m.tokens.labelCase)
        XCTAssertEqual(m.tokens.space.l, 12)
        XCTAssertEqual(m.tokens.toolbarHeight, 38)
    }
}
