import Foundation
import Combine

// The first-run questions ("Make it yours"): the order of the steps, what Continue, Back, Skip and
// Finish do, which window asks, and keyboard movement between options. No SwiftUI here, so it can
// be unit-tested. The screen itself is FirstRunView.swift.

/// Where the person is in the first-run questions.
struct FirstRunFlow: Equatable {
    enum Step: String, CaseIterable, Identifiable {
        case welcome, tabs, corners, fonts, newTab = "newtab", search
        var id: String { rawValue }

        var title: String {
            switch self {
            case .welcome: "Make it yours"
            case .tabs: "Where do you want your tabs?"
            case .corners: "Corners"
            case .fonts: "Fonts"
            case .newTab: "Your new tab"
            case .search: "Search with"
            }
        }

        var subtitle: String {
            switch self {
            case .welcome: "A few choices. Change them any time in Settings."
            case .tabs: "Side lists each tab with its title and address. Top keeps a classic strip."
            case .corners: "How square the buttons, switches and cards are."
            case .fonts: "One face for titles, one for everything else."
            case .newTab: "Keep what you use. Hide the rest."
            case .search: "For anything you type that isn't an address."
            }
        }

        /// Rows of options the up and down arrows move between. Left and right change the choice in the row.
        var rows: [Row] {
            switch self {
            case .welcome: []
            case .tabs: [.tabPlacement]
            case .corners: [.corners]
            case .fonts: [.titleFont, .bodyFont]
            case .newTab: [.shortcutSize]
            case .search: [.searchEngine]
            }
        }
    }

    /// One row of mutually exclusive options.
    enum Row: Equatable { case tabPlacement, corners, titleFont, bodyFont, shortcutSize, searchEngine }

    enum Direction { case forward, backward }

    private(set) var step: Step = .welcome
    /// Which way the last move went, so the screen slides the right way.
    private(set) var direction: Direction = .forward
    /// The row the left and right arrows change, on steps with more than one.
    private(set) var rowIndex = 0

    static let steps = Step.allCases
    /// The steps that ask something. The progress line counts these.
    static let questions = steps.filter { $0 != .welcome }

    var index: Int { Self.steps.firstIndex(of: step) ?? 0 }
    var isFirst: Bool { step == Self.steps.first }
    var isLast: Bool { step == Self.steps.last }
    /// How many questions are answered or on screen: 0 on the welcome, 1 on the first question.
    var progress: Int { Self.questions.firstIndex(of: step).map { $0 + 1 } ?? 0 }
    var activeRow: Row? { step.rows.indices.contains(rowIndex) ? step.rows[rowIndex] : nil }

    var continueTitle: String {
        switch step {
        case .welcome: "Get started"
        case Self.steps.last: "Start browsing"
        default: "Continue"
        }
    }

    enum Outcome: Equatable { case moved, finished }

    /// Continue. On the last step it finishes instead of moving.
    @discardableResult
    mutating func next() -> Outcome {
        guard !isLast else { return .finished }
        move(to: Self.steps[index + 1], direction: .forward)
        return .moved
    }

    /// Back. Nothing on the first step.
    mutating func back() {
        guard !isFirst else { return }
        move(to: Self.steps[index - 1], direction: .backward)
    }

    mutating func go(to target: Step) {
        guard target != step else { return }
        move(to: target, direction: Self.steps.firstIndex(of: target)! > index ? .forward : .backward)
    }

    /// Up and down arrows: the row the left and right arrows act on. Stays inside the step's rows.
    mutating func moveRow(by delta: Int) {
        let count = step.rows.count
        guard count > 0 else { return }
        rowIndex = min(max(rowIndex + delta, 0), count - 1)
    }

    mutating func focusRow(_ row: Row) {
        if let i = step.rows.firstIndex(of: row) { rowIndex = i }
    }

    private mutating func move(to target: Step, direction: Direction) {
        self.direction = direction
        step = target
        rowIndex = 0
    }

    // MARK: Options

    /// The option `delta` places from `value`, stopping at either end (no wrap-around).
    static func neighbor<T: CaseIterable & Equatable>(of value: T, by delta: Int) -> T {
        let all = Array(T.allCases)
        guard let i = all.firstIndex(of: value) else { return value }
        return all[min(max(i + delta, 0), all.count - 1)]
    }

    /// Changes the active row's choice by `delta` (the left and right arrows). Choices apply at once.
    @MainActor
    func nudge(_ settings: BrowserSettings, by delta: Int) {
        switch activeRow {
        case .tabPlacement:
            settings.tabPlacement = Self.neighbor(of: settings.tabPlacement, by: delta)
        case .corners:
            settings.theme.setCornerStyle(Self.neighbor(of: settings.theme.cornerStyle ?? .medium, by: delta))
        case .titleFont:
            settings.theme.setTitleFont(Self.neighbor(of: settings.theme.titleFont ?? .system, by: delta))
        case .bodyFont:
            settings.theme.setBodyFont(Self.neighbor(of: settings.theme.bodyFont ?? .system, by: delta))
        case .shortcutSize:
            settings.shortcutSize = Self.neighbor(of: settings.shortcutSize, by: delta)
        case .searchEngine:
            settings.searchEngine = Self.neighbor(of: settings.searchEngine, by: delta)
        case nil:
            break
        }
    }

    // MARK: Ending

    /// "Start browsing": the choices are already applied as they were picked.
    @MainActor
    static func finish(_ settings: BrowserSettings) { settings.finishedFirstRun = true }

    /// "Skip": stop asking. Questions not reached keep their defaults; anything already picked stays.
    @MainActor
    static func skip(_ settings: BrowserSettings) { settings.finishedFirstRun = true }

    // MARK: Which window asks

    /// Whether a window of `profile` asks the questions. Never a Private or Tor window: they
    /// borrow their settings from a profile and are not that profile's first run.
    static func shouldShow(finished: Bool, profile: BrowserProfile, isPresenter: Bool, suppressed: Bool = false) -> Bool {
        !finished && !profile.isPrivate && isPresenter && !suppressed
    }

    struct Candidate: Equatable {
        var id: ObjectIdentifier
        var profile: BrowserProfile
        var owner: BrowserProfile
    }

    /// The one window of `owner` that asks: the key window if it is one of that profile's normal
    /// windows, otherwise the first. Nil when the profile has no normal window.
    static func presenter(for owner: BrowserProfile, among windows: [Candidate], key: ObjectIdentifier?) -> ObjectIdentifier? {
        let mine = windows.filter { !$0.profile.isPrivate && $0.owner == owner }
        if let key, mine.contains(where: { $0.id == key }) { return key }
        return mine.first?.id
    }

    /// Scripted screenshot runs and unit tests start with a fresh profile, so they would all open
    /// on these questions. Only scripted runs that are about them (their script says "firstrun") see them.
    static func suppressedForAutomation(arguments: [String] = ProcessInfo.processInfo.arguments,
                                        environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil { return true }
        guard let i = arguments.firstIndex(of: "-NGAutomation") else { return false }
        return !(i + 1 < arguments.count && arguments[i + 1].contains("firstrun"))
    }
}

/// The flow of one profile, shared by its windows, so the step survives the questions moving to
/// another window of the profile when that one becomes key.
@MainActor
final class FirstRunSession: ObservableObject {
    @Published var flow = FirstRunFlow()

    private static var sessions: [ObjectIdentifier: FirstRunSession] = [:]

    static func of(_ settings: BrowserSettings) -> FirstRunSession {
        let key = ObjectIdentifier(settings)
        if let s = sessions[key] { return s }
        let s = FirstRunSession()
        sessions[key] = s
        return s
    }

    /// Starts again from the welcome, e.g. after "Run setup again" in Settings.
    func restart() { flow = FirstRunFlow() }
}
