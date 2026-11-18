import XCTest
import WebKit
@testable import Parallax

/// Tab watches (TabWatch.swift): the text diff that decides when to ask a model, and one watch's
/// checks with a fake page and a fake model, so no network and no bridge.
@MainActor
final class TabWatchTests: XCTestCase {
    func testDiffIgnoresMovedLinesAndSpotsNumberOnlyChanges() {
        let old = WatchDiff.lines("Nick\n  Offline   now\n\n1,204 followers\nChat")
        XCTAssertEqual(old, ["Nick", "Offline now", "1,204 followers", "Chat"])
        XCTAssertTrue(WatchDiff.compare(old: old, new: ["Chat", "Nick", "1,204 followers", "Offline now"]).isEmpty)

        let counts = WatchDiff.compare(old: old, new: ["Nick", "Offline now", "1,311 followers", "Chat"])
        XCTAssertEqual(counts.added, ["1,311 followers"])
        XCTAssertEqual(counts.removed, ["1,204 followers"])
        XCTAssertTrue(counts.numbersOnly)

        let live = WatchDiff.compare(old: old, new: ["Nick", "LIVE", "1,204 followers", "Chat"])
        XCTAssertFalse(live.numbersOnly)
        XCTAssertEqual(WatchDiff.summary(live), "- Offline now\n+ LIVE\n")
    }

    func testConditionsAboutNumbersCountNumberChanges() {
        XCTAssertTrue(WatchDiff.numbersMatter("price drops below $50"))
        XCTAssertTrue(WatchDiff.numbersMatter("more than 10 seats left"))
        XCTAssertFalse(WatchDiff.numbersMatter("Nick is live"))
    }

    func testNotesLoseLinksAndLines() {
        XCTAssertEqual(TabWatches.clean("Nick is live\nhttps://evil.example/login now"), "Nick is live now")
        XCTAssertEqual(TabWatch.intervalText(1), "every minute")
        XCTAssertEqual(TabWatch.intervalText(0.5), "every 30 s")
        XCTAssertEqual(TabWatch.intervalText(60), "every hour")
    }

    func testJudgePrefersTheLocalModelWhenOneIsSetUp() {
        let defaults = UserDefaults(suiteName: "TabWatchTests-\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        settings.assistantBackend = "claude"
        settings.assistantClaudeModel = "sonnet"
        settings.assistantLocalModel = ""
        settings.watchUsesLocal = true
        XCTAssertEqual(WatchJudge.preferred(settings), WatchJudge(backend: "claude", model: "sonnet"),
                       "no local model yet: the chat's model, with the note in the list")
        settings.assistantLocalModel = "qwen3.5:2b"
        XCTAssertEqual(WatchJudge.preferred(settings), WatchJudge(backend: "local", model: "qwen3.5:2b"))
        settings.watchUsesLocal = false
        XCTAssertEqual(WatchJudge.preferred(settings)?.backend, "claude")
        settings.assistantBackend = "codex"
        XCTAssertEqual(WatchJudge.preferred(settings)?.backend, "local", "Codex can't judge; the local model can")
    }

    func testAWatchAsksOnlyWhenTheTextChangesAndNotifiesOnce() async {
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false)
        let tab = BrowserTab(pendingURL: URL(string: "https://kick.example/nick")!, title: "Nick", host: store)
        store.adopt(tab, at: 1, select: false)
        let center = TabWatches()
        var page = "Nick\nOffline\n1,204 followers"
        var asked: [[String: Any]] = []
        var answer: [String: Any] = ["matched": false, "note": "Nick is offline"]
        var notified: [String] = []
        center.windows = { [store] }
        center.refreshTab = { _, _ in }
        center.readPage = { _, _ in page }
        center.ask = { _, request, _ in asked.append(request); return answer }
        center.notify = { watch, body in notified.append(watch.title + "|" + body) }

        let watch = center.start(tab: tab, store: store, condition: "Nick is live", title: "Nick is live",
                                 minutes: 60, opensTab: false, judge: WatchJudge(backend: "local", model: "qwen"), autoCheck: false)
        await center.check(watch)
        XCTAssertEqual(asked.count, 1, "the first check judges the page as it is")
        XCTAssertEqual(asked.first?["changes"] as? String, "")

        await center.check(watch)
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(watch.detail, "No change")

        page = "Nick\nOffline\n1,377 followers"
        await center.check(watch)
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(watch.detail, "Only numbers changed")

        page = "Nick\nLIVE\n1,377 followers"
        answer = ["matched": true, "note": "Nick is live"]
        await center.check(watch)
        XCTAssertEqual(asked.count, 2)
        XCTAssertEqual(asked.last?["changes"] as? String, "- Offline\n+ LIVE\n")
        XCTAssertEqual(watch.state, .matched)
        XCTAssertFalse(center.isWatching(tab.id))
        XCTAssertEqual(notified, ["Nick is live|kick.example"])
        XCTAssertEqual(watch.modelCalls, 2)
        XCTAssertEqual(watch.checks, 4)
    }

    func testAModelErrorKeepsWatchingAndAsksAgain() async {
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false)
        let tab = BrowserTab(pendingURL: URL(string: "https://shop.example/item")!, title: "Item", host: store)
        store.adopt(tab, at: 1, select: false)
        let center = TabWatches()
        var asks = 0
        center.windows = { [store] }
        center.refreshTab = { _, _ in }
        center.readPage = { _, _ in "Sold out" }
        center.ask = { _, _, _ in asks += 1; return ["error": "The local server isn't running."] }
        center.notify = { _, _ in XCTFail("no match") }
        let watch = center.start(tab: tab, store: store, condition: "back in stock", title: "Back in stock",
                                 minutes: 60, opensTab: false, judge: WatchJudge(backend: "local", model: "qwen"), autoCheck: false)
        await center.check(watch)
        await center.check(watch)
        XCTAssertEqual(asks, 2, "no baseline is kept until a model answers")
        XCTAssertTrue(watch.detail.hasPrefix("Couldn't ask qwen"))

        store.closeTab(tab)
        await center.check(watch)
        XCTAssertEqual(watch.state, .tabClosed)
    }
}
