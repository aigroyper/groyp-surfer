import XCTest
import WebKit
@testable import GroypSurfer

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

    func testOnlyAnIntervalThePersonNamedCounts() {
        XCTAssertFalse(WatchDiff.mentionsInterval("tell me when it turns 5:01pm."))
        XCTAssertFalse(WatchDiff.mentionsInterval("tell me when it hits 501"))
        XCTAssertFalse(WatchDiff.mentionsInterval("watch this tab and tell me when nick goes live"))
        XCTAssertTrue(WatchDiff.mentionsInterval("check every 5 minutes"))
        XCTAssertTrue(WatchDiff.mentionsInterval("refresh it each hour"))
        XCTAssertTrue(WatchDiff.mentionsInterval("reload the page every 30s"))
        XCTAssertTrue(WatchDiff.mentionsInterval("check it hourly"))
    }

    func testTheCardUsesThePersonsOwnWords() {
        XCTAssertEqual(WatchDiff.titleFromRequest("tell me when it turns 5:30pm."), "It turns 5:30pm")
        XCTAssertEqual(WatchDiff.titleFromRequest("can you watch this tab and tell me when nick goes live?"), "Nick goes live")
        XCTAssertEqual(WatchDiff.titleFromRequest("let me know once it's back in stock"), "It's back in stock")
        XCTAssertNil(WatchDiff.titleFromRequest("what time is it"))
        XCTAssertFalse(WatchDiff.namesAnotherPage("tell me when it turns 5:30pm."))
        XCTAssertTrue(WatchDiff.namesAnotherPage("go to kick.com/nickfuentes and tell me when he goes live"))
        XCTAssertTrue(WatchDiff.namesAnotherPage("open amazon and tell me when it's under $50"))
    }

    func testASuggestedWatchWaitsForStart() {
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false)
        let tab = BrowserTab(pendingURL: URL(string: "https://kick.example/nick")!, title: "Nick", host: store)
        store.adopt(tab, at: 1, select: false)
        let center = TabWatches()
        let first = center.start(tab: tab, store: store, condition: "a", title: "A", minutes: 1, opensTab: false,
                                 judge: WatchJudge(backend: "local", model: "qwen"), proposed: true)
        let second = center.start(tab: tab, store: store, condition: "b", title: "B", minutes: 1, opensTab: false,
                                  judge: WatchJudge(backend: "local", model: "qwen"), proposed: true)
        XCTAssertEqual(center.proposals(in: store).map(\.id), [second.id], "a second suggestion replaces the first")
        XCTAssertFalse(first.isActive)
        XCTAssertTrue(center.watches(on: tab.id).isEmpty, "no badge before Start")
        XCTAssertTrue(center.isWatching(tab.id), "but the tab is kept")
        center.confirm(second)
        XCTAssertTrue(second.isActive)
        XCTAssertTrue(center.proposals(in: store).isEmpty)
        center.stop(second)
        let third = center.start(tab: tab, store: store, condition: "c", title: "C", minutes: 1, opensTab: false,
                                 judge: nil, proposed: true)
        center.stop(third)
        XCTAssertFalse(center.watches.contains { $0.id == third.id }, "Cancel removes a suggestion")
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
