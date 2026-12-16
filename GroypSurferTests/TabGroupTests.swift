import XCTest
@testable import GroypSurfer

/// Chrome-style tab groups: membership stays contiguous, collapse hides tabs, groups persist.
@MainActor
final class TabGroupTests: XCTestCase {
    private func makeStore(count: Int) -> TabStore {
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false)
        for _ in 1..<count { store.newTab(focusAddressBar: false) }
        return store
    }

    func testNewGroupAddAndRemoveKeepGroupTogether() {
        let store = makeStore(count: 4)
        let t = store.tabs
        let group = store.addToNewGroup(t[0])!
        store.addTab(t[2], to: group.id)
        XCTAssertEqual(store.tabs.map(\.id), [t[0].id, t[2].id, t[1].id, t[3].id], "added tab moves to the end of the group")
        XCTAssertEqual(store.tabs(in: group.id).count, 2)

        store.addTab(t[3], to: group.id)
        store.removeFromGroup(t[2])
        XCTAssertEqual(store.tabs.map(\.id), [t[0].id, t[3].id, t[2].id, t[1].id], "a tab leaving the middle goes after the group")
        XCTAssertNil(t[2].groupID)

        store.ungroup(group.id)
        XCTAssertTrue(store.groups.isEmpty)
        XCTAssertTrue(store.tabs.allSatisfy { $0.groupID == nil })
    }

    func testCollapsingTheSelectedTabsGroupSelectsAnotherTab() {
        let store = makeStore(count: 3)
        let t = store.tabs
        let group = store.addToNewGroup(t[0])!
        store.addTab(t[1], to: group.id)
        store.select(t[1])
        store.toggleCollapsed(group.id)
        XCTAssertTrue(store.groups[0].collapsed)
        XCTAssertEqual(store.selectedID, t[2].id)
        XCTAssertEqual(store.visibleTabs.map(\.id), [t[2].id])
        XCTAssertEqual(store.stripItems.count, 2, "chip plus the one visible tab")

        store.select(t[0])
        XCTAssertFalse(store.groups[0].collapsed, "selecting a hidden tab opens its group")
    }

    func testDroppingInsideAGroupJoinsIt() {
        let store = makeStore(count: 4)
        let t = store.tabs
        let group = store.addToNewGroup(t[0])!
        store.addTab(t[1], to: group.id)
        store.moveTab(t[3].id, to: 1)
        XCTAssertEqual(t[3].groupID, group.id)
        store.moveTab(t[3].id, to: 3)
        XCTAssertNil(t[3].groupID, "dragged out of the group, it leaves")
    }

    func testTabsOpenedFromAGroupedTabJoinIt() {
        let store = makeStore(count: 2)
        let opener = store.tabs[0]
        let group = store.addToNewGroup(opener)!
        let child = store.newTab(select: false, after: opener, focusAddressBar: false)
        XCTAssertEqual(child.groupID, group.id)
    }

    func testClosingTheLastTabRemovesTheGroup() {
        let store = makeStore(count: 2)
        let group = store.addToNewGroup(store.tabs[0])!
        store.closeTab(store.tabs[0])
        XCTAssertFalse(store.groups.contains { $0.id == group.id })
    }

    func testGroupSurvivesSessionEncoding() throws {
        var tab = SessionSnapshot.Tab(url: URL(string: "https://example.com")!, title: "Example")
        tab.group = TabGroup(title: "Work", color: .green, collapsed: true)
        let data = try JSONEncoder().encode(SessionSnapshot(tabs: [tab], selectedIndex: 0))
        let decoded = try JSONDecoder().decode(SessionSnapshot.self, from: data)
        XCTAssertEqual(decoded.tabs[0].group?.title, "Work")
        XCTAssertEqual(SessionStore.cleaned(decoded)?.tabs[0].group?.color, .green)
    }

    func testColorsDoNotRepeatUntilAllAreUsed() {
        XCTAssertEqual(TabGroupColor.next(after: []), .grey)
        XCTAssertEqual(TabGroupColor.next(after: [.grey, .blue]), .red)
    }
}
