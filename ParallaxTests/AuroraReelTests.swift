import AVFoundation
import XCTest
@testable import Parallax

final class AuroraReelTests: XCTestCase {
    func testReelDropsTheDuplicateFrameAtEachJoin() async throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Parallax/Resources")
        let forward = AVURLAsset(url: root.appendingPathComponent("aurora.mp4"))
        let reverse = AVURLAsset(url: root.appendingPathComponent("aurora-reverse.mp4"))
        let reel = try await AuroraReel.make(forward: forward, reverse: reverse)
        let duration = try await reel.load(.duration).seconds
        // 600 forward frames, plus 598 reversed frames, at 30 fps.
        XCTAssertEqual(duration, 1198.0 / 30.0, accuracy: 0.02)
    }
}
