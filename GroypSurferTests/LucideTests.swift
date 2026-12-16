import XCTest
import AppKit
@testable import GroypSurfer

final class LucideTests: XCTestCase {
    /// Every case needs its SVG in Icons.xcassets (run scripts/import-lucide.py after adding one).
    func testEveryIconHasATemplateAsset() {
        for icon in Lucide.allCases {
            let image = icon.nsImage(size: 16)
            XCTAssertNotNil(image, "No asset for Lucide.\(icon) (\(icon.rawValue))")
            XCTAssertEqual(image?.isTemplate, true, "\(icon.rawValue) should tint like a symbol")
            XCTAssertEqual(image?.size, NSSize(width: 16, height: 16))
        }
    }

    func testRawValuesAreUnique() {
        XCTAssertEqual(Set(Lucide.allCases.map(\.rawValue)).count, Lucide.allCases.count)
    }

    func testAskButtonUsesMessageSquareMore() {
        XCTAssertNotNil(Lucide.messageSquareMore.nsImage())
        XCTAssertEqual(Lucide.messageSquareMore.rawValue, "message-square-more")
    }

    /// The app draws only Lucide icons. SF Symbols would mix two icon styles.
    func testNoSFSymbolsInAppSources() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("GroypSurfer")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        // The test host is sandboxed; skip if it can't see the checkout.
        try XCTSkipIf(files.isEmpty, "Sources not readable from the test host")
        for file in files {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for pattern in ["Image(systemName:", "systemImage:", "systemSymbolName:"] {
                XCTAssertFalse(text.contains(pattern), "\(file.lastPathComponent) uses \(pattern); use Icon(_:) / Lucide")
            }
        }
    }
}
