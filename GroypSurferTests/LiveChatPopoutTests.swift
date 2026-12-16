import XCTest
@testable import GroypSurfer

@MainActor
final class LiveChatPopoutTests: XCTestCase {
    private func candidate(_ address: String) -> LiveChatPopout.Source? {
        LiveChatPopout.candidate(for: URL(string: address))
    }

    func testXBroadcastUsesTheBroadcastPage() {
        XCTAssertEqual(candidate("https://x.com/i/broadcasts/2ybQyrBAXWoPyR?s=20"),
                       .xBroadcast(URL(string: "https://x.com/i/broadcasts/2ybQyrBAXWoPyR")!))
        XCTAssertEqual(candidate("https://twitter.com/i/broadcasts/abc"),
                       .xBroadcast(URL(string: "https://x.com/i/broadcasts/abc")!))
        XCTAssertNil(candidate("https://x.com/home"))
    }

    func testYouTubeUsesThePopOutChatPage() {
        let source = candidate("https://www.youtube.com/watch?v=4t4AQ15yj1M&t=5")
        XCTAssertEqual(source, .youTube(videoID: "4t4AQ15yj1M"))
        XCTAssertEqual(source?.url.absoluteString, "https://www.youtube.com/live_chat?is_popout=1&v=4t4AQ15yj1M")
        XCTAssertEqual(candidate("https://youtube.com/live/abc123"), .youTube(videoID: "abc123"))
        XCTAssertEqual(candidate("https://youtu.be/abc123"), .youTube(videoID: "abc123"))
        // A channel's live address: the page names the video.
        XCTAssertEqual(candidate("https://www.youtube.com/@LofiGirl/live"), .youTube(videoID: ""))
    }

    func testRumbleKickAndTwitchUseTheirPopOutPages() {
        XCTAssertEqual(candidate("https://rumble.com/v7iitmw-live-gta-6.html?e9s=src"), .rumble(videoID: ""))
        XCTAssertNil(candidate("https://rumble.com/browse/live"))
        XCTAssertEqual(LiveChatPopout.Source.rumble(videoID: "450718610").url.absoluteString,
                       "https://rumble.com/chat/popup/450718610")
        XCTAssertEqual(candidate("https://kick.com/xqc"), .kick(channel: "xqc"))
        XCTAssertEqual(candidate("https://kick.com/xqc")?.url.absoluteString, "https://kick.com/popout/xqc/chat")
        XCTAssertNil(candidate("https://kick.com/browse"))
        XCTAssertNil(candidate("https://kick.com/xqc/videos/123"))
        XCTAssertEqual(candidate("https://www.twitch.tv/xqc"), .twitch(channel: "xqc"))
        XCTAssertEqual(candidate("https://www.twitch.tv/xqc")?.url.absoluteString,
                       "https://www.twitch.tv/popout/xqc/chat?popout=")
        XCTAssertNil(candidate("https://www.twitch.tv/directory"))
    }

    func testOtherSitesHaveNoChat() {
        XCTAssertNil(candidate("https://example.com/live"))
        XCTAssertNil(LiveChatPopout.candidate(for: nil))
    }

    func testPopOutChatIsOnByDefault() {
        let settings = BrowserSettings(defaults: UserDefaults(suiteName: "chat.\(UUID().uuidString)")!)
        XCTAssertTrue(settings.popOutLiveChat)
    }
}
