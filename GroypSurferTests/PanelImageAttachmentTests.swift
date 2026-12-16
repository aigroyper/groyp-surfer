import AppKit
import XCTest
@testable import GroypSurfer

final class PanelImageAttachmentTests: XCTestCase {
    private func image(width: Int, height: Int) -> NSImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        // A gradient, so JPEG has some detail to spend bytes on.
        NSGradient(starting: .systemRed, ending: .systemBlue)!.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 45)
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        return image
    }

    private func pixelEdge(_ base64: String) -> Int {
        let rep = NSBitmapImageRep(data: Data(base64Encoded: base64)!)!
        return max(rep.pixelsWide, rep.pixelsHigh)
    }

    func testLargeImagesAreScaledDownAndGetAThumbnail() throws {
        let item = try XCTUnwrap(PanelAttachments.image(image(width: 4000, height: 3000), name: "Pasted image.jpg"))
        guard case .image(let data) = item.kind else { return XCTFail("not an image") }
        XCTAssertLessThanOrEqual(pixelEdge(data), Int(PanelAttachments.maxEdge))
        XCTAssertLessThanOrEqual(data.count, PanelAttachments.imageBudget)
        XCTAssertNotNil(item.thumbnail)
    }

    func testLocalModelsGetSmallerImagesAndSmallOnesPassThrough() throws {
        let big = try XCTUnwrap(PanelAttachments.jpegBase64(image(width: 3000, height: 2000), budget: PanelAttachments.imageBudget))
        let local = PanelAttachments.forLocalModel(big)
        XCTAssertLessThanOrEqual(pixelEdge(local), Int(PanelAttachments.localMaxEdge))
        XCTAssertLessThanOrEqual(local.count, PanelAttachments.localImageBudget)

        let small = try XCTUnwrap(PanelAttachments.jpegBase64(image(width: 300, height: 200), budget: PanelAttachments.imageBudget))
        XCTAssertEqual(PanelAttachments.forLocalModel(small), small)
        XCTAssertEqual(PanelAttachments.forLocalModel("not base64"), "not base64")
    }

    func testAnImageWithoutAQuestionStillSaysWhatToDo() throws {
        let item = try XCTUnwrap(PanelAttachments.image(image(width: 200, height: 200), name: "a.jpg"))
        let body = PanelAttachments.outbound(question: "", attachments: [item])
        XCTAssertTrue(body.hasPrefix("An image is attached."), body)
        XCTAssertTrue(body.contains("without a question"))
        XCTAssertFalse(PanelAttachments.outbound(question: "What is it?", attachments: [item]).contains("without a question"))
    }

    func testCopiedWebImagesPasteAsImagesAndProsePastesAsText() {
        XCTAssertTrue(ComposerTextView.pastesAsImage(text: nil))
        XCTAssertTrue(ComposerTextView.pastesAsImage(text: ""))
        XCTAssertTrue(ComposerTextView.pastesAsImage(text: "https://example.com/cat.png"))
        XCTAssertTrue(ComposerTextView.pastesAsImage(text: " https://example.com/cat.png\n"))
        XCTAssertFalse(ComposerTextView.pastesAsImage(text: "A cat sitting on a mat"))
        XCTAssertFalse(ComposerTextView.pastesAsImage(text: "word"))
        XCTAssertFalse(ComposerTextView.pastesAsImage(text: "see https://example.com/cat.png"))
    }

    func testSentImagesKeepTheirPreviewInTheTranscript() {
        var transcript = PanelTranscript()
        let thumb = NSImage(size: NSSize(width: 10, height: 10))
        transcript.appendUser("", turn: "t1", attachments: ["notes.txt"],
                              thumbnails: [PanelTranscript.SentImage(name: "Pasted image.jpg", image: thumb)])
        let user = transcript.turns().first?.user
        XCTAssertEqual(user?.thumbnails.map(\.name), ["Pasted image.jpg"])
        XCTAssertEqual(user?.attachments, ["notes.txt"])
    }
}
