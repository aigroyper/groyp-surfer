import XCTest
@testable import GroypSurfer

final class ComposerCommandTests: XCTestCase {
    func testReturnSendsAndShiftReturnBreaksTheLine() {
        XCTAssertEqual(ComposerCommand.decide(selector: NSSelectorFromString("insertNewline:"), shift: false), .send)
        XCTAssertEqual(ComposerCommand.decide(selector: NSSelectorFromString("insertNewline:"), shift: true), .insertNewline)
        XCTAssertEqual(ComposerCommand.decide(selector: NSSelectorFromString("insertLineBreak:"), shift: true), .insertNewline)
        XCTAssertEqual(ComposerCommand.decide(selector: NSSelectorFromString("insertLineBreak:"), shift: false), .send)
        XCTAssertEqual(ComposerCommand.decide(selector: NSSelectorFromString("insertTab:"), shift: false), .passthrough)
    }
}
