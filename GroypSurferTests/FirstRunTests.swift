import XCTest
@testable import GroypSurfer

/// The first-run questions: step order, Continue / Back / Skip / Finish, which window asks, and the arrows.
@MainActor
final class FirstRunTests: XCTestCase {
    private func freshSettings() -> BrowserSettings {
        BrowserSettings(defaults: UserDefaults(suiteName: "first.run.tests.\(UUID().uuidString)")!)
    }

    func testStepOrder() {
        XCTAssertEqual(FirstRunFlow.steps, [.welcome, .tabs, .corners, .fonts, .newTab, .search])
        XCTAssertEqual(FirstRunFlow.questions.count, 5, "the progress line counts questions, not the welcome")
    }

    func testContinueWalksEveryStepThenFinishes() {
        var flow = FirstRunFlow()
        XCTAssertTrue(flow.isFirst)
        XCTAssertEqual(flow.progress, 0)
        XCTAssertEqual(flow.continueTitle, "Get started")
        var seen = [flow.step]
        while flow.next() == .moved { seen.append(flow.step) }
        XCTAssertEqual(seen, FirstRunFlow.steps)
        XCTAssertTrue(flow.isLast)
        XCTAssertEqual(flow.progress, 5)
        XCTAssertEqual(flow.continueTitle, "Start browsing")
        XCTAssertEqual(flow.next(), .finished, "Continue on the last step finishes and stays put")
        XCTAssertEqual(flow.step, .search)
    }

    func testBackAndDirection() {
        var flow = FirstRunFlow()
        flow.back()
        XCTAssertEqual(flow.step, .welcome, "nothing before the welcome")
        flow.next()
        flow.next()
        XCTAssertEqual(flow.step, .corners)
        XCTAssertEqual(flow.direction, .forward)
        flow.back()
        XCTAssertEqual(flow.step, .tabs)
        XCTAssertEqual(flow.direction, .backward)
        flow.go(to: .search)
        XCTAssertEqual(flow.direction, .forward)
        XCTAssertEqual(flow.continueTitle, "Start browsing")
    }

    func testSkipAndFinishEndTheQuestionsAndKeepDefaults() {
        let skipped = freshSettings()
        XCTAssertFalse(skipped.finishedFirstRun)
        FirstRunFlow.skip(skipped)
        XCTAssertTrue(skipped.finishedFirstRun)
        XCTAssertEqual(skipped.tabPlacement, .top)
        XCTAssertEqual(skipped.searchEngine, .duckDuckGo)
        XCTAssertEqual(skipped.theme.cornerStyle, .medium)

        let finished = freshSettings()
        finished.tabPlacement = .side
        FirstRunFlow.finish(finished)
        XCTAssertTrue(finished.finishedFirstRun)
        XCTAssertEqual(finished.tabPlacement, .side, "picks were applied as they were made and stay")
    }

    func testNeverInPrivateOrTorWindows() {
        XCTAssertTrue(FirstRunFlow.shouldShow(finished: false, profile: .personal, isPresenter: true))
        XCTAssertFalse(FirstRunFlow.shouldShow(finished: false, profile: .private, isPresenter: true))
        XCTAssertFalse(FirstRunFlow.shouldShow(finished: false, profile: .tor, isPresenter: true))
        XCTAssertFalse(FirstRunFlow.shouldShow(finished: true, profile: .personal, isPresenter: true))
        XCTAssertFalse(FirstRunFlow.shouldShow(finished: false, profile: .personal, isPresenter: false))
        XCTAssertFalse(FirstRunFlow.shouldShow(finished: false, profile: .personal, isPresenter: true, suppressed: true))
    }

    func testOnlyOneWindowOfTheProfileAsks() {
        final class Box {}
        let a = Box(), b = Box(), priv = Box(), work = Box()
        let windows = [
            FirstRunFlow.Candidate(id: ObjectIdentifier(priv), profile: .private, owner: .personal),
            FirstRunFlow.Candidate(id: ObjectIdentifier(a), profile: .personal, owner: .personal),
            FirstRunFlow.Candidate(id: ObjectIdentifier(b), profile: .personal, owner: .personal),
            FirstRunFlow.Candidate(id: ObjectIdentifier(work), profile: .work, owner: .work),
        ]
        XCTAssertEqual(FirstRunFlow.presenter(for: .personal, among: windows, key: nil), ObjectIdentifier(a), "the first window")
        XCTAssertEqual(FirstRunFlow.presenter(for: .personal, among: windows, key: ObjectIdentifier(b)), ObjectIdentifier(b), "the key window")
        XCTAssertEqual(FirstRunFlow.presenter(for: .personal, among: windows, key: ObjectIdentifier(priv)), ObjectIdentifier(a),
                       "a private window in front doesn't take the questions")
        XCTAssertEqual(FirstRunFlow.presenter(for: .personal, among: windows, key: ObjectIdentifier(work)), ObjectIdentifier(a))
        XCTAssertEqual(FirstRunFlow.presenter(for: .work, among: windows, key: nil), ObjectIdentifier(work))
        XCTAssertNil(FirstRunFlow.presenter(for: .personal, among: [windows[0]], key: nil), "only a private window: nobody asks")
    }

    func testArrowsChangeTheChoiceLive() {
        let settings = freshSettings()
        var flow = FirstRunFlow()
        flow.go(to: .tabs)
        flow.nudge(settings, by: 1)
        XCTAssertEqual(settings.tabPlacement, .side)
        flow.nudge(settings, by: 1)
        XCTAssertEqual(settings.tabPlacement, .side, "stops at the end, no wrap-around")

        flow.go(to: .corners)
        flow.nudge(settings, by: -1)
        XCTAssertEqual(settings.theme.cornerStyle, .sharp)

        flow.go(to: .fonts)
        XCTAssertEqual(flow.activeRow, .titleFont)
        flow.nudge(settings, by: -1)
        XCTAssertEqual(settings.theme.titleFont, .tech, "System, one left, is Tech")
        flow.moveRow(by: 1)
        XCTAssertEqual(flow.activeRow, .bodyFont)
        flow.moveRow(by: 1)
        XCTAssertEqual(flow.activeRow, .bodyFont, "stays on the last row")
        flow.nudge(settings, by: 1)
        XCTAssertEqual(settings.theme.bodyFont, .geist)

        flow.go(to: .newTab)
        flow.nudge(settings, by: 1)
        XCTAssertEqual(settings.shortcutSize, .large)

        flow.go(to: .search)
        flow.nudge(settings, by: 1)
        XCTAssertEqual(settings.searchEngine, .perplexity)
        XCTAssertEqual(flow.rowIndex, 0, "moving to a step starts on its first row")
    }

    func testRunSetupAgainStartsOver() {
        let settings = freshSettings()
        let session = FirstRunSession.of(settings)
        XCTAssertTrue(session === FirstRunSession.of(settings), "one flow per profile, shared by its windows")
        session.flow.go(to: .fonts)
        session.restart()
        XCTAssertEqual(session.flow.step, .welcome)
    }

    func testScriptedRunsOnlySeeTheQuestionsWhenAskedFor() {
        XCTAssertFalse(FirstRunFlow.suppressedForAutomation(arguments: ["app"], environment: [:]))
        XCTAssertTrue(FirstRunFlow.suppressedForAutomation(arguments: ["app", "-NGAutomation", "wait:3|snap:x"], environment: [:]))
        XCTAssertFalse(FirstRunFlow.suppressedForAutomation(arguments: ["app", "-NGAutomation", "firstrun:show|snap:x"], environment: [:]))
        XCTAssertTrue(FirstRunFlow.suppressedForAutomation(arguments: ["app"], environment: ["XCTestConfigurationFilePath": "x"]),
                      "unit tests never see the questions")
    }
}
